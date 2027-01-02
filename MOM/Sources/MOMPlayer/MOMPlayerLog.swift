import Foundation

/// 播放器诊断日志：与黄果 / One 共用 Documents/MOM/Logs/app.log。
/// 用户从「设置 → 崩溃与日志」导出的文件里可以直接看到每一条候选源的载入、
/// 失败原因和真实起播耗时，不再只依赖 Xcode 控制台。
enum MOMPlayerLog {
    private static let lock = NSLock()

    static func write(_ message: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let line = "[\(formatter.string(from: Date()))] [Player] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }

        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let folder = documents
            .appendingPathComponent("MOM", isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("app.log")

        lock.lock()
        defer { lock.unlock() }
        if FileManager.default.fileExists(atPath: url.path),
           let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }
}