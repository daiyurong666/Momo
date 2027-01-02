import SwiftUI
import UIKit
import MOMDesign

/// 订阅源详情页标签：不横向滚动，按可用宽度换行，最多展示两行。
struct HubTagFlow: View {
    let tags: [String]

    @State private var availableWidth: CGFloat = 0

    private let spacing: CGFloat = 6
    private let lineSpacing: CGFloat = 6

    private var rows: [[String]] {
        let limitWidth = availableWidth > 1 ? availableWidth : max(UIScreen.main.bounds.width - Space.margin * 2, 1)
        let pointSize = UIFont.preferredFont(forTextStyle: .caption2).pointSize
        let font = UIFont.systemFont(ofSize: pointSize, weight: .medium)
        var result: [[String]] = [[]]
        var cursor: CGFloat = 0

        for tag in tags {
            let textWidth = ceil((tag as NSString).size(withAttributes: [.font: font]).width) + 19
            let width = min(textWidth, limitWidth)
            let needed = result[result.count - 1].isEmpty ? width : cursor + spacing + width
            if needed > limitWidth {
                if result.count >= 2 { break }
                result.append([tag])
                cursor = width
            } else {
                result[result.count - 1].append(tag)
                cursor = needed
            }
        }
        return result.filter { !$0.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: lineSpacing) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: spacing) {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, tag in
                        Text(tag)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(TextColor.secondary)
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { availableWidth = proxy.size.width }
                    .onChange(of: proxy.size.width) { width in availableWidth = width }
            }
        )
    }
}
