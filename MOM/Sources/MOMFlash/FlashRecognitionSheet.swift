import SwiftUI
import UIKit
import MOMDesign

// MARK: - 快闪识图半屏 Sheet（当前播放帧 vs avscan 匹配帧）
/// 使用系统原生 NavigationStack + insetGrouped List 结构：
/// 顶部标题、取消/搜索工具栏按钮、系统分组列表与系统颜色均交给 iOS 原生组件绘制。
struct FlashRecognitionSheet: View {
    let frame: FlashRecognitionFrame?
    let results: [FlashAVScanResult]
    let isLoading: Bool
    let errorText: String?
    let onCancel: () -> Void
    let onSearch: (String) -> Void

    @State private var selectedCode: String?

    private var selectedResult: FlashAVScanResult? {
        if let selectedCode, let hit = results.first(where: { $0.videoCode == selectedCode }) {
            return hit
        }
        return results.first
    }

    private var selectedFrame: FlashAVScanFrame? {
        selectedResult?.frames.first
    }

    private var canSearch: Bool {
        guard !isLoading else { return false }
        guard let code = selectedResult?.codeForSearch else { return false }
        return !code.isEmpty
    }

    var body: some View {
        Group {
            if #available(iOS 16.0, *) {
                NavigationStack {
                    content
                }
            } else {
                NavigationView {
                    content
                }
                .navigationViewStyle(.stack)
            }
        }
        .onChange(of: results.map(\.videoCode)) { codes in
            guard let selectedCode, codes.contains(selectedCode) else {
                self.selectedCode = codes.first
                return
            }
        }
    }

    private var content: some View {
        List {
            comparisonSection
            resultSection
            candidatesSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("识图结果")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") {
                    onCancel()
                }
                .accessibilityLabel("取消")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("搜索") {
                    guard let code = selectedResult?.codeForSearch, !code.isEmpty else { return }
                    onSearch(code)
                }
                .disabled(!canSearch)
                .accessibilityLabel("搜索 JAV 与 LTX")
            }
        }
    }

    // MARK: 画面对比

    private var comparisonSection: some View {
        Section {
            VStack(alignment: .leading, spacing: Space.sm) {
                HStack(alignment: .top, spacing: Space.sm) {
                    localFrameTile
                    matchedFrameTile
                }
                HStack(spacing: 6) {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.caption2.weight(.semibold))
                    Text(selectedResult == nil ? "等待 avscan 返回匹配帧" : "点击候选番号可切换右侧匹配帧与相似度")
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .listRowSeparator(.hidden)
        } header: {
            Text("画面对比")
        } footer: {
            Text("本机当前播放帧对比 avscan.cc · 搜索范围：JAV 与 LTX 搜索结果")
        }
    }

    private var localFrameTile: some View {
        VStack(alignment: .leading, spacing: 6) {
            SheetAspectImage(
                image: frame?.image,
                fallbackAspect: 16.0 / 10.0,
                placeholder: {
                    VStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("截取当前播放帧")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            )
            HStack(spacing: 4) {
                Image(systemName: "play.rectangle")
                    .font(.caption2.weight(.semibold))
                Text(localFrameTitle)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var matchedFrameTile: some View {
        VStack(alignment: .leading, spacing: 6) {
            SheetRemoteAspectImage(
                url: selectedFrame?.thumbURL,
                fallbackAspect: 16.0 / 10.0,
                placeholder: {
                    Group {
                        if isLoading {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "viewfinder")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            )
            HStack(spacing: 4) {
                Image(systemName: "sparkle.magnifyingglass")
                    .font(.caption2.weight(.semibold))
                Text(matchedFrameTitle)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .foregroundStyle(selectedResult == nil ? .secondary : .primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var localFrameTitle: String {
        if let seconds = frame?.seconds {
            return "当前播放帧 · \(timeText(seconds))"
        }
        return "当前播放帧"
    }

    private var matchedFrameTitle: String {
        guard let result = selectedResult else { return "识图匹配帧" }
        let time = result.frames.first?.timestampText ?? ""
        let similarity = percentText(result.bestSimilarity)
        return time.isEmpty ? "匹配帧 · \(similarity)" : "匹配帧 · \(time) · \(similarity)"
    }

    // MARK: 识别结果

    @ViewBuilder
    private var resultSection: some View {
        Section {
            HStack(alignment: .center, spacing: Space.sm) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("番号")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(codePlaceholder)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 0)
                if let result = selectedResult {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("最高相似度")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(percentText(result.bestSimilarity))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .monospacedDigit()
                    }
                }
            }
            .padding(.vertical, 2)

            if let errorText, !errorText.isEmpty {
                statusRow(symbol: "exclamationmark.triangle.fill", tint: .orange, text: errorText)
            } else if isLoading {
                HStack(spacing: Space.xs) {
                    ProgressView()
                        .controlSize(.small)
                    Text(frame == nil ? "正在截取当前播放画面…" : "正在上传当前画面到 avscan 识图…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
            } else if results.isEmpty {
                statusRow(
                    symbol: "questionmark.circle",
                    tint: .secondary,
                    text: "avscan 没有返回匹配番号，可重新播放到其他画面后再试"
                )
            }
        } header: {
            HStack(spacing: Space.xs) {
                Text("识别结果")
                Spacer(minLength: 0)
                if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                }
            }
        }
    }

    private var codePlaceholder: String {
        if let result = selectedResult { return result.videoCode }
        if isLoading { return "识别中…" }
        if errorText != nil { return "识别失败" }
        return "未识别到番号"
    }

    private func statusRow(symbol: String, tint: Color, text: String) -> some View {
        HStack(alignment: .top, spacing: Space.xs) {
            Image(systemName: symbol)
                .font(.footnote)
                .foregroundStyle(tint)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }

    // MARK: 候选番号

    @ViewBuilder
    private var candidatesSection: some View {
        if results.count > 1 {
            Section {
                ForEach(results) { result in
                    candidateRow(result)
                }
            } header: {
                Text("候选番号（\(results.count)）")
            }
        }
    }

    private func candidateRow(_ result: FlashAVScanResult) -> some View {
        let isSelected = result.videoCode == selectedResult?.videoCode
        return Button {
            selectedCode = result.videoCode
            UISelectionFeedbackGenerator().selectionChanged()
        } label: {
            HStack(spacing: Space.sm) {
                ZStack {
                    Color.primary.opacity(0.06)
                    if let url = result.frames.first?.thumbURL {
                        SheetRemoteImage(url: url) { image in
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                        }
                    } else {
                        Image(systemName: "photo")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 52, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(result.videoCode)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(candidateSubtitle(result))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                Text(percentText(result.bestSimilarity))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .monospacedDigit()

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.45))
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.momRowPress)
        .accessibilityLabel("\(result.videoCode)，相似度 \(percentText(result.bestSimilarity))")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func candidateSubtitle(_ result: FlashAVScanResult) -> String {
        let timestamp = result.frames.first?.timestampText ?? ""
        if timestamp.isEmpty {
            return "\(result.frames.count) 个匹配帧"
        }
        return "\(result.frames.count) 个匹配帧 · \(timestamp)"
    }

    private func percentText(_ value: Double) -> String {
        String(format: "%.1f%%", value)
    }

    private func timeText(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

// MARK: - 自适应原图比例图片容器

private struct SheetAspectImage<Placeholder: View>: View {
    let image: UIImage?
    let fallbackAspect: CGFloat
    @ViewBuilder let placeholder: () -> Placeholder

    private var aspect: CGFloat {
        if let image, image.size.width > 0, image.size.height > 0 {
            let raw = image.size.width / image.size.height
            return min(max(raw, 0.55), 2.4)
        }
        return fallbackAspect
    }

    var body: some View {
        ZStack {
            Color.primary.opacity(0.06)
            if let image {
                Color.clear
                    .aspectRatio(aspect, contentMode: .fit)
                    .overlay {
                        Image(uiImage: image)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFill()
                    }
                    .clipped()
            } else {
                Color.clear
                    .aspectRatio(aspect, contentMode: .fit)
                    .overlay { placeholder() }
            }
        }
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
        }
    }
}

private struct SheetRemoteAspectImage<Placeholder: View>: View {
    let url: URL?
    let fallbackAspect: CGFloat
    @ViewBuilder let placeholder: () -> Placeholder
    @State private var image: UIImage?

    var body: some View {
        SheetAspectImage(
            image: image,
            fallbackAspect: fallbackAspect,
            placeholder: placeholder
        )
        .task(id: url?.absoluteString ?? "") {
            guard let url else {
                image = nil
                return
            }
            let cached = FlashSheetImageCache.shared.cached(url)
            if let cached {
                image = cached
                return
            }
            image = nil
            let loaded = await FlashSheetImageCache.shared.load(url)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}

private struct SheetRemoteImage<Content: View>: View {
    let url: URL?
    @State private var image: UIImage?
    @ViewBuilder let content: (UIImage) -> Content

    var body: some View {
        Group {
            if let image {
                content(image)
            } else {
                Color.clear
            }
        }
        .task(id: url?.absoluteString ?? "") {
            guard let url else { image = nil; return }
            if let cached = FlashSheetImageCache.shared.cached(url) {
                image = cached
                return
            }
            image = nil
            let loaded = await FlashSheetImageCache.shared.load(url)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}

private final class FlashSheetImageCache {
    static let shared = FlashSheetImageCache()
    private let cache = NSCache<NSURL, UIImage>()

    func cached(_ url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    func load(_ url: URL) async -> UIImage? {
        if let hit = cached(url) { return hit }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.avscan.cc/", forHTTPHeaderField: "Referer")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
            cache.setObject(image, forKey: url as NSURL)
            return image
        } catch {
            return nil
        }
    }
}
