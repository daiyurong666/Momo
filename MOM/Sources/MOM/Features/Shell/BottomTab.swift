import SwiftUI

// MARK: - 底栏标签（媒体库 / 快闪 / 发现 / 订阅 / 设置）
enum BottomTab: String, CaseIterable, Identifiable {
    case library
    case flash
    case one
    case subscriptions
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .library: return "媒体库"
        case .flash: return "快闪"
        case .one: return "发现"
        case .subscriptions: return "订阅"
        case .settings: return "设置"
        }
    }

    /// 普通态：线性符号
    var icon: String {
        switch self {
        case .library: return "photo.on.rectangle"
        case .flash: return "bolt"
        case .one: return "safari"
        case .subscriptions: return "dot.radiowaves.left.and.right"
        case .settings: return "gearshape"
        }
    }

    /// 选中态：fill 符号（订阅符号无 fill 变体，保持线性 + 系统着色）
    var selectedIcon: String {
        switch self {
        case .library: return "photo.on.rectangle.fill"
        case .flash: return "bolt.fill"
        case .one: return "safari.fill"
        case .subscriptions: return "dot.radiowaves.left.and.right"
        case .settings: return "gearshape.fill"
        }
    }
}