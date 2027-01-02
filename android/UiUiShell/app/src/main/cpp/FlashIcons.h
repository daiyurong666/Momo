// FlashIcons.h — 快闪页用到的 SF Symbols 风格矢量图标（本地绘制，不依赖系统符号资源）。
//
// 全部图标在 24x24 的单元方框内用解析式几何（圆/圆角矩形/胶囊/弧/多边形）定义，4x4 超采样
// 栅格化为 72x72 像素（scale = 3 → 24pt），返回 AlwaysTemplate 图像：由 ImageView 的 tintColor
// 按深浅模式着色（等价 SF Symbols 的 template 渲染）。名称与 MOM 0.11.9 FlashCell /
// FlashChromeOverlay 中使用的 systemName 一一对应。

#pragma once

#include "UiUi/Images/Image.h"

#include <memory>

namespace flashui {

enum class IconName {
    Refresh,                 // arrow.clockwise
    SpeakerSlashFill,        // speaker.slash.fill（静音中）
    SpeakerWave2Fill,        // speaker.wave.2.fill（可取消静音）
    Heart,                   // heart
    HeartFill,               // heart.fill（已收藏）
    ArrowDownCircle,         // arrow.down.circle（待下载）
    ArrowDownCircleDotted,   // arrow.down.circle.dotted（下载中）
    CheckmarkCircleFill,     // checkmark.circle.fill（已下载）
    ExclamationmarkCircle,   // exclamationmark.circle（下载失败）
    Viewfinder,              // viewfinder（识图）
    PlayFill,                // play.fill
    PauseFill,               // pause.fill
    XmarkCircleFill,         // xmark.circle.fill
    WifiExclamationmark,     // wifi.exclamationmark（错误占位）
    Landscape,               // rectangle.landscape.rotate（横屏）
    Portrait,                // rectangle.portrait.rotate（竖屏）
    BoltFill,                // bolt.fill（空态占位装饰）
    Magnifyingglass,         // magnifyingglass（识图搜索栏）
    Photo,                   // photo（当前画面占位）
    Circle,                  // circle（加载/候选未选中）
    ArrowLeft,               // chevron.left（返回识图 Sheet）
    LockFill,                // lock.fill（隐私模式画面锁）
    ExclamationmarkTriangleFill, // exclamationmark.triangle.fill（搜索错误）
    PlayRectangle,           // play.rectangle（识图当前播放帧标签）
    SparkleMagnifyingglass,  // sparkle.magnifyingglass（识图匹配帧标签）
    DocOnDoc,                // doc.on.doc（复制资源链接）
    Checkmark,               // checkmark（已复制）
};

// 返回 24pt（3x = 72px）的白色 template 图像；同名图标共享同一份不可变图像。
// 首次调用必须在主线程（IPR 图像源创建约定）；可在任意线程读取已有缓存之外的场景由调用方保证。
std::shared_ptr<const uiui::Image> iconImage(IconName name);

} // namespace flashui