#include "AsyncImageDecoder.h"

#include <cstdlib>
#include <iostream>
#include <memory>
#include <string>
#include <vector>

namespace {

void expect(bool condition, const char *message) {
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        std::exit(1);
    }
}

class TestImageSource final : public ipr::ImageSource {
public:
    ipr::Size pixelSize() const override { return {64.0, 64.0}; }
    bool rasterize(size_t width, size_t height, ipr::Size, std::vector<uint8_t> &pixels) const override {
        pixels.assign(width * height * 4, 0xFF);
        return true;
    }
};

} // namespace

namespace mom {

class AsyncImageDecoderTestPeer {
public:
    struct Deleter {
        void operator()(AsyncImageDecoder *decoder) const { destroy(decoder); }
    };
    using Ptr = std::unique_ptr<AsyncImageDecoder, Deleter>;

    static Ptr make() { return Ptr(new AsyncImageDecoder()); }

    static void destroy(AsyncImageDecoder *decoder) { delete decoder; }

    static void push(AsyncImageDecoder &decoder, const std::string &key,
                     const std::shared_ptr<const uiui::Image> &image, bool succeeded) {
        std::lock_guard<std::mutex> lock(decoder.mutex_);
        decoder.completed_.push_back(AsyncImageDecoder::Completed{
            decoder.nextSequence_++, key, image, succeeded,
        });
    }

    static bool historyHoldsPixels(const AsyncImageDecoder &decoder) {
        std::lock_guard<std::mutex> lock(decoder.mutex_);
        for (const auto &entry : decoder.completed_) {
            if (entry.image) return true;
        }
        return false;
    }

    static size_t cacheBytes(const AsyncImageDecoder &decoder) { return decoder.cacheBytes_; }
    static size_t cacheCount(const AsyncImageDecoder &decoder) { return decoder.cache_.size(); }
};

} // namespace mom

int main() {
    auto decoder = mom::AsyncImageDecoderTestPeer::make();
    auto image = uiui::Image::fromSource(std::make_shared<TestImageSource>());
    expect(image != nullptr, "test image must be constructible");
    std::weak_ptr<const uiui::Image> weakImage = image;
    const std::string key = mom::AsyncImageDecoder::keyFor("/tmp/cover.jpg", 640);
    mom::AsyncImageDecoderTestPeer::push(*decoder, key, image, true);
    image.reset();

    uint64_t discoverCursor = 0;
    auto discover = decoder->drain(discoverCursor);
    expect(discover.size() == 1 && discover.front().succeeded && discover.front().image,
           "first page receives decoded image");
    discover.clear();
    expect(!mom::AsyncImageDecoderTestPeer::historyHoldsPixels(*decoder),
           "completion history must not retain pixel ownership after first drain");
    expect(mom::AsyncImageDecoderTestPeer::cacheBytes(*decoder) == 64 * 64 * 4,
           "shared LRU accounts decoded RGBA bytes");

    uint64_t subscriptionCursor = 0;
    auto subscription = decoder->drain(subscriptionCursor);
    expect(subscription.size() == 1 && subscription.front().succeeded && subscription.front().image,
           "late page recovers the same completion from shared LRU");
    subscription.clear();

    decoder->trimMemory();
    expect(mom::AsyncImageDecoderTestPeer::cacheCount(*decoder) == 0 &&
               mom::AsyncImageDecoderTestPeer::cacheBytes(*decoder) == 0,
           "memory pressure clears pixel LRU and byte accounting");
    expect(!mom::AsyncImageDecoderTestPeer::historyHoldsPixels(*decoder),
           "memory pressure also clears historical pixel references");
    expect(weakImage.expired(), "all non-view pixel owners are released by trimMemory");

    uint64_t reopenedCursor = 0;
    auto reopened = decoder->drain(reopenedCursor);
    expect(reopened.size() == 1 && reopened.front().succeeded && !reopened.front().image,
           "a reopened page can distinguish trim-released pixels from decode failure");
    expect(decoder->request("/tmp/cover.jpg", 640),
           "trim-released successful covers are eligible for a fresh decode");

    const std::string failedKey = mom::AsyncImageDecoder::keyFor("/tmp/broken.jpg", 640);
    mom::AsyncImageDecoderTestPeer::push(*decoder, failedKey, nullptr, false);
    uint64_t failureCursor = discoverCursor;
    auto failed = decoder->drain(failureCursor);
    expect(!failed.empty() && !failed.back().succeeded && !failed.back().image,
           "decode failure remains distinguishable from released successful history");
    expect(!decoder->request("/tmp/broken.jpg", 640), "failed key must not immediately decode again");
    std::cout << "AsyncImageDecoder ownership and trim regression tests passed\n";
    return 0;
}
