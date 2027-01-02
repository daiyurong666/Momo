#include "MOMImageGuard.h"

#include <ctype.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

static bool mom_image_has_token(const char *value, const char *needle) {
    if (value == NULL || needle == NULL || *needle == '\0') return false;
    size_t nlen = strlen(needle);
    for (const char *p = value; *p; p++) {
        size_t i = 0;
        while (i < nlen) {
            unsigned char a = (unsigned char)p[i];
            unsigned char b = (unsigned char)needle[i];
            if (a == 0) break;
            if (tolower(a) != tolower(b)) break;
            i++;
        }
        if (i == nlen) return true;
    }
    return false;
}

static bool mom_image_is_apple_system_path(const char *path) {
    if (path == NULL) return false;
    // /System/Library/PrivateFrameworks/RevealCore.framework/RevealCore 由系统 PDFKit
    // 正常加载，是 iOS 自带框架；系统路径内的动态库不属于第三方注入。
    if (strncmp(path, "/System/Library/", 16) == 0) return true;
    if (strncmp(path, "/System/Cryptexes/", 18) == 0) return true;
    if (strncmp(path, "/private/preboot/Cryptexes/", 27) == 0) return true;
    if (strncmp(path, "/usr/lib/swift/", 15) == 0) return true;
    return false;
}

bool mom_core_image_path_suspicious(const char *path) {
    if (path == NULL || *path == '\0') return false;
    if (mom_image_is_apple_system_path(path)) return false;
    static const char *needles[] = {
        "frida", "substrate", "substitute", "cycript", "cynject", "monkeydev",
        "sslkill", "tweakinject", "libhooker", "dobby", "fishhook", "reveal",
        "flex.dylib", "libopener", "shadowrocket"
    };
    for (size_t n = 0; n < sizeof(needles) / sizeof(needles[0]); n++) {
        if (mom_image_has_token(path, needles[n])) return true;
    }
    return false;
}
