#include "MOMSecureCore.h"

#include <mach-o/dyld.h>
#include <sys/types.h>
#include <sys/sysctl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>
#include <dlfcn.h>
#include <CoreFoundation/CoreFoundation.h>

static bool mom_core_file_exists(const char *path) {
    struct stat st;
    return path != NULL && stat(path, &st) == 0;
}

static bool mom_core_image_suspicious(void) {
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (name == NULL) continue;
        if (mom_core_image_path_suspicious(name)) return true;
    }
    return false;
}

static bool mom_core_debugger_attached(void) {
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid() };
    struct kinfo_proc info;
    size_t size = sizeof(info);
    memset(&info, 0, sizeof(info));
    if (sysctl(mib, 4, &info, &size, NULL, 0) != 0 || size == 0) return false;
    return (info.kp_proc.p_flag & 0x00000800) != 0;
}

static uint32_t mom_core_probe_seed(void) {
    const char *dyld = getenv("DYLD_INSERT_LIBRARIES");
    if (dyld == NULL) dyld = getenv("DYLD_FORCE_FLAT_NAMESPACE");
    const char *tweak = getenv("MOM_TWEAK_INJECTED");
    if (tweak == NULL) tweak = getenv("FRIDA_AGENT");
    const char *proxy = getenv("MOM_CORE_NONE");
    return (dyld != NULL ? 1u : 0u) |
           (tweak != NULL ? 32u : 0u) |
           (proxy != NULL ? 64u : 0u);
}

// 手写控制流平坦化：真实状态、诱饵状态与不透明谓词混合，语义与逐项检查等价。
uint32_t mom_core_probe_environment(void) {
    uint32_t state = 0x6d1d3a27u;
    uint32_t result = mom_core_probe_seed();
    const uint32_t opaque = (uint32_t)((sizeof(uintptr_t) * 0x9e3779b1u) ^ 0x51ed270bu);
    static const char *hooks[] = {
        "MSHookFunction", "MSHookMessageEx", "CydiaSubstrate",
        "substitute_hook_functions", "frida_agent_main", "frida_gadget_main"
    };
    static const char *paths[] = {
        "/Applications/Cydia.app", "/var/jb", "/usr/sbin/frida-server",
        "/usr/lib/libsubstrate.dylib", "/Library/MobileSubstrate/MobileSubstrate.dylib",
        "/usr/bin/ssh", "/etc/apt", "/bin/bash"
    };
    for (uint32_t guard = 0; guard < 64; guard++) {
        switch (state) {
            case 0x6d1d3a27u:
                if (opaque != 0x3f000000u) {
                    state = 0x1a2b3c4du;
                } else {
                    state = 0xdeadbeefu; // 诱饵块
                }
                break;
            case 0x1a2b3c4du:
                if (mom_core_debugger_attached()) result |= 2u;
                state = 0x90e1f002u;
                break;
            case 0x90e1f002u:
                if (mom_core_image_suspicious()) result |= 4u;
                state = 0x44c5d601u;
                break;
            case 0x44c5d601u: {
                for (size_t i = 0; i < sizeof(hooks) / sizeof(hooks[0]); i++) {
                    if (dlsym(RTLD_DEFAULT, hooks[i]) != NULL) {
                        result |= 8u;
                        break;
                    }
                }
                state = 0x70b8a213u;
                break;
            }
            case 0x70b8a213u: {
                for (size_t i = 0; i < sizeof(paths) / sizeof(paths[0]); i++) {
                    if (mom_core_file_exists(paths[i])) {
                        result |= 16u;
                        break;
                    }
                }
                state = 0x5c5c5c5cu;
                break;
            }
            case 0x5c5c5c5cu:
                result ^= (opaque == 0u && guard == 0xffffffffu) ? 0x80000000u : 0u;
                state = 0x0ff1ce00u;
                break;
            case 0x0ff1ce00u:
                return result;
            case 0xdeadbeefu:
                state = 0x0ff1ce00u;
                break;
            default:
                state = 0x0ff1ce00u;
                break;
        }
    }
    return result;
}

void mom_core_string_decode(const uint8_t *enc,
                            const uint8_t *mask,
                            size_t len,
                            uint32_t mult,
                            char *out,
                            size_t out_cap) {
    if (out == NULL || out_cap == 0) return;
    if (enc == NULL || mask == NULL || len == 0) {
        out[0] = '\0';
        return;
    }
    size_t cap = len < out_cap - 1 ? len : out_cap - 1;
    uint32_t state = 0x13579bdfu;
    uint32_t i = 0;
    uint32_t mask_count = 16u;
    while (i < cap) {
        switch (state) {
            case 0x13579bdfu:
                state = (mask_count == 0u) ? 0x7fffffffu : 0x2468ace1u;
                break;
            case 0x2468ace1u: {
                uint8_t k = mask[i % mask_count];
                uint8_t p = (uint8_t)((i * mult + 0x5Au) & 0xFFu);
                out[i] = (char)(enc[i] ^ k ^ p);
                i++;
                state = ((i & 1u) == 0u) ? 0x369cf125u : 0x9a1b2c3du;
                break;
            }
            case 0x369cf125u:
                state = 0x9a1b2c3du;
                break;
            case 0x9a1b2c3du:
                state = 0x2468ace1u;
                break;
            case 0x7fffffffu:
                state = 0x0badf00du;
                break;
            case 0x0badf00du:
                out[0] = '\0';
                return;
            default:
                state = 0x0badf00du;
                break;
        }
    }
    out[cap] = '\0';
}

bool mom_core_constant_time_equal(const uint8_t *a, const uint8_t *b, size_t len) {
    if (a == NULL || b == NULL) return len == 0;
    uint8_t diff = 0;
    for (size_t i = 0; i < len; i++) diff |= (uint8_t)(a[i] ^ b[i]);
    return diff == 0;
}

bool mom_core_trust_evaluate_with_anchor(SecTrustRef trust,
                                         const uint8_t *anchor_der,
                                         size_t anchor_len) {
    if (trust == NULL || anchor_der == NULL || anchor_len == 0) return false;
    CFDataRef data = CFDataCreate(kCFAllocatorDefault, anchor_der, (CFIndex)anchor_len);
    if (data == NULL) return false;
    SecCertificateRef cert = SecCertificateCreateWithData(kCFAllocatorDefault, data);
    CFRelease(data);
    if (cert == NULL) return false;
    const void *values[1] = { cert };
    CFArrayRef anchors = CFArrayCreate(kCFAllocatorDefault, values, 1, &kCFTypeArrayCallBacks);
    CFRelease(cert);
    if (anchors == NULL) return false;
    OSStatus setStatus = SecTrustSetAnchorCertificates(trust, anchors);
    CFRelease(anchors);
    if (setStatus != errSecSuccess) return false;
    SecTrustSetAnchorCertificatesOnly(trust, true);
    CFErrorRef error = NULL;
    bool ok = SecTrustEvaluateWithError(trust, &error);
    if (error != NULL) CFRelease(error);
    return ok;
}
