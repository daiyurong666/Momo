// SettingsIcons.h — 设置页用到的 SF Symbols 风格本地矢量图标（24x24 单元框，4x4 超采样 → 72px）。
// 与 FlashIcons 同一套解析式绘制与 AlwaysTemplate 渲染；ImageView 的 tintColor 决定图标颜色。

#pragma once

#include "UiUi/Images/Image.h"

#include <memory>

namespace settingsui {

enum class IconName {
    Tray,            // 媒体任务
    Folder,          // 文件源
    CloudDownload,   // 115 云下载保存目录
    Captions,        // 在线字幕
    Play,            // 播放
    Sparkles,        // 刮削与元数据
    Key,             // 115 凭证
    Palette,         // 主题
    AppGrid,         // 图标
    EyeSlash,        // 隐私模式
    Box,             // 缓存
    Chart,           // 媒体库统计
    Wifi,            // 扫描流量
    Archive,         // 账本备份
    Update,          // 检查更新
    DocText,         // 诊断日志 / STRM
    Export,          // 导出
    ChevronLeft,
    ChevronRight,
    Xmark,
    Checkmark,
    Plus,
    Trash,
    ArrowLeftRight,
    Pip,
    ForwardEnd,
    Speedometer,
    Timer,
    Tv,
    Scope,
    Theater,
    Info,
    Viewfinder,
    ArrowDownCircle,
    Duplicate,
    Memory,
    Photo,
    Video,
    Scan,
    Import,
    Sync,
    Download,
    Recognition,
    Unscraped,
    LocalMedia,
    Bolt,
    Share,
    Clipboard,
    Heart,
    Person,
    Gear,
    Empty,
};

std::shared_ptr<const uiui::Image> iconImage(IconName name);

} // namespace settingsui