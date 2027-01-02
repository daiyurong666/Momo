import SwiftUI
import MOMDesign

/// 页面级常驻控件：刷新、静音、收藏、下载、识图。
/// 它挂在 FlashSection 的 ScrollView 之外，所以上下滑视频时按钮不会跟着滚。
struct FlashChromeOverlay: View {
    let item: FlashItem?
    let isMuted: Bool
    let topSafe: CGFloat
    let isLandscape: Bool
    let onRefresh: () -> Void
    let onToggleMute: () -> Void

    @State private var isFavorite = false
    @State private var downloadState: DownloadState = .idle
    @State private var toast: String?
    @State private var task: Task<Void, Never>?
    @State private var showRecognition = false
    @State private var recognitionFrame: FlashRecognitionFrame?
    @State private var scanResults: [FlashAVScanResult] = []
    @State private var scanLoading = false
    @State private var scanError: String?
    @State private var pendingSearchCode: String?
    @State private var recognitionSearch: FlashRecognitionSearchRequest?

    private enum DownloadState { case idle, working, done, failed }

    private var topPadding: CGFloat {
        topSafe + Space.xs
    }

    var body: some View {
        ZStack {
            VStack {
                HStack(alignment: .top, spacing: Space.sm) {
                    if !isLandscape {
                        refreshButton
                    }
                    Spacer(minLength: Space.xs)
                    if item != nil {
                        actionRail
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, Space.md)
            .padding(.trailing, Space.md)
            .padding(.top, topPadding)

            if let toast {
                Text(toast)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, Space.md)
                    .padding(.vertical, Space.xs)
                    .background(.black.opacity(0.68), in: Capsule())
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, Space.xl)
                    .transition(.opacity)
            }
        }
        .animation(Motion.toast, value: toast)
        .onChange(of: item?.id) { _ in
            syncItem()
        }
        .onAppear { syncItem() }
        .onDisappear {
            task?.cancel()
            showRecognition = false
            recognitionSearch = nil
        }
        .sheet(isPresented: $showRecognition, onDismiss: handleRecognitionDismiss) {
            recognitionSheetContent
        }
        .fullScreenCover(item: $recognitionSearch) { request in
            FlashRecognitionSearchView(initialQuery: request.code) {
                recognitionSearch = nil
            }
        }
    }

    // MARK: 刷新

    private var refreshButton: some View {
        Button {
            Haptics.press()
            onRefresh()
        } label: {
            Label {
                Text("刷新")
            } icon: {
                Image(systemName: "arrow.clockwise")
            }
            .labelStyle(.titleAndIcon)
            .font(.footnote.weight(.medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, Space.md)
            .frame(height: 40)
            .modifier(FlashButtonSurface(kind: .capsule))
            .accessibilityLabel("刷新")
        }
        .buttonStyle(PressableStyle())
    }

    // MARK: 动作栏

    private var actionRail: some View {
        VStack(spacing: Space.sm) {
            railButton(
                symbol: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                label: isMuted ? "取消静音" : "静音"
            ) {
                Haptics.press()
                onToggleMute()
            }

            railButton(
                symbol: isFavorite ? "heart.fill" : "heart",
                label: "收藏",
                tint: isFavorite ? .red : .primary
            ) {
                guard let item else { return }
                FlashFavorites.toggle(item.id)
                isFavorite = FlashFavorites.contains(item.id)
                Haptics.press()
            }
            .animation(Motion.favorite, value: isFavorite)

            railButton(symbol: downloadSymbol, label: "下载") {
                startDownload()
            }

            railButton(symbol: Self.visionSymbol, label: "识图") {
                startRecognize()
            }
        }
    }

    private var downloadSymbol: String {
        switch downloadState {
        case .idle: return "arrow.down.circle"
        case .working: return "arrow.down.circle.dotted"
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.circle"
        }
    }

    private func railButton(
        symbol: String,
        label: String,
        tint: Color = .primary,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 44, height: 44)
                .modifier(FlashButtonSurface(kind: .circle))
                .accessibilityLabel(label)
        }
        .buttonStyle(PressableStyle())
    }

    // MARK: 下载 / 识图

    private static let visionSymbol = "viewfinder"

    private func startDownload() {
        guard let item, downloadState != .working else { return }
        downloadState = .working
        task?.cancel()
        task = Task {
            do {
                let destination = try await FlashActions.downloadVideo(item.videoURL, preferredName: item.downloadTitle)
                await MainActor.run {
                    downloadState = .done
                    showToast("已下载到 Downloads：\(destination.lastPathComponent)")
                }
            } catch {
                await MainActor.run {
                    downloadState = .failed
                    showToast(error.localizedDescription)
                }
            }
        }
    }

    private func startRecognize() {
        guard let item else { return }
        Haptics.press()
        // 点击识图的瞬间读取当前播放器的播放时间，截取用户正在看的这一帧。
        let playbackSeconds = FlashPlaybackCenter.shared.currentTime(for: item.id)
        task?.cancel()
        recognitionFrame = nil
        scanResults = []
        scanError = nil
        scanLoading = true
        showRecognition = true
        task = Task {
            let frame = await FlashActions.captureRecognitionFrame(item.videoURL, at: playbackSeconds)
            guard !Task.isCancelled else { return }
            guard let frame else {
                await MainActor.run {
                    scanLoading = false
                    scanError = "取不到当前播放画面，无法识图"
                }
                return
            }
            await MainActor.run {
                recognitionFrame = frame
            }
            do {
                let results = try await FlashAVScanClient.shared.search(imageData: frame.jpegData)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    scanResults = results
                    scanLoading = false
                    scanError = nil
                    Haptics.press()
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    scanLoading = false
                    scanError = error.localizedDescription
                }
            }
        }
    }

    private var recognitionSheetContent: some View {
        Group {
            if #available(iOS 16.0, *) {
                FlashRecognitionSheet(
                    frame: recognitionFrame,
                    results: scanResults,
                    isLoading: scanLoading,
                    errorText: scanError,
                    onCancel: cancelRecognition,
                    onSearch: searchAcrossModules
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            } else {
                FlashRecognitionSheet(
                    frame: recognitionFrame,
                    results: scanResults,
                    isLoading: scanLoading,
                    errorText: scanError,
                    onCancel: cancelRecognition,
                    onSearch: searchAcrossModules
                )
            }
        }
    }

    private func cancelRecognition() {
        task?.cancel()
        scanLoading = false
        showRecognition = false
    }

    private func searchAcrossModules(_ code: String) {
        pendingSearchCode = code
        showRecognition = false
    }

    private func handleRecognitionDismiss() {
        guard let code = pendingSearchCode, !code.isEmpty else { return }
        pendingSearchCode = nil
        recognitionSearch = FlashRecognitionSearchRequest(code: code)
    }

    private func showToast(_ text: String) {
        toast = text
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if toast == text { toast = nil }
        }
    }

    private func syncItem() {
        task?.cancel()
        showRecognition = false
        scanLoading = false
        recognitionFrame = nil
        scanResults = []
        scanError = nil
        pendingSearchCode = nil
        recognitionSearch = nil
        guard let item else {
            isFavorite = false
            downloadState = .idle
            return
        }
        isFavorite = FlashFavorites.contains(item.id)
        downloadState = .idle
    }
}

private struct FlashRecognitionSearchRequest: Identifiable {
    let id = UUID()
    let code: String
}
