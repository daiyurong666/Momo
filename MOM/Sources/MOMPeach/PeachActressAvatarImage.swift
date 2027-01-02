import SwiftUI
import UIKit
import MOMDesign

/// 只接收已按本人身份匹配的头像；解析失败时显示人物占位，绝不借用同作品演员或封面。
struct PeachActressAvatarImage: View {
    let name: String
    let exactAvatarURL: String

    @AppStorage("mom.privacyMode") private var privacyMode = false
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image {
                GeometryReader { proxy in
                    let displaySize = PeachActressAvatarLayout.fittedSize(
                        imageSize: image.size,
                        maxWidth: proxy.size.width,
                        maxHeight: proxy.size.height
                    )
                    let radius = PeachActressAvatarLayout.cornerRadius(forDisplaySize: displaySize)
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: displaySize.width, height: displaySize.height)
                        .blur(radius: privacyMode ? 18 : 0)
                        .animation(Motion.control, value: privacyMode)
                        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .stroke(Color.primary.opacity(0.10), lineWidth: 0.5)
                        }
                        .overlay {
                            if privacyMode { PrivacyLockOverlay(minSize: 16, maxSize: 24) }
                        }
                        .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                }
            } else {
                RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
                    .overlay {
                        Image(systemName: failed ? "person.crop.circle.badge.exclamationmark" : "person.crop.circle")
                            .font(.title2)
                            .foregroundStyle(TextColor.secondary)
                    }
            }
        }
        .frame(width: PeachActressAvatarLayout.slotWidth, height: PeachActressAvatarLayout.slotHeight)
        .accessibilityLabel("\(name)头像")
        .task(id: name + "|" + exactAvatarURL) {
            image = nil
            failed = false
            var resolved = exactAvatarURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if resolved.isEmpty {
                resolved = PeachPerformerAvatarService.shared.cachedAvatarURL(for: name) ?? ""
            }
            if resolved.isEmpty {
                let matches = await PeachPerformerAvatarService.shared.avatars(for: [name])
                guard !Task.isCancelled else { return }
                resolved = matches[name] ?? ""
            }
            guard !resolved.isEmpty, let loaded = await loadImage(resolved) else {
                if !Task.isCancelled { failed = true }
                return
            }
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }

    private func loadImage(_ raw: String) async -> UIImage? {
        if raw.hasPrefix("/"), FileManager.default.fileExists(atPath: raw) {
            return UIImage(contentsOfFile: raw)
        }
        guard let url = URL(string: raw) else { return nil }
        if url.isFileURL {
            return UIImage(contentsOfFile: url.path)
        }
        if Peach115OnlineArtifactSource.is115OnlineURL(raw) {
            return await Peach115OnlineArtifactLoader.shared.image(for: raw)
        }
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("https://laoshi.ink/", forHTTPHeaderField: "Referer")
        guard !Task.isCancelled,
              let data = try? await URLSession.shared.data(for: request).0,
              !Task.isCancelled else { return nil }
        return UIImage(data: data)
    }
}
