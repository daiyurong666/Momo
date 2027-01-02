import SwiftUI
import UIKit
import MOMDesign
import MOMSecurity

// MARK: - 按压反馈与玻璃表面

struct BuyGuaPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var scale: CGFloat = 0.93

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? scale : 1))
            .opacity(configuration.isPressed ? 0.76 : 1)
            .animation(reduceMotion ? nil : Motion.press, value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { pressed in
                guard pressed else { return }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
    }
}

struct BuyGuaGlassCircle: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Circle().fill(scheme == .dark ? Color(hex: 0x1E1E24) : .white))
                .overlay(Circle().stroke(Color.primary.opacity(0.10), lineWidth: 0.5))
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Circle())
        } else {
            content
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
    }
}

struct BuyGuaGlassCapsule: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Capsule().fill(scheme == .dark ? Color(hex: 0x1E1E24) : .white))
                .overlay(Capsule().stroke(Color.primary.opacity(0.10), lineWidth: 0.5))
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
    }
}

struct BuyGuaSelectedCapsule: ViewModifier {
    let selected: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if selected {
            content
                .background(Capsule().fill(Brand.accent))
                .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.5))
        } else if reduceTransparency {
            content
                .background(Capsule().fill(scheme == .dark ? Color(hex: 0x1E1E24) : .white))
                .overlay(Capsule().stroke(Color.primary.opacity(0.10), lineWidth: 0.5))
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
    }
}

// MARK: - 品牌图标

/// 买瓜图标：去背透明的前端 51 符号（已移除「吃瓜」文字）。
/// 深色模式用原色（白 51 + 品牌粉）；浅色模式换成深色 51 + 加深深粉，保证浅玻璃上可读。
public struct BuyGuaMarkView: View {
    @Environment(\.colorScheme) private var scheme
    public var height: CGFloat

    public init(height: CGFloat = 28) {
        self.height = height
    }

    public var body: some View {
        Group {
            if let image = MOMSecureImage.named( scheme == .dark ? "BuyGuaMark" : "BuyGuaMarkLight") {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(height: height)
                    .accessibilityLabel("买瓜")
            } else {
                Text("买瓜")
                    .font(.headline.weight(.black))
                    .foregroundStyle(.primary)
                    .accessibilityLabel("买瓜")
            }
        }
    }
}

// MARK: - 封面与正文图片

struct BuyGuaCoverImage: View {
    let urlString: String
    var contentMode: ContentMode = .fill

    @AppStorage("mom.privacyMode") private var privacyMode = false
    @State private var image: UIImage?
    @State private var failed = false

    init(urlString: String, contentMode: ContentMode = .fill) {
        self.urlString = urlString
        self.contentMode = contentMode
        _image = State(initialValue: BuyGuaImageLoader.shared.cachedImage(for: urlString, maxPixel: BuyGuaImageLoader.coverPixel))
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.primary.opacity(0.06)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                        .blur(radius: privacyMode ? 22 : 0)
                        .animation(Motion.control, value: privacyMode)
                } else if failed {
                    Image(systemName: "photo")
                        .font(.title3)
                        .foregroundStyle(.secondary.opacity(0.55))
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.secondary)
                }
                if privacyMode, image != nil {
                    PrivacyLockOverlay(maxSize: 38)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .clipped()
        .task(id: urlString) {
            if let cached = BuyGuaImageLoader.shared.cachedImage(for: urlString, maxPixel: BuyGuaImageLoader.coverPixel) {
                image = cached
                failed = false
                return
            }
            image = nil
            failed = false
            let loaded = await BuyGuaImageLoader.shared.loadImage(
                urlString: urlString,
                maxPixel: BuyGuaImageLoader.coverPixel
            )
            guard !Task.isCancelled else { return }
            if let loaded {
                image = loaded
            } else {
                failed = true
            }
        }
    }
}

/// 正文图片：显示完整长图（不裁切），点击全屏查看，长按分享/下载到本地 Downloads。
struct BuyGuaContentImage: View {
    let urlString: String
    let alt: String
    let onTap: (UIImage) -> Void
    let onShare: (UIImage) -> Void
    let onSave: (UIImage) -> Void

    @AppStorage("mom.privacyMode") private var privacyMode = false
    @State private var image: UIImage?
    @State private var failed = false
    @State private var retryCount = 0

    init(
        urlString: String,
        alt: String,
        onTap: @escaping (UIImage) -> Void,
        onShare: @escaping (UIImage) -> Void,
        onSave: @escaping (UIImage) -> Void
    ) {
        self.urlString = urlString
        self.alt = alt
        self.onTap = onTap
        self.onShare = onShare
        self.onSave = onSave
        _image = State(initialValue: BuyGuaImageLoader.shared.cachedImage(for: urlString, maxPixel: BuyGuaImageLoader.contentPixel))
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(image.size.width / max(image.size.height, 1), contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .blur(radius: privacyMode ? 22 : 0)
                    .animation(Motion.control, value: privacyMode)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
                    .overlay {
                        if privacyMode {
                            PrivacyLockOverlay(maxSize: 48)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { onTap(image) }
                    .contextMenu {
                        Button {
                            onShare(image)
                        } label: {
                            Label("分享", systemImage: "square.and.arrow.up")
                        }
                        Button {
                            onSave(image)
                        } label: {
                            Label("下载", systemImage: "arrow.down.circle")
                        }
                    }
                    .accessibilityLabel(alt.isEmpty ? "正文图片" : alt)
                    .accessibilityAddTraits(.isButton)
            } else if failed {
                Button {
                    retryCount += 1
                } label: {
                    VStack(spacing: Space.xs) {
                        Image(systemName: "arrow.clockwise")
                            .font(.title3.weight(.semibold))
                        Text("图片加载失败，点击重试")
                            .font(.footnote)
                    }
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 150)
                    .modifier(BuyGuaGlassCapsule())
                }
                .buttonStyle(BuyGuaPressStyle())
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                    ProgressView()
                        .tint(.secondary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 170)
            }
        }
        .task(id: "\(urlString)#\(retryCount)") {
            await load()
        }
    }

    private func load() async {
        if let cached = BuyGuaImageLoader.shared.cachedImage(for: urlString, maxPixel: BuyGuaImageLoader.contentPixel) {
            image = cached
            failed = false
            return
        }
        image = nil
        failed = false
        let loaded = await BuyGuaImageLoader.shared.loadImage(
            urlString: urlString,
            maxPixel: BuyGuaImageLoader.contentPixel
        )
        guard !Task.isCancelled else { return }
        if let loaded {
            image = loaded
        } else {
            failed = true
        }
    }
}

// MARK: - 模糊封面背景

struct BuyGuaBlurredCoverBackground: View {
    let coverRemote: String

    @Environment(\.colorScheme) private var scheme
    @AppStorage("mom.privacyMode") private var privacyMode = false
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                DetailBackground()
                if let image, !privacyMode {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .blur(radius: 44)
                        .scaleEffect(1.10)
                }
                Rectangle()
                    .fill(Color(uiColor: .systemBackground))
                    .opacity(scheme == .dark ? 0.54 : 0.66)
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .opacity(0.22)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .task(id: coverRemote) {
            guard !coverRemote.isEmpty else {
                image = nil
                return
            }
            if let cached = BuyGuaImageLoader.shared.cachedImage(for: coverRemote, maxPixel: BuyGuaImageLoader.coverPixel) {
                image = cached
                return
            }
            image = await BuyGuaImageLoader.shared.loadImage(
                urlString: coverRemote,
                maxPixel: BuyGuaImageLoader.coverPixel
            )
        }
    }
}

// MARK: - 原生返回手势

struct BuyGuaNativeSwipeBackEnabler: UIViewControllerRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController {
        SwipeBackController(coordinator: context.coordinator)
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        weak var navigation: UINavigationController?

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let navigation else { return false }
            // 推入/返回转场进行中不再次触发，避免连击导致一次多退一层。
            return navigation.viewControllers.count > 1 && navigation.transitionCoordinator == nil
        }
    }

    private final class SwipeBackController: UIViewController {
        weak var coordinator: Coordinator?

        init(coordinator: Coordinator) {
            self.coordinator = coordinator
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            let navigation = navigationController
                ?? view.window?.rootViewController.flatMap(Self.findNavigation)
            guard let navigation else { return }
            coordinator?.navigation = navigation
            navigation.interactivePopGestureRecognizer?.delegate = coordinator
            navigation.interactivePopGestureRecognizer?.isEnabled = true
        }

        private static func findNavigation(_ controller: UIViewController) -> UINavigationController? {
            if let navigation = controller as? UINavigationController { return navigation }
            for child in controller.children {
                if let found = findNavigation(child) { return found }
            }
            return controller.presentedViewController.flatMap(findNavigation)
        }
    }
}
