// ShellTabTemplates.h — 底栏五个 tab 的 94×54 pt 模板内容（供 UiUi 官方 TabBar 使用）。
//
// 0.4.3 第四轮（2026-12-26）：恢复 UiUi 官方 `uiui::TabBar` 的标准用法。
// TabBar 的液态玻璃 platter、LiquidLens 选中透镜、接触按压 Flex 形变、按住滑动切换手势都由
// UiUi 自己完成；应用侧只负责按官方 `TabBarItem` 约定提交模板位图（normal + selected）。
//
// 固定顺序（从左到右，下标与 Kotlin `ShellTab` 的 ordinal 一一对应）：
//   0 媒体库  1 快闪  2 发现  3 订阅  4 设置

#pragma once

#include "UiUi/Views/TabBar/TabBar.h"

#include <cstddef>
#include <vector>

constexpr size_t kShellTabCount = 5;

enum class ShellTabKind : size_t {
    MediaLibrary = 0,
    Flash = 1,
    Discover = 2,
    Subscriptions = 3,
    Settings = 4,
};

struct ShellTabDescriptor {
    ShellTabKind kind;
    const char *identifier;
    const char *title;
};

// 0..kShellTabCount-1 的底栏描述；越界时返回最后一个（不会抛异常）。
const ShellTabDescriptor &shellTabDescriptorAt(size_t index);

// 按官方 TabBarDemo 约定构建 `TabBarItem` 列表：
//  - content / selectedContent 为 94×54 pt（3x = 282×162 px）透明底预乘 BGRA 模板位图；
//  - 图标 24×24 pt 顶部居中，标题 10 pt 位于 y=35（normal = Medium，selected = Semibold）；
//  - identifier 使用稳定英文标识，title 为中文显示名。
// 必须在主线程调用（Android 图形桥已注册之后的约定）；模板按 (kind, selected) 缓存共享。
std::vector<uiui::TabBarItem> shellTabBarItems(const std::vector<size_t> &tabIndices);