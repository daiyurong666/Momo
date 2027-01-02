// AsyncImageDecoder：发现/订阅页封面异步解码与降采样缓存（仅主线程访问缓存/请求，后台线程只做解码）。
#pragma once

#include <condition_variable>
#include <deque>
#include <list>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <unordered_set>
#include <vector>
#include "UiUi/Images/Image.h"

namespace mom {

class AsyncImageDecoder {
    public:
    struct Completed {
        uint64_t sequence = 0;
        std::string key;
        std::shared_ptr<const uiui::Image> image;
        // 图片引用在首次投递后会释放，但解码成功事实必须保留给尚未轮询的页面。
        bool succeeded = false;
    };

    static AsyncImageDecoder &shared();

    /** 封面目标像素长边分桶：避免同一张图按不同尺寸重复解码。 */
    static int normalizeDimension(int maxPixelDimension);
    static std::string keyFor(const std::string &path, int maxPixelDimension);
    static std::string pathFromKey(const std::string &key);

    /** 主线程：命中内存 LRU 时直接返回，否则返回 nullptr。 */
    std::shared_ptr<const uiui::Image> cached(const std::string &key);

    /** 主线程：请求后台解码；已缓存/已失败/已在队列中的 key 会被忽略。allowRetryFailed 为真时允许失败项重新入队。 */
    bool request(const std::string &path, int maxPixelDimension, bool allowRetryFailed = false);

    /** 主线程：封面文件刚落盘时调用，清掉该路径的失败记录，允许重新请求。 */
    void clearFailedForPath(const std::string &path);


    /** 主线程：取回 sequence 大于 cursor 的完成结果（多页面共享同一解码器，各自独立消费），并写入 LRU 缓存。 */
    std::vector<Completed> drain(uint64_t &cursor);

    /** 主线程：系统内存告急时释放可再生像素缓存，不降低解码尺寸或材质质量。 */
    void trimMemory();

    /** 仍有排队/进行中/待取回的任务。 */
    bool hasOutstanding() const;

    private:
    friend class AsyncImageDecoderTestPeer;
    AsyncImageDecoder();
    ~AsyncImageDecoder();
    AsyncImageDecoder(const AsyncImageDecoder &) = delete;
    AsyncImageDecoder &operator=(const AsyncImageDecoder &) = delete;

    struct Job {
        std::string key;
        std::string path;
        int maxPixelDimension = 0;
    };

    void workerLoop();
    void insertCache(const std::string &key, const std::shared_ptr<const uiui::Image> &image);

    mutable std::mutex mutex_;
    std::condition_variable condition_;
    std::deque<Job> queue_;
    std::vector<Completed> completed_;
    uint64_t nextSequence_ = 1;
    std::unordered_set<std::string> inflight_;
    std::unordered_set<std::string> rerun_;
    bool stopping_ = false;
    std::vector<std::thread> workers_;

    // 以下仅在主线程读写。
    std::list<std::string> lruOrder_;
    struct CacheEntry {
        std::shared_ptr<const uiui::Image> image;
        std::list<std::string>::iterator order;
        size_t bytes = 0;
    };
    std::unordered_map<std::string, CacheEntry> cache_;
    size_t cacheBytes_ = 0;
    std::unordered_set<std::string> failed_;
};

} // namespace mom
