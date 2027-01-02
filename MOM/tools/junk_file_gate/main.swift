import Foundation

private var checks = 0

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    guard condition() else {
        FileHandle.standardError.write(Data(("FAIL \(message)\n").utf8))
        exit(1)
    }
}

private func file(_ id: String, _ name: String, _ bytes: UInt64, code: String = "") -> PeachJunkFileDescriptor {
    PeachJunkFileDescriptor(id: id, fileID: id, name: name, bytes: bytes, code: code)
}

private func candidates(_ directories: [PeachJunkDirectorySnapshot]) -> [PeachJunkFileCandidate] {
    PeachJunkFileRules.candidates(in: directories)
}

let protected = PeachJunkDirectorySnapshot(directoryID: "p", path: "/ABC-123", releaseCode: "ABC-123", files: [
    file("1", "ABC-123.srt", 1000),
    file("2", "ABC-123.nfo", 1000),
    file("3", "ABC-123.strm", 1000),
    file("4", "poster.jpg", 1000),
    file("fans", "fans.jpg", 1000),
    file("5", "fanart-2.jpg", 1000),
    file("6", "ABC-123.mp4", 1024, code: "ABC-123"),
    file("7", "ABC-123.jpg", 1024, code: "ABC-123"),
    file("8", "random_cd1.mp4", 1024),
    file("9", "holiday.jpg", 100_000),
    file("10", "large.url", 1024 * 1024 * 1024)
])
expect(candidates([protected]).isEmpty, "字幕、资料、作品图、番号媒体、分卷、普通图片和大文件必须保护")

let sibling = PeachJunkDirectorySnapshot(directoryID: "s", path: "/ABC-123", files: [
    file("11", "ABC-123.mp4", 2_000_000, code: "ABC-123"),
    file("12", "ABC-123_s.jpg", 100_000)
])
expect(candidates([sibling]).isEmpty, "同目录正片配套截图必须保护")

let strong = PeachJunkDirectorySnapshot(directoryID: "a", path: "/incoming", files: [
    file("20", "最新地址.txt", 100),
    file("21", "saved.url", 100),
    file("22", "setup.apk", 1024 * 1024)
])
let strongResult = candidates([strong])
expect(strongResult.count == 3, "推广文本、网页快捷方式和小安装包应成为候选")
expect(strongResult.allSatisfy { !$0.requiresReview }, "明确附件类型应进入高置信档，但仍需人工选择")

let largeInstaller = PeachJunkDirectorySnapshot(directoryID: "b", path: "/incoming", files: [
    file("23", "large.exe", 64 * 1024 * 1024)
])
expect(candidates([largeInstaller]).isEmpty, "达到 64 MB 的安装包不按小安装程序处理")

let decorated = PeachJunkDirectorySnapshot(directoryID: "decorated", path: "/incoming", files: [
    file("24", "❤❤最新地址.jpg", 100_000),
    file("25", "成人抖音APP扫码.jpg", 100_000),
    file("26", "❤❤holiday.jpg", 100_000)
])
let decoratedResult = candidates([decorated])
expect(decoratedResult.filter { $0.fileID == "24" || $0.fileID == "25" }.allSatisfy { !$0.requiresReview }, "小体积装饰/品牌推广图可进入高置信档")
expect(!decoratedResult.contains { $0.fileID == "26" }, "普通装饰符号照片不得仅凭符号进入候选")
let largeBrand = PeachJunkDirectorySnapshot(directoryID: "large-brand", path: "/incoming", files: [
    file("27", "成人抖音APP扫码.jpg", 400_000)
])
expect(candidates([largeBrand]).first?.requiresReview == true, "超过 300 KB 的品牌图片不得按小品牌图进入高置信档")

let promoDirectory = PeachJunkDirectorySnapshot(directoryID: "c", path: "/论坛文宣", files: [
    file("30", "banner.jpg", 100_000),
    file("31", "random.mp4", 1024 * 1024),
    file("32", "large.mp4", 130 * 1024 * 1024)
])
let promoResult = candidates([promoDirectory])
expect(promoResult.count == 2, "推广目录中的普通图和小无番号视频可复核，大视频不列入")
expect(promoResult.allSatisfy(\.requiresReview), "目录名与体积只是弱证据，必须限制在复核档")
expect(promoResult.first(where: { $0.name == "banner.jpg" })?.score == 59, "多项弱证据也不得越过 60 分")

func repeatedDirectories(_ count: Int) -> [PeachJunkDirectorySnapshot] {
    (0..<count).map { index in
        PeachJunkDirectorySnapshot(directoryID: "r\(index)", path: "/ABC-00\(index)", releaseCode: "ABC-00\(index)", files: [
            file("4\(index)", "insert.jpg", 2048)
        ])
    }
}
let repeated = candidates(repeatedDirectories(3))
expect(repeated.count == 3 && repeated.allSatisfy { $0.requiresReview && $0.score == 59 }, "三个作品目录中的同一附件分别进入复核档")
expect(candidates(repeatedDirectories(2)).isEmpty, "仅两个目录的重复附件不形成聚类候选")

var bundledFiles = [file("50", "abc.com.jpg", 100_000)]
for index in 0..<19 { bundledFiles.append(file("6\(index)", "asset\(index).txt", 100)) }
let bundle = PeachJunkDirectorySnapshot(directoryID: "bundle", path: "/asset-set", files: bundledFiles)
expect(candidates([bundle]).isEmpty, "20 项以上成套资源目录避免把普通资源误判为推广插页")

let cluster = PeachJunkDirectorySnapshot(directoryID: "cluster", path: "/incoming", files: (0..<3).map {
    file("7\($0)", "最新地址作品甲乙丙丁戊己\($0).txt", 100)
})
let clusterResult = candidates([cluster])
expect(clusterResult.count == 3 && clusterResult.allSatisfy { !$0.requiresReview }, "三个相似推广文件形成目录集群证据")

let owned = PeachJunkDirectorySnapshot(directoryID: "owned", path: "/owned", files: [file("900001", "saved.url", 128)], accountID: "account-a")
let ownedCandidates = candidates([owned])
expect(ownedCandidates.count == 1 && ownedCandidates[0].accountID == "account-a", "候选从规则生成时保留所属 115 账号")

expect(PeachJunkFileRules.isDeletableIdentifier("123456"), "纯数字非零 115 ID 可删除")
expect(!PeachJunkFileRules.isDeletableIdentifier("0"), "目录根 ID 不可作为文件删除")
expect(!PeachJunkFileRules.isDeletableIdentifier("abc"), "非数字 ID 不可删除")
expect(!PeachJunkFileRules.isDeletableIdentifier(""), "空 ID 不可删除")

let again = candidates([protected, sibling, strong, promoDirectory] + repeatedDirectories(3))
expect(again == candidates([protected, sibling, strong, promoDirectory] + repeatedDirectories(3)), "规则输出必须确定性一致")

print("PASS junk-file Swift fixtures: \(checks) assertions")
