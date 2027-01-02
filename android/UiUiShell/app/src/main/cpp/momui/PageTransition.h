// PageTransition.h — 页面切换/进入/返回统一走 UiUi Spring 动画。
// 第七十七轮：统一弹簧参数；第七十九轮：补齐 alpha + 0.975/0.985 缩放；
// 第八十轮：页面/按压在 setFrame 前复位 transform，避免 identity 断言卡死；
// 第八十一轮：取消语义修正（只有 finished=true 才清理/移除页面，取消不再误隐藏新页面）、
// 复位前显式 cancelTransformAnimation 断开旧轨道，并新增源卡片锚点 zoom 展开/返回。
#pragma once

#include "UiUi/Animation/ViewAnimation/ViewAnimation.h"
#include "UiUi/Animation/SpringState.h"
#include "UiUi/Views/View/View.h"
#include "GlassEnvironment.h"

#include <algorithm>
#include <cmath>
#include <functional>
#include <memory>
#include <optional>

namespace momui {

inline const uiui::AnimationOptions &pageSpringOptions() {
    static const uiui::AnimationOptions options = uiui::AnimationOptions(1, false, false, false, true);
    return options;
}

inline ipr::Transform3D pageScaleTransform(double scale) {
    return ipr::Transform3D::affine(ipr::AffineTransform{scale, 0.0, 0.0, scale, 0.0, 0.0});
}

struct PageZoomAnchor {
    ipr::Rect rect{};
    double sourceCornerRadius = 0.0;
};

inline double pageZoomLayerCornerRadius(double sourceRadius, double presentationScale) {
    if (!(sourceRadius > 0.0)) return 0.0;
    return sourceRadius / std::max(0.06, presentationScale);
}

/** 只驱动转场期圆角，不增加逐帧布局；像素材质、transform 与 alpha 仍走 UiUi 原生动画轨。 */
class PageZoomCornerTicker final : public uiui::View {
public:
    PageZoomCornerTicker(double from, double to, double response, double damping)
        : radius_(from, uiui::Spring::fromResponse(response, damping)), target_(to) {
        radius_.setTarget(to);
        setUserInteractionEnabled(false);
        setFrame({0.0, 0.0, 0.0, 0.0});
    }

    static void cancel(const std::shared_ptr<uiui::View> &target) {
        if (!target) return;
        for (const auto &child : target->subviews()) {
            if (const auto ticker = std::dynamic_pointer_cast<PageZoomCornerTicker>(child)) {
                ticker->active_ = false;
                ticker->removeFromSuperview();
            }
        }
    }

    static void start(
        const std::shared_ptr<uiui::View> &target,
        double from,
        double to,
        double response,
        double damping
    ) {
        if (!target) return;
        cancel(target);
        if (GlassEnvironment::shared().reduceMotion()) {
            target->layer()->setCornerRadius(0.0);
            target->layer()->setClipToBounds(false);
            target->setClipsToBounds(false);
            return;
        }
        target->setClipsToBounds(true);
        target->layer()->setClipToBounds(true);
        target->layer()->setCornerRadius(from);
        auto ticker = std::make_shared<PageZoomCornerTicker>(from, to, response, damping);
        target->addSubview(ticker);
        ticker->setNeedsAnimationUpdate();
    }

    bool advanceAnimations(double timestamp) override {
        if (!active_) return false;
        const auto target = superview();
        if (!target) return false;
        double dt = 1.0 / 60.0;
        if (lastTimestamp_ && std::isfinite(timestamp)) {
            dt = std::clamp(timestamp - *lastTimestamp_, 0.0, 1.0 / 20.0);
        }
        if (std::isfinite(timestamp)) lastTimestamp_ = timestamp;
        const bool running = radius_.advance(dt, uiui::SpringTolerance::precise());
        target->layer()->setCornerRadius(radius_.value());
        if (!running) {
            radius_.snap(target_);
            target->layer()->setCornerRadius(target_);
            const bool keepClipped = target_ > 0.0;
            target->setClipsToBounds(keepClipped);
            target->layer()->setClipToBounds(keepClipped);
            active_ = false;
            removeFromSuperview();
            return false;
        }
        return true;
    }

private:
    uiui::SpringState radius_;
    double target_ = 0.0;
    bool active_ = true;
    std::optional<double> lastTimestamp_;
};

template <typename T>
inline void resetPageTransition(const std::shared_ptr<T> &view) {
    if (!view) return;
    PageZoomCornerTicker::cancel(view);
    // 先取消运行中的 Transform 轨道，再写 identity；只改 model 值会让旧弹簧下一帧把缩放写回来。
    view->cancelTransformAnimation();
    if (view->transform() != ipr::Transform3D::identity) {
        view->setTransform(ipr::Transform3D::identity);
    }
}

inline bool pageRectOfViewInContainer(
    const std::shared_ptr<uiui::View> &view,
    const std::shared_ptr<uiui::View> &container,
    ipr::Rect &outRect
) {
    if (!view || !container) return false;
    const auto local = view->bounds();
    const auto topLeft = view->convertPointToView({local.origin.x, local.origin.y}, container);
    const auto bottomRight = view->convertPointToView(
        {local.origin.x + local.size.width, local.origin.y + local.size.height}, container
    );
    if (!topLeft || !bottomRight) return false;
    const double width = std::abs(bottomRight->x - topLeft->x);
    const double height = std::abs(bottomRight->y - topLeft->y);
    if (!(width > 1.0) || !(height > 1.0)) return false;
    outRect = {
        std::min(topLeft->x, bottomRight->x),
        std::min(topLeft->y, bottomRight->y),
        width,
        height
    };
    return true;
}

// 源卡片矩形（容器坐标）→ 目标页最终矩形（容器坐标）：缩放到卡片大小并把中心对齐卡片中心。
inline ipr::Transform3D pageZoomTransformFromSource(const ipr::Rect &source, const ipr::Rect &target) {
    const double targetW = std::max(1.0, target.size.width);
    const double targetH = std::max(1.0, target.size.height);
    const double sourceW = std::max(0.0, source.size.width);
    const double sourceH = std::max(0.0, source.size.height);
    const double scale = std::clamp(std::max(sourceW / targetW, sourceH / targetH), 0.06, 1.0);
    const double sourceCenterX = source.origin.x + sourceW / 2.0;
    const double sourceCenterY = source.origin.y + sourceH / 2.0;
    const double targetCenterX = target.origin.x + targetW / 2.0;
    const double targetCenterY = target.origin.y + targetH / 2.0;
    return ipr::Transform3D::affine(ipr::AffineTransform{
        scale, 0.0, 0.0, scale,
        sourceCenterX - targetCenterX,
        sourceCenterY - targetCenterY
    });
}

inline void animatePageIn(
    const std::shared_ptr<uiui::View> &view,
    double initialAlpha = 0.0,
    std::function<void()> completion = {}
) {
    if (!view) {
        if (completion) completion();
        return;
    }
    if (GlassEnvironment::shared().reduceMotion()) {
        view->cancelTransformAnimation();
        PageZoomCornerTicker::cancel(view);
        view->setAlpha(1.0);
        view->setTransform(ipr::Transform3D::identity);
        if (completion) completion();
        return;
    }
    std::weak_ptr<uiui::View> weak = view;
    view->cancelTransformAnimation();
    view->setAlpha(initialAlpha);
    view->setTransform(pageScaleTransform(0.975));
    uiui::View::animateSpring(
        0.42, 0.12, 0.0, 0.0, pageSpringOptions(),
        [weak]() {
            if (const auto v = weak.lock()) {
                v->setAlpha(1.0);
                v->setTransform(ipr::Transform3D::identity);
            }
        },
        [weak, completion = std::move(completion)](bool finished) {
            if (!finished) {
                // 被新的进入/退出动画替换时只放弃本次动画，不能把新动画的初始态重置成 1/identity。
                return;
            }
            if (const auto v = weak.lock()) {
                v->setAlpha(1.0);
                v->setTransform(ipr::Transform3D::identity);
            }
            if (completion) completion();
        }
    );
}

// 原位展开：从被点击卡片的容器坐标矩形放大到页面最终矩形（不逐帧 setFrame，布局保持稳定）。
inline void animatePageInFromSource(
    const std::shared_ptr<uiui::View> &view,
    const std::shared_ptr<uiui::View> &container,
    const ipr::Rect &sourceRect,
    double initialAlpha = 0.0,
    std::function<void()> completion = {},
    double sourceCornerRadius = 0.0
) {
    if (!view) {
        if (completion) completion();
        return;
    }
    if (GlassEnvironment::shared().reduceMotion()) {
        animatePageIn(view, initialAlpha, std::move(completion));
        return;
    }
    ipr::Rect targetRect{};
    const bool hasSource = sourceRect.size.width > 2.0 && sourceRect.size.height > 2.0;
    if (!hasSource || !container || !pageRectOfViewInContainer(view, container, targetRect)) {
        animatePageIn(view, initialAlpha, std::move(completion));
        return;
    }
    const auto startTransform = pageZoomTransformFromSource(sourceRect, targetRect);
    std::weak_ptr<uiui::View> weak = view;
    view->cancelTransformAnimation();
    view->setAlpha(initialAlpha);
    view->setTransform(startTransform);
    PageZoomCornerTicker::start(
        view, pageZoomLayerCornerRadius(sourceCornerRadius, startTransform.m11), 0.0, 0.46, 0.88
    );
    uiui::View::animateSpring(
        0.46, 0.12, 0.0, 0.0, pageSpringOptions(),
        [weak]() {
            if (const auto v = weak.lock()) {
                v->setAlpha(1.0);
                v->setTransform(ipr::Transform3D::identity);
            }
        },
        [weak, completion = std::move(completion)](bool finished) {
            if (!finished) return;
            if (const auto v = weak.lock()) {
                PageZoomCornerTicker::cancel(v);
                v->layer()->setCornerRadius(0.0);
                v->layer()->setClipToBounds(false);
                v->setClipsToBounds(false);
                v->setAlpha(1.0);
                v->setTransform(ipr::Transform3D::identity);
            }
            if (completion) completion();
        }
    );
}

inline void animatePageOut(
    const std::shared_ptr<uiui::View> &view,
    std::function<void()> completion = {}
) {
    if (!view) {
        if (completion) completion();
        return;
    }
    if (GlassEnvironment::shared().reduceMotion()) {
        view->cancelTransformAnimation();
        PageZoomCornerTicker::cancel(view);
        view->setAlpha(1.0);
        view->setTransform(ipr::Transform3D::identity);
        if (completion) completion();
        return;
    }
    std::weak_ptr<uiui::View> weak = view;
    view->cancelTransformAnimation();
    uiui::View::animateSpring(
        0.28, 0.0, 0.0, 0.0, pageSpringOptions(),
        [weak]() {
            if (const auto v = weak.lock()) {
                v->setAlpha(0.0);
                v->setTransform(pageScaleTransform(0.985));
            }
        },
        [weak, completion = std::move(completion)](bool finished) {
            if (!finished) {
                // 退出被取消（例如快速切回该页）：页面仍要保留显示，业务完成回调也不执行移除。
                return;
            }
            if (const auto v = weak.lock()) {
                v->setAlpha(1.0);
                v->setTransform(ipr::Transform3D::identity);
            }
            if (completion) completion();
        }
    );
}

// 左缘拖动与自动 zoom 返回共用同一几何函数；progress=0 是详情页，1 是源卡片。
inline void updatePageZoomInteraction(
    const std::shared_ptr<uiui::View> &view,
    const std::shared_ptr<uiui::View> &container,
    const PageZoomAnchor &anchor,
    double progress
) {
    if (!view) return;
    const double p = std::clamp(progress, 0.0, 1.0);
    if (p <= 0.0) {
        view->cancelTransformAnimation();
        PageZoomCornerTicker::cancel(view);
        uiui::View::performWithoutAnimation([&] { view->setAlpha(1.0); });
    }
    ipr::Rect targetRect{};
    bool zoom = anchor.rect.size.width > 2.0 && anchor.rect.size.height > 2.0 && container != nullptr;
    if (zoom) {
        // convertPointToView 包含当前 transform；先在同一事件内临时归一化，避免拖动进度反复喂回自身。
        const auto presented = view->transform();
        view->setTransform(ipr::Transform3D::identity);
        zoom = pageRectOfViewInContainer(view, container, targetRect);
        if (!zoom) view->setTransform(presented);
    }
    if (!zoom) {
        const double width = container ? container->bounds().size.width : view->bounds().size.width;
        view->setTransform(ipr::Transform3D::affine(ipr::AffineTransform{1.0, 0.0, 0.0, 1.0, width * p, 0.0}));
        view->setAlpha(1.0 - 0.15 * p);
        return;
    }
    const ipr::Rect heroRect{
        targetRect.origin.x + (anchor.rect.origin.x - targetRect.origin.x) * p,
        targetRect.origin.y + (anchor.rect.origin.y - targetRect.origin.y) * p,
        targetRect.size.width + (anchor.rect.size.width - targetRect.size.width) * p,
        targetRect.size.height + (anchor.rect.size.height - targetRect.size.height) * p,
    };
    const auto transform = pageZoomTransformFromSource(heroRect, targetRect);
    view->setTransform(transform);
    view->setAlpha(1.0 - p);
    const double radius = pageZoomLayerCornerRadius(anchor.sourceCornerRadius, transform.m11) * p;
    view->setClipsToBounds(radius > 0.0);
    view->layer()->setClipToBounds(radius > 0.0);
    view->layer()->setCornerRadius(radius);
}

inline void cancelPageZoomInteraction(const std::shared_ptr<uiui::View> &view) {
    if (!view) return;
    const double currentRadius = view->layer() ? view->layer()->cornerRadius() : 0.0;
    PageZoomCornerTicker::start(view, currentRadius, 0.0, 0.28, 0.94);
    std::weak_ptr<uiui::View> weak = view;
    view->cancelTransformAnimation();
    uiui::View::animateSpring(
        0.28, 0.06, 0.0, 0.0, pageSpringOptions(),
        [weak]() {
            if (const auto v = weak.lock()) {
                v->setAlpha(1.0);
                v->setTransform(ipr::Transform3D::identity);
            }
        },
        [weak](bool finished) {
            if (!finished) return;
            if (const auto v = weak.lock()) {
                PageZoomCornerTicker::cancel(v);
                v->setAlpha(1.0);
                v->setTransform(ipr::Transform3D::identity);
                v->layer()->setCornerRadius(0.0);
                v->layer()->setClipToBounds(false);
                v->setClipsToBounds(false);
            }
        }
    );
}

// 源卡片收回：页面缩回卡片矩形后隐藏（供独立页面控制器在业务侧直接使用）。
inline void animatePageOutToSource(
    const std::shared_ptr<uiui::View> &view,
    const std::shared_ptr<uiui::View> &container,
    const ipr::Rect &sourceRect,
    std::function<void(bool)> completion = {},
    double sourceCornerRadius = 0.0
) {
    if (!view) {
        if (completion) completion(false);
        return;
    }
    if (GlassEnvironment::shared().reduceMotion()) {
        view->cancelTransformAnimation();
        PageZoomCornerTicker::cancel(view);
        view->setAlpha(1.0);
        view->setTransform(ipr::Transform3D::identity);
        if (completion) completion(true);
        return;
    }
    ipr::Rect targetRect{};
    const bool hasSource = sourceRect.size.width > 2.0 && sourceRect.size.height > 2.0;
    const bool zoom = hasSource && container && pageRectOfViewInContainer(view, container, targetRect);
    const auto endTransform = zoom ? pageZoomTransformFromSource(sourceRect, targetRect) : pageScaleTransform(0.985);
    std::weak_ptr<uiui::View> weak = view;
    view->cancelTransformAnimation();
    if (zoom) {
        PageZoomCornerTicker::start(
            view, 0.0, pageZoomLayerCornerRadius(sourceCornerRadius, endTransform.m11), 0.34, 0.94
        );
    }
    uiui::View::animateSpring(
        zoom ? 0.34 : 0.28, zoom ? 0.06 : 0.0, 0.0, 0.0, pageSpringOptions(),
        [weak, endTransform]() {
            if (const auto v = weak.lock()) {
                v->setAlpha(0.0);
                v->setTransform(endTransform);
            }
        },
        [weak, completion = std::move(completion)](bool finished) {
            if (finished) {
                if (const auto v = weak.lock()) {
                    PageZoomCornerTicker::cancel(v);
                    v->layer()->setCornerRadius(0.0);
                    v->layer()->setClipToBounds(false);
                    v->setClipsToBounds(false);
                    v->setAlpha(1.0);
                    v->setTransform(ipr::Transform3D::identity);
                }
            }
            // 调用方据此分别执行正常收尾或取消恢复；退出层不会因取消回调缺失而永久拦截触摸。
            if (completion) completion(finished);
        }
    );
}

} // namespace momui
