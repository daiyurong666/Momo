import Foundation
import UIKit
import MOMDesign
import MOMPeach

// MARK: - 本地诊断
/// 把崩溃、闪退痕迹和运行日志统一收在 Documents/MOM 下：
/// - Logs：应用自己写的运行日志
/// - Crashes：未捕获异常 + 上次异常退出标记
/// 导出时打包成 ZIP，直接走系统分享。
enum Diagnostics {
    static var root: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return documents.appendingPathComponent("MOM", isDirectory: true)
    }

    static var logsDirectory: URL { root.appendingPathComponent("Logs", isDirectory: true) }
    static var crashesDirectory: URL { root.appendingPathComponent("Crashes", isDirectory: true) }

    private static let runningKey = "mom.diagnostics.running"
    private static let lock = NSLock()
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        createDirectories()
        detectAbnormalExit()
        installExceptionHandler()
        writeSessionStart()
        NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { _ in
            UserDefaults.standard.set(false, forKey: runningKey)
        }
    }

    static func log(_ message: String) {
        createDirectories()
        MOMRuntimeLog.log(message)
    }

    static func record(exception: NSException) {
        createDirectories()
        let text = """
        MOM 未捕获异常
        时间：\(timestamp())
        名称：\(exception.name.rawValue)
        原因：\(exception.reason ?? "无")
        调用栈：
        \(exception.callStackSymbols.joined(separator: "\n"))
        """
        writeCrash(text, prefix: "exception")
    }

    static func recordAbnormalExitIfNeeded() {
        guard UserDefaults.standard.bool(forKey: runningKey) else { return }
        let text = """
        MOM 上次运行未正常结束
        时间：\(timestamp())
        说明：进程没有走到 willTerminate，可能是闪退、被系统终止或用户强制结束。
        这只是一个标记，具体原因需要结合系统崩溃日志（设置 → 隐私与安全性 → 分析与改进 → 分析数据）查看。
        """
        writeCrash(text, prefix: "abnormal")
    }

    static func exportArchive() throws -> URL {
        createDirectories()
        let stamp = fileStamp()
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("MOM-Diagnostics-\(stamp)", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let files = collectFiles()
        if files.isEmpty {
            try "没有采集到日志或崩溃记录。\n".write(
                to: folder.appendingPathComponent("README.txt"),
                atomically: true,
                encoding: .utf8
            )
        }
        for file in files {
            let destination = folder.appendingPathComponent(file.lastPathComponent)
            try? FileManager.default.copyItem(at: file, to: destination)
        }
        try deviceSummary().write(
            to: folder.appendingPathComponent("device.txt"),
            atomically: true,
            encoding: .utf8
        )

        let zipURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("MOM-诊断日志-\(stamp).zip")
        try? FileManager.default.removeItem(at: zipURL)
        let entries = try FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey]
        ).compactMap { url -> (String, Data)? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return (url.lastPathComponent, data)
        }
        try ZipWriter.write(entries: entries, to: zipURL)
        return zipURL
    }

    static func collectFiles() -> [URL] {
        var result: [URL] = []
        for directory in [logsDirectory, crashesDirectory, PeachPaths.logsRoot] {
            let urls = (try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            result.append(contentsOf: urls.filter {
                (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            })
        }
        return result.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    // MARK: 内部

    private static func createDirectories() {
        for directory in [root, logsDirectory, crashesDirectory] {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    private static func installExceptionHandler() {
        NSSetUncaughtExceptionHandler { exception in
            Diagnostics.record(exception: exception)
        }
    }

    private static func detectAbnormalExit() {
        recordAbnormalExitIfNeeded()
        UserDefaults.standard.set(true, forKey: runningKey)
    }

    private static func writeSessionStart() {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let text = "启动 MOM \(version) (\(build))\n系统：\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)\n"
        log(text)
    }

    private static func writeCrash(_ text: String, prefix: String) {
        createDirectories()
        let url = crashesDirectory.appendingPathComponent("\(prefix)-\(fileStamp()).log")
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: Date())
    }

    private static func fileStamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }

    private static func deviceSummary() -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let device = UIDevice.current
        return """
        MOM 诊断包
        导出时间：\(timestamp())
        应用版本：\(version) (\(build))
        系统：\(device.systemName) \(device.systemVersion)
        机型：\(device.model) / \(device.name)
        日志目录：Documents/MOM/Logs
        崩溃目录：Documents/MOM/Crashes
        说明：系统级崩溃日志不在 App 沙盒内，如需完整符号化崩溃报告，请从 iOS 设置 → 隐私与安全性 → 分析与改进 → 分析数据 中导出对应条目。
        """
    }
}

// MARK: - 最小 ZIP（store，无压缩）
/// 只依赖 Foundation，避免引入第三方归档库。
enum ZipWriter {
    struct Entry {
        let name: String
        let data: Data
        var crc: UInt32 = 0
        var offset: UInt32 = 0
    }

    static func write(entries: [(String, Data)], to url: URL) throws {
        var prepared = entries.map { Entry(name: $0.0, data: $0.1) }
        var output = Data()

        for index in prepared.indices {
            prepared[index].crc = crc32(prepared[index].data)
            prepared[index].offset = UInt32(output.count)
            let nameData = Data(prepared[index].name.utf8)
            output.le32(0x04034b50)
            output.le16(20)
            output.le16(0x0800)
            output.le16(0)
            output.le16(dosTime())
            output.le16(dosDate())
            output.le32(prepared[index].crc)
            output.le32(UInt32(prepared[index].data.count))
            output.le32(UInt32(prepared[index].data.count))
            output.le16(UInt16(nameData.count))
            output.le16(0)
            output.append(nameData)
            output.append(prepared[index].data)
        }

        let centralStart = UInt32(output.count)
        for entry in prepared {
            let nameData = Data(entry.name.utf8)
            output.le32(0x02014b50)
            output.le16(20)
            output.le16(20)
            output.le16(0x0800)
            output.le16(0)
            output.le16(dosTime())
            output.le16(dosDate())
            output.le32(entry.crc)
            output.le32(UInt32(entry.data.count))
            output.le32(UInt32(entry.data.count))
            output.le16(UInt16(nameData.count))
            output.le16(0)
            output.le16(0)
            output.le16(0)
            output.le16(0)
            output.le32(0)
            output.le32(entry.offset)
            output.append(nameData)
        }

        let centralSize = UInt32(output.count) - centralStart
        output.le32(0x06054b50)
        output.le16(0)
        output.le16(0)
        output.le16(UInt16(prepared.count))
        output.le16(UInt16(prepared.count))
        output.le32(centralSize)
        output.le32(centralStart)
        output.le16(0)
        try output.write(to: url, options: .atomic)
    }

    private static func dosTime() -> UInt16 {
        let components = Calendar.current.dateComponents([.hour, .minute, .second], from: Date())
        let hour = UInt16(components.hour ?? 0)
        let minute = UInt16(components.minute ?? 0)
        let second = UInt16((components.second ?? 0) / 2)
        return (hour << 11) | (minute << 5) | second
    }

    private static func dosDate() -> UInt16 {
        let components = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        let year = UInt16(max(0, (components.year ?? 1980) - 1980))
        let month = UInt16(components.month ?? 1)
        let day = UInt16(components.day ?? 1)
        return (year << 9) | (month << 5) | day
    }

    private static let crcTable: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = (value & 1) == 1 ? (0xEDB88320 ^ (value >> 1)) : (value >> 1)
        }
        return value
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }
}

private extension Data {
    mutating func le16(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    mutating func le32(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}