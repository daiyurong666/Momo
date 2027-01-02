import Foundation

private var checks = 0
private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    guard condition() else {
        FileHandle.standardError.write(Data(("FAIL \(message)\n").utf8))
        exit(1)
    }
}
private func close(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.001 }

let portrait = PeachActressAvatarLayout.fittedSize(imageSize: CGSize(width: 600, height: 900))
expect(close(portrait.width, 48) && close(portrait.height, 72), "竖图完整适配为 48×72")
expect(close(portrait.width / portrait.height, 2.0 / 3.0), "竖图保持原始宽高比")

let landscape = PeachActressAvatarLayout.fittedSize(imageSize: CGSize(width: 900, height: 600))
expect(close(landscape.width, 64) && close(landscape.height, 42.6666667), "横图按宽度完整适配")
expect(close(landscape.width / landscape.height, 1.5), "横图保持原始宽高比")

let square = PeachActressAvatarLayout.fittedSize(imageSize: CGSize(width: 500, height: 500))
expect(close(square.width, 64) && close(square.height, 64), "方图不被强制拉成其他比例")
let squareRadius = PeachActressAvatarLayout.cornerRadius(forDisplaySize: square)
expect(squareRadius > 0 && squareRadius < min(square.width, square.height) / 2, "方图圆角必须小于半短边，不得变成圆形")

let wide = PeachActressAvatarLayout.fittedSize(imageSize: CGSize(width: 1000, height: 100))
let wideRadius = PeachActressAvatarLayout.cornerRadius(forDisplaySize: wide)
expect(close(wide.width / wide.height, 10), "超宽图不拉伸")
expect(wideRadius > 0 && wideRadius < wide.height / 2, "超宽图圆角随短边缩小")
expect(PeachActressAvatarLayout.cornerRadius(forDisplaySize: portrait) != squareRadius, "不同显示尺寸使用自适应圆角")
expect(PeachActressAvatarLayout.fittedSize(imageSize: .zero) == .zero, "无效图片尺寸安全返回零")
expect(PeachActressAvatarLayout.slotWidth > 0 && PeachActressAvatarLayout.slotHeight > 0, "外部槽位尺寸稳定")

print("PASS actress-avatar Swift fixtures: \(checks) assertions")
