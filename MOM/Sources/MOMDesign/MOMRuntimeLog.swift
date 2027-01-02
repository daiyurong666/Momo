import Foundation

/// 跨模块统一运行日志：写 Documents/MOM/Logs/app.log，诊断导出直接收集。
/// MOMDesign 不依赖业务模块，One / 黄果 / JAV / 过门 都可用同一入口落盘。
public enum MOMRuntimeLog {
    private static let lock = NSLock()
    private static let writeQueue = DispatchQueue(label: "com.hzs.mom.runtime-log.io", qos: .utility)

    public static var root: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return documents.appendingPathComponent("MOM", isDirectory: true)
    }

    public static var logsDirectory: URL {
        root.appendingPathComponent("Logs", isDirectory: true)
    }

    public static var logFileURL: URL {
        logsDirectory.appendingPathComponent("app.log")
    }

    public static func log(_ message: String) {
        let directory = logsDirectory
        let line = "[\(timestamp())] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        let url = logFileURL
        // 异步串行落盘：日志绝不在调用线程做文件 IO，避免任何业务线程（包括主线程）被日志锁拖住。
        writeQueue.async {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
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

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: Date())
    }
}
