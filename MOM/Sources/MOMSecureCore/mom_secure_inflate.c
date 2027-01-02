#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
#include <string.h>
#include <zlib.h>

/// RFC 1951 raw DEFLATE 解压（wbits=-15）。
/// 与构建期 Python zlib.compressobj(9, zlib.DEFLATED, -15) 完全同源，避免 Foundation
/// NSData 压缩算法在设备端行为差异导致启动期资源读取失败。
bool mom_core_inflate_raw(const uint8_t *src,
                          size_t src_len,
                          uint8_t *dst,
                          size_t dst_cap,
                          size_t *out_len) {
    if (out_len != NULL) *out_len = 0;
    if (src == NULL || dst == NULL || src_len == 0 || dst_cap == 0) return false;
    if (src_len > 0xFFFFFFFFu || dst_cap > 0xFFFFFFFFu) return false;

    z_stream strm;
    memset(&strm, 0, sizeof(strm));
    strm.next_in = (Bytef *)src;
    strm.avail_in = (uInt)src_len;
    strm.next_out = (Bytef *)dst;
    strm.avail_out = (uInt)dst_cap;

    if (inflateInit2(&strm, -MAX_WBITS) != Z_OK) return false;

    int rc = inflate(&strm, Z_FINISH);
    size_t total = (size_t)strm.total_out;
    uInt remaining = strm.avail_in;
    inflateEnd(&strm);

    if (rc != Z_STREAM_END) return false;
    if (remaining != 0) return false;
    if (out_len != NULL) *out_len = total;
    return true;
}
