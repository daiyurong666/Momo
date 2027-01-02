#ifndef MOMImageGuard_h
#define MOMImageGuard_h

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/// 判断已加载动态库路径是否属于注入/逆向工具。
/// 豁免 Apple 系统框架路径：PDFKit 弱链接的 RevealCore.framework 会被 dyld 正常加载，
/// 不能把其中的 "Reveal" 当作 Reveal 调试器注入库。
bool mom_core_image_path_suspicious(const char *path);

#ifdef __cplusplus
}
#endif

#endif
