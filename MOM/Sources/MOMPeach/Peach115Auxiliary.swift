import Foundation
import MOMSecurity
import UIKit
import UniformTypeIdentifiers
import WebKit

// MARK: - 115 目录全量清单（对齐 5.1 Peach115DirectoryInventory / Loader）

public struct Peach115InventoryEntry: Hashable, Sendable {
    public let fileID: String
    public let name: String
    public let bytes: UInt64
    public let isDirectory: Bool
}

public struct Peach115DirectoryInventory: Sendable {
    public var entries: [Peach115InventoryEntry] = []
    public var complete: Bool = false
    public var missing: Bool = false
    public var errorDescription: String = ""
    public var lowercaseNames: Set<String> { Set(entries.map { $0.name.lowercased() }) }
    public var fileIDs: Set<String> { Set(entries.map(\.fileID)) }
}

public final class Peach115InventoryLoader: @unchecked Sendable {
    private let client = Peach115Client.shared
    private let cancelLock = PeachLock()
    private var cancelled = false

    public init() {}

    public func cancel() {
        cancelLock.lock()
        cancelled = true
        cancelLock.unlock()
    }

    private var isCancelled: Bool {
        cancelLock.lock()
        let value = cancelled
        cancelLock.unlock()
        return value
    }

    /// 分页列到底；任何一页失败都返回 complete=false 并附带原因，绝不把半截清单当成全量。
    public func loadDirectory(directoryID: String, accountID: String? = nil) async -> Peach115DirectoryInventory {
        var inventory = Peach115DirectoryInventory()
        var offset = 0
        let limit = 1000
        let targetAccount = accountID ?? ""
        while !isCancelled {
            do {
                let page = try await client.browseDirectory(cid: directoryID, offset: offset, limit: limit, accountID: targetAccount)
                for entry in page.entries {
                    inventory.entries.append(Peach115InventoryEntry(
                        fileID: entry.fileID.isEmpty ? entry.entryID : entry.fileID,
                        name: entry.name,
                        bytes: entry.bytes,
                        isDirectory: entry.isDirectory
                    ))
                }
                if page.entries.isEmpty || page.reachedEnd || (page.totalCount > 0 && inventory.entries.count >= page.totalCount) {
                    inventory.complete = true
                    return inventory
                }
                let next = offset + page.entries.count
                if next <= offset { inventory.complete = true; return inventory }
                offset = next
            } catch {
                if Self.isMissingDirectory(error) {
                    inventory.complete = true
                    inventory.missing = true
                    return inventory
                }
                inventory.complete = false
                inventory.errorDescription = Self.describe(error)
                return inventory
            }
        }
        inventory.complete = false
        inventory.errorDescription = "已取消"
        return inventory
    }

    public static func isMissingDirectory(_ error: Error) -> Bool {
        if let peach = error as? PeachError {
            if case .network(let status, let message) = peach {
                if status == 404 { return true }
                return message.contains("不存在") || message.lowercased().contains("not exist")
            }
            return peach.errorDescription?.contains("不存在") ?? false
        }
        let text = error.localizedDescription
        return text.contains("不存在") || text.lowercased().contains("not exist")
    }

    public static func isTransient(_ error: Error) -> Bool {
        if let peach = error as? PeachError {
            if case .network(let status, _) = peach {
                return status == 0 || status == 405 || status == 429 || status >= 500
            }
            switch peach {
            case .network: return true
            default: return false
            }
        }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain
    }

    private static func describe(_ error: Error) -> String {
        if let peach = error as? PeachError { return peach.errorDescription ?? peach.localizedDescription }
        return error.localizedDescription
    }
}

// MARK: - 115 登录凭证导出 / 导入（.peachck，仅本机文件）

public struct Peach115CredentialImportResult: Sendable {
    public let imported: Int
    public let invalid: Int
    public let message: String
    public var succeeded: Bool { imported > 0 }
    public var title: String { succeeded ? "115 凭证导入完成" : "115 凭证导入失败" }
}

public final class Peach115CredentialTransfer {
    public static let fileExtension = "peachck"
    public static let exportedTypeIdentifier = "com.hzs.mom.peachck"
    private static let formatName = "peach-115-credentials"
    private static let maximumBytes = 1024 * 1024

    public static func exportCredentials() -> URL? {
        let store = Peach115AccountStore.shared
        var accounts: [[String: Any]] = []
        for account in store.accounts {
            let cookie = store.cookie(for: account.id)
            guard !cookie.isEmpty else { continue }
            let mounts = store.mounts(for: account.id).map { mount -> [String: String] in
                ["identifier": mount.directoryID, "name": mount.name, "path": mount.path]
            }
            accounts.append([
                "nickname": account.nickname,
                "userID": account.userID,
                "cookie": cookie,
                "clientApp": account.clientApp ?? "",
                "mounts": mounts,
            ])
        }
        guard !accounts.isEmpty else {
            PeachLog("115 凭证导出失败：没有已登录账号")
            return nil
        }
        let payload: [String: Any] = [
            "format": formatName,
            "version": 1,
            "schemaVersion": 1,
            "exportedAt": Date().timeIntervalSince1970,
            "accounts": accounts,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else {
            PeachLog("115 凭证导出失败：序列化失败")
            return nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "MOM-115-\(formatter.string(from: Date())).\(fileExtension)"
        let url = PeachPaths.documentsRoot.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: PeachPaths.documentsRoot, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            PeachLog("115 凭证已导出 accounts=\(accounts.count) file=\(name)")
            return url
        } catch {
            PeachLog("115 凭证导出失败：\(error.localizedDescription)")
            return nil
        }
    }

    /// 读取凭证文件（优先 NSFileCoordinator，兼容 iCloud /「文件」App 的 security-scoped URL）。
    private static func coordinatedRead(_ url: URL) -> Data? {
        var coordinatorError: NSError?
        var coordinatedData: Data?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinatorError) { readURL in
            coordinatedData = try? Data(contentsOf: readURL)
        }
        if let coordinatedData, !coordinatedData.isEmpty { return coordinatedData }
        if let direct = try? Data(contentsOf: url), !direct.isEmpty { return direct }
        if let coordinatorError {
            PeachLog("115 凭证导入读取失败：\(coordinatorError.localizedDescription)")
        }
        return nil
    }

    /// 异步导入：逐个用 115 状态接口校验 Cookie，只写入校验成功的账号；失效凭证不会覆盖本机已有可用会话。
    public static func importCredentials(from url: URL) async -> Peach115CredentialImportResult {
        guard url.pathExtension.lowercased() == fileExtension else {
            PeachLog("115 凭证导入拒绝非 .peachck 文件 file=\(url.lastPathComponent)")
            return Peach115CredentialImportResult(imported: 0, invalid: 0, message: "只能导入 .peachck 凭证文件。")
        }
        let access = url.startAccessingSecurityScopedResource()
        let dataAndError: (Data?, String) = {
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            let fileBytes = (attributes?[.size] as? NSNumber)?.intValue ?? 0
            guard fileBytes > 0 else {
                PeachLog("115 凭证导入失败：文件为空或无法访问 file=\(url.lastPathComponent)")
                return (nil, "凭证文件为空或不可访问。")
            }
            guard fileBytes <= maximumBytes else {
                PeachLog("115 凭证导入失败：文件超过 1MB 上限 file=\(url.lastPathComponent)")
                return (nil, "凭证文件超过 1MB 上限。")
            }
            guard let data = coordinatedRead(url) else {
                PeachLog("115 凭证导入失败：无法读取文件 file=\(url.lastPathComponent)")
                return (nil, "读不到凭证文件内容，请重新从「文件」App 选择。")
            }
            return (data, "")
        }()
        guard let data = dataAndError.0 else {
            return Peach115CredentialImportResult(imported: 0, invalid: 0, message: dataAndError.1)
        }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            PeachLog("115 凭证导入失败：不是有效 JSON 对象 file=\(url.lastPathComponent)")
            return Peach115CredentialImportResult(imported: 0, invalid: 0, message: "不是有效的 .peachck 凭证文件。")
        }
        if let format = root["format"] as? String, !format.isEmpty, format != formatName {
            PeachLog("115 凭证导入失败：格式标识不匹配 format=\(format)")
            return Peach115CredentialImportResult(imported: 0, invalid: 0, message: "凭证文件格式标识不匹配（\(format)）。")
        }
        guard let rawAccounts = root["accounts"] as? [[String: Any]], !rawAccounts.isEmpty, rawAccounts.count <= 256 else {
            PeachLog("115 凭证导入失败：accounts 为空或超过 256 个上限")
            return Peach115CredentialImportResult(imported: 0, invalid: 0, message: "凭证文件中没有可导入的账号。")
        }

        var pending: [(rawNickname: String, userID: String, cookie: String, accountID: String, clientApp: String, mounts: [[String: Any]])] = []
        var invalid = 0
        var firstError = ""
        for raw in rawAccounts {
            let rawCookie = (raw["cookie"] as? String) ?? ""
            guard !rawCookie.isEmpty, rawCookie.count <= 65536 else {
                invalid += 1
                if firstError.isEmpty { firstError = "Cookie 为空或长度异常" }
                continue
            }
            do {
                let normalized = try Peach115Signer.normalizedCookie(rawCookie)
                let validated = try await Peach115Client.shared.validateCookie(normalized)
                let rawNickname = (raw["nickname"] as? String) ?? ""
                let nickname = (validated.nickname == "115 账号" && !rawNickname.isEmpty) ? rawNickname : validated.nickname
                pending.append((
                    rawNickname: nickname,
                    userID: validated.userID,
                    cookie: validated.cookie,
                    accountID: (raw["accountID"] as? String) ?? "",
                    clientApp: (raw["clientApp"] as? String) ?? "",
                    mounts: (raw["mounts"] as? [[String: Any]]) ?? []
                ))
            } catch {
                invalid += 1
                let reason = error.localizedDescription
                if firstError.isEmpty { firstError = reason }
                PeachLog("115 凭证校验未通过：\(reason)")
            }
        }
        guard !pending.isEmpty else {
            let detail = firstError.isEmpty ? "缺少有效的 UID/CID/SEID" : firstError
            return Peach115CredentialImportResult(
                imported: 0,
                invalid: invalid,
                message: "凭证文件未导入：115 判定登录态已失效（\(detail)）。请重新登录 115 后重新导出 .peachck，本机已有账号凭证未被覆盖。"
            )
        }

        // 账号库是 ObservableObject，所有 @Published 写入统一回到主线程（对齐 5.1：后台校验，主线程广播刷新）。
        let validatedItems = pending
        let imported = await MainActor.run { () -> Int in
            let store = Peach115AccountStore.shared
            var count = 0
            for item in validatedItems {
                let account: Peach115Account
                if !item.accountID.isEmpty, store.accounts.contains(where: { $0.id == item.accountID }) {
                    account = store.saveValidatedAccount(targetAccountID: item.accountID, nickname: item.rawNickname, userID: item.userID, cookie: item.cookie, clientApp: item.clientApp)
                } else if let existing = store.accounts.first(where: {
                    (!item.userID.isEmpty && $0.userID == item.userID) || (!item.rawNickname.isEmpty && $0.nickname == item.rawNickname)
                }) {
                    account = store.saveValidatedAccount(targetAccountID: existing.id, nickname: item.rawNickname, userID: item.userID, cookie: item.cookie, clientApp: item.clientApp)
                } else {
                    account = store.saveValidatedAccount(targetAccountID: "", nickname: item.rawNickname, userID: item.userID, cookie: item.cookie, clientApp: item.clientApp)
                }
                for mount in item.mounts.prefix(512) {
                    let cid = (mount["identifier"] as? String) ?? (mount["directoryID"] as? String) ?? ""
                    let name = (mount["name"] as? String) ?? ""
                    let path = (mount["path"] as? String) ?? ""
                    if !cid.isEmpty { store.addMount(accountID: account.id, directoryID: cid, name: name.isEmpty ? "115 目录" : name, path: path) }
                }
                count += 1
            }
            return count
        }
        PeachLog("115 凭证已导入 accounts=\(imported) invalid=\(invalid)")
        if invalid > 0 {
            let detail = firstError.isEmpty ? "" : "：\(firstError)"
            return Peach115CredentialImportResult(
                imported: imported,
                invalid: invalid,
                message: "已导入 \(imported) 个已校验账号；另有 \(invalid) 个凭证因登录态失效被跳过\(detail)。"
            )
        }
        return Peach115CredentialImportResult(
            imported: imported,
            invalid: 0,
            message: "已从“\(url.lastPathComponent)”导入 \(imported) 个已校验的 115 账号凭证。"
        )
    }
}

/// 从「文件」App 直接打开 .peachck 或应用内导入后的结果提示（主线程）。
@MainActor
public enum Peach115CredentialURLHandler {
    public static func handle(_ url: URL) {
        PeachLog("收到凭证文件打开 url=\(url.lastPathComponent) scheme=\(url.scheme ?? "")")
        guard url.pathExtension.lowercased() == Peach115CredentialTransfer.fileExtension else {
            PeachLog("忽略非 .peachck 文件 url=\(url.lastPathComponent)")
            return
        }
        Task.detached(priority: .userInitiated) {
            let result = await Peach115CredentialTransfer.importCredentials(from: url)
            await MainActor.run {
                presentAlert(title: result.title, message: result.message)
            }
        }
    }

    @MainActor
    public static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        guard let root = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController ?? scene?.windows.first?.rootViewController else { return nil }
        var top = root
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }

    @MainActor
    public static func presentAlert(title: String, message: String, attempt: Int = 0) {
        guard let top = topViewController() else {
            if attempt < 5 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    presentAlert(title: title, message: message, attempt: attempt + 1)
                }
            }
            return
        }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "知道了", style: .default))
        top.present(alert, animated: true)
    }
}

/// 应用内导入凭证的系统文件选择器：完全对齐 5.1 SettingsViewController 的 UIDocumentPicker 流程，
/// 使用 asCopy=true 导入副本，避免 SwiftUI .fileImporter 在部分系统版本点击文件不回调的问题。
public final class PeachDocumentPickerSession: NSObject, UIDocumentPickerDelegate {
    private static var retained: PeachDocumentPickerSession?
    private let onPick: (URL) -> Void
    private let onCancel: () -> Void

    private init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
        self.onPick = onPick
        self.onCancel = onCancel
    }

    @MainActor
    public static func present(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void = {}) {
        guard let top = Peach115CredentialURLHandler.topViewController() else {
            PeachLog("115 凭证选择器弹出失败：找不到可用窗口")
            onCancel()
            return
        }
        let session = PeachDocumentPickerSession(onPick: onPick, onCancel: onCancel)
        // 只允许选择 .peachck：自定义 UTI 已在 Info.plist 声明扩展名映射；
        // 按扩展名构造失败时回退导出 UTI，再回退 public.data 会放宽过滤，因此不提供 .data 兜底。
        let credentialType = UTType(filenameExtension: Peach115CredentialTransfer.fileExtension)
            ?? UTType(exportedAs: Peach115CredentialTransfer.exportedTypeIdentifier, conformingTo: .json)
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [credentialType], asCopy: true)
        picker.delegate = session
        picker.allowsMultipleSelection = false
        retained = session
        top.present(picker, animated: true)
        PeachLog("115 凭证选择器已弹出（仅显示 .peachck）")
    }

    public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        PeachLog("115 凭证选择器已选中 file=\(urls.first?.lastPathComponent ?? "nil") count=\(urls.count)")
        release()
        guard let url = urls.first,
              url.pathExtension.lowercased() == Peach115CredentialTransfer.fileExtension else {
            if urls.first != nil {
                PeachLog("115 凭证选择器收到非 .peachck 文件，已过滤")
            }
            onCancel()
            return
        }
        onPick(url)
    }

    public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        PeachLog("115 凭证选择器已取消")
        release()
        onCancel()
    }

    private func release() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if PeachDocumentPickerSession.retained === self { PeachDocumentPickerSession.retained = nil }
        }
    }
}

// MARK: - 广告 / 跳板 / 非正片域名过滤（对齐 5.1 PeachAdHostFilter）

public enum PeachAdHostFilter {
    private static let legitPictureHosts: Set<String> = ["pic.qnlycc.cn"]
    private static let evidenceHosts = ["sex8sex844.com", "sl2025p.com", "9989641.xyz"]
    private static let evidenceKeywords = ["sex8sex", "sl2025p", "9989641", "ksfwni"]
    private static let cheapTLDs: Set<String> = ["xyz", "top", "click", "site", "online", "icu", "fun", "live", "loan", "work", "gq", "cf", "tk", "ml", "ga", "cn"]
    private static let pathKeywords = ["/ads/", "/advert", "/popup", "/tracking/", "affiliate", "adlanding"]
    private static let nonFeatureKeywords = ["preview", "sample", "trailer", "teaser", "promo", "advert", "广告", "预告", "样片"]
    private static let adDomains: Set<String> = {
        let secureData = MOMResourceVault.data("data/PeachScrapeAdDomains")
        let legacyData: Data? = Bundle.main.url(forResource: "PeachScrapeAdDomains", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }
        guard let data = secureData ?? legacyData,
              let list = try? JSONSerialization.jsonObject(with: data) as? [String] else {
            return []
        }
        return Set(list.map { $0.lowercased() })
    }()

    public static func isAdHost(_ host: String?) -> Bool {
        let lower = (host ?? "").lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lower.isEmpty else { return false }
        if legitPictureHosts.contains(lower) { return false }
        if adDomains.contains(lower) { return true }
        for domain in adDomains where lower.hasSuffix("." + domain) { return true }
        for evidence in evidenceHosts where lower == evidence || lower.hasSuffix("." + evidence) { return true }
        for keyword in evidenceKeywords where lower.contains(keyword) { return true }
        let labels = lower.split(separator: ".").map(String.init)
        if let tld = labels.last, cheapTLDs.contains(tld), labels.count >= 2 {
            let registrable = labels[labels.count - 2]
            if registrable.count >= 6, registrable.allSatisfy({ $0.isNumber }) { return true }
        }
        if labels.count == 3, labels[0] == "pic", labels[1].count >= 5,
           labels[1].allSatisfy({ ($0.isASCII && $0.isLowercase) || $0.isNumber }),
           cheapTLDs.contains(labels[2]) {
            return true
        }
        return false
    }

    public static func isAdURL(_ url: URL?) -> Bool {
        guard let url, let host = url.host else { return false }
        if isAdHost(host) { return true }
        let lowerPath = url.path.lowercased()
        if pathKeywords.contains(where: { lowerPath.contains($0) }) { return true }
        let query = (url.query ?? "").lowercased()
        if query.contains("utm_medium=affiliate") || query.contains("adlanding") { return true }
        return false
    }

    public static func isNonFeatureMediaURL(_ url: URL?) -> Bool {
        guard let url else { return false }
        if isAdURL(url) { return true }
        let text = (url.lastPathComponent + "?" + (url.query ?? "")).lowercased()
        return nonFeatureKeywords.contains(where: { text.contains($0) })
    }

    public static func webViewBlockScript() -> String {
        let hosts = (Array(adDomains).prefix(400) + evidenceHosts).joined(separator: "|")
        return """
        (function(){
          var pattern = /(\(hosts))/i;
          function blocked(u){ try { var h = new URL(u, location.href).hostname; return pattern.test(h); } catch(e){ return false; } }
          var open = window.open;
          window.open = function(u){ if (blocked(String(u))) return null; return open.apply(window, arguments); };
          document.addEventListener('click', function(e){
            var a = e.target && e.target.closest ? e.target.closest('a[href]') : null;
            if (a && blocked(a.href)) { e.preventDefault(); e.stopPropagation(); }
          }, true);
        })();
        """
    }

    public static func contentRuleListJSON() -> String {
        let domains = Array(adDomains.prefix(600)) + evidenceHosts
        let encoded = (try? JSONSerialization.data(withJSONObject: domains)) ?? Data("[]".utf8)
        let domainsJSON = String(data: encoded, encoding: .utf8) ?? "[]"
        return """
        [{"trigger":{"url-filter":".*","if-domain":\(domainsJSON)},"action":{"type":"block"}}]
        """
    }
}
