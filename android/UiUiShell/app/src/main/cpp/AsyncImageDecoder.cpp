#include "AsyncImageDecoder.h"

#include <algorithm>
#include <condition_variable>
#include <mutex>
#include <thread>
#if defined(__ANDROID__)
#include <pthread.h>
#include <sys/resource.h>
#endif

namespace mom {
namespace {

constexpr size_t kCacheCapacity = 192;
constexpr size_t kCacheByteBudget = 160ull * 1024ull * 1024ull;

std::string makeKey(const std::string &path, int dimension) {
    std::string key;
    key.reserve(path.size() + 8);
    key.append(path);
    key.push_back('\n');
    key.append(std::to_string(dimension));
    return key;
}

} // namespace

AsyncImageDecoder &AsyncImageDecoder::shared() {
    static AsyncImageDecoder instance;
    return instance;
}

int AsyncImageDecoder::normalizeDimension(int maxPixelDimension) {
    if (maxPixelDimension <= 0) {
        return 640;
    }
    const int clamped = std::clamp(maxPixelDimension, 128, 1600);
    return ((clamped + 63) / 64) * 64;
}

std::string AsyncImageDecoder::keyFor(const std::string &path, int maxPixelDimension) {
    return makeKey(path, normalizeDimension(maxPixelDimension));
}

std::string AsyncImageDecoder::pathFromKey(const std::string &key) {
    const size_t split = key.rfind('\n');
    return split == std::string::npos ? key : key.substr(0, split);
}

AsyncImageDecoder::AsyncImageDecoder() {
    constexpr int kWorkers = 6;
    workers_.reserve(kWorkers);
    for (int i = 0; i < kWorkers; ++i) {
        workers_.emplace_back([this]() { workerLoop(); });
    }
}

AsyncImageDecoder::~AsyncImageDecoder() {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        stopping_ = true;
    }
    condition_.notify_all();
    for (auto &worker : workers_) {
        if (worker.joinable()) {
            worker.join();
        }
    }
}

std::shared_ptr<const uiui::Image> AsyncImageDecoder::cached(const std::string &key) {
    const auto it = cache_.find(key);
    if (it == cache_.end()) {
        return nullptr;
    }
    lruOrder_.erase(it->second.order);
    lruOrder_.push_front(key);
    it->second.order = lruOrder_.begin();
    return it->second.image;
}

bool AsyncImageDecoder::request(const std::string &path, int maxPixelDimension, bool allowRetryFailed) {
    if (path.empty()) {
        return false;
    }
    const int dimension = normalizeDimension(maxPixelDimension);
    const std::string key = makeKey(path, dimension);
    if (cache_.find(key) != cache_.end()) {
        return false;
    }
    if (failed_.find(key) != failed_.end()) {
        if (!allowRetryFailed) {
            return false;
        }
        failed_.erase(key);
    }
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (inflight_.find(key) != inflight_.end()) {
            // 正在解码的旧任务可能读到尚未写完的文件；标记完成后再解码一次，避免永久占位。
            rerun_.insert(key);
            return false;
        }
        inflight_.insert(key);
        queue_.push_back(Job{key, path, dimension});
    }
    condition_.notify_one();
    return true;
}

void AsyncImageDecoder::clearFailedForPath(const std::string &path) {
    if (path.empty() || failed_.empty()) {
        return;
    }
    const std::string prefix = path + "\n";
    for (auto it = failed_.begin(); it != failed_.end();) {
        if (it->compare(0, prefix.size(), prefix) == 0) {
            it = failed_.erase(it);
        } else {
            ++it;
        }
    }
}

std::vector<AsyncImageDecoder::Completed> AsyncImageDecoder::drain(uint64_t &cursor) {
    std::vector<Completed> results;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        for (const auto &done : completed_) {
            if (done.sequence <= cursor) continue;
            Completed copy = done;
            if (copy.succeeded && !copy.image) {
                // 另一页面已投递过该记录：从共享 LRU 恢复，不让历史队列再持有一份强引用。
                const auto cached = cache_.find(copy.key);
                if (cached != cache_.end()) copy.image = cached->second.image;
            }
            results.push_back(std::move(copy));
        }
        if (!completed_.empty() && completed_.back().sequence > cursor) {
            cursor = completed_.back().sequence;
        }
        // 保留最近 512 条轻量完成记录，供另一页面在下一次轮询时补收；超出后批量淘汰最旧的一半。
        if (completed_.size() > 512) {
            completed_.erase(completed_.begin(), completed_.begin() + 256);
        }
    }
    for (const auto &done : results) {
        if (done.succeeded) {
            if (done.image) insertCache(done.key, done.image);
        } else {
            if (failed_.size() > 4096) {
                failed_.clear();
            }
            failed_.insert(done.key);
        }
    }
    {
        std::lock_guard<std::mutex> lock(mutex_);
        for (auto &done : completed_) {
            // 像素所有权只保留在 LRU 和当前 ImageView；完成历史仅保存 sequence/key/成功状态。
            done.image.reset();
        }
    }
    return results;
}

void AsyncImageDecoder::trimMemory() {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        for (auto &done : completed_) done.image.reset();
    }
    cache_.clear();
    lruOrder_.clear();
    cacheBytes_ = 0;
    failed_.clear();
}

bool AsyncImageDecoder::hasOutstanding() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return !queue_.empty() || !inflight_.empty();
}

void AsyncImageDecoder::insertCache(const std::string &key, const std::shared_ptr<const uiui::Image> &image) {
    if (!image) {
        return;
    }
    auto found = cache_.find(key);
    if (found != cache_.end()) {
        lruOrder_.erase(found->second.order);
        cacheBytes_ = cacheBytes_ >= found->second.bytes ? cacheBytes_ - found->second.bytes : 0;
        cache_.erase(found);
    }
    const auto dimensions = image->size();
    const size_t bytes = dimensions.width > 0 && dimensions.height > 0
        ? static_cast<size_t>(dimensions.width) * static_cast<size_t>(dimensions.height) * 4u
        : 0u;
    lruOrder_.push_front(key);
    cache_[key] = CacheEntry{image, lruOrder_.begin(), bytes};
    cacheBytes_ += bytes;
    while (!lruOrder_.empty() && (cache_.size() > kCacheCapacity || cacheBytes_ > kCacheByteBudget)) {
        const std::string victim = lruOrder_.back();
        lruOrder_.pop_back();
        auto victimIt = cache_.find(victim);
        if (victimIt != cache_.end()) {
            cacheBytes_ = cacheBytes_ >= victimIt->second.bytes ? cacheBytes_ - victimIt->second.bytes : 0;
            cache_.erase(victimIt);
        }
    }
}

void AsyncImageDecoder::workerLoop() {
#if defined(__ANDROID__)
    pthread_setname_np(pthread_self(), "mom-cover-dec");
    setpriority(PRIO_PROCESS, 0, 10);
#endif
    for (;;) {
        Job job;
        {
            std::unique_lock<std::mutex> lock(mutex_);
            condition_.wait(lock, [this]() { return stopping_ || !queue_.empty(); });
            if (stopping_ && queue_.empty()) {
                return;
            }
            job = std::move(queue_.front());
            queue_.pop_front();
        }
        std::shared_ptr<const uiui::Image> image;
#if defined(__ANDROID__)
        // 解码可能是 NDK AImageDecoder，也可能是需要线程附着 JVM 的 BitmapFactory 回退。
        image = uiui::Image::fromFile(job.path, 1.0, job.maxPixelDimension);
#else
        image = uiui::Image::fromFile(job.path, 1.0, job.maxPixelDimension);
#endif
        {
            std::lock_guard<std::mutex> lock(mutex_);
            completed_.push_back(Completed{nextSequence_++, job.key, image, static_cast<bool>(image)});
            if (rerun_.erase(job.key) > 0) {
                queue_.push_back(job);
            } else {
                inflight_.erase(job.key);
            }
        }
        condition_.notify_one();
    }
}

} // namespace mom
