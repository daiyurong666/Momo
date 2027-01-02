#ifndef MOMSecureCore_h
#define MOMSecureCore_h

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
#include <Security/Security.h>
#include "MOMImageGuard.h"

#ifdef __cplusplus
extern "C" {
#endif

/// 运行环境探测位图：1 注入环境变量 / 2 调试器 / 4 可疑动态库 / 8 Hook 符号 / 16 越狱路径 / 32 Frida 环境。
uint32_t mom_core_probe_environment(void);

/// 构建期字符串字面量解码（控制流平坦化实现）。
void mom_core_string_decode(const uint8_t *enc,
                            const uint8_t *mask,
                            size_t len,
                            uint32_t mult,
                            char *out,
                            size_t out_cap);

/// 常量时间比较，避免凭据校验的时序侧信道。
bool mom_core_constant_time_equal(const uint8_t *a, const uint8_t *b, size_t len);

/// RFC 1951 raw DEFLATE 解压（wbits=-15）；要求完整消费输入且输出不超过 dst_cap。
bool mom_core_inflate_raw(const uint8_t *src,
                          size_t src_len,
                          uint8_t *dst,
                          size_t dst_cap,
                          size_t *out_len);

/// 用单张内置锚点证书校验 SecTrust（只信任内置锚点，不信任系统用户证书）。
bool mom_core_trust_evaluate_with_anchor(SecTrustRef trust,
                                         const uint8_t *anchor_der,
                                         size_t anchor_len);

#ifdef __cplusplus
}
#endif

#endif
