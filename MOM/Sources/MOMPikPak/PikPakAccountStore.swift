import Foundation
import Combine
#if canImport(Security)
import Security
#endif

/// PikPak 多账号会话存储：账号元数据落 UserDefaults，access/refresh token 落 Keychain。
@MainActor
public final class PikPakAccountStore: ObservableObject {
    public static let shared = PikPakAccountStore()

    @Published public private(set) var accounts: [PikPakAccount] = []
    @Published public var activeAccountID: String = "" {
        didSet {
            guard !activeAccountID.isEmpty else { return }
            UserDefaults.standard.set(activeAccountID, forKey: Self.activeAccountKey)
        }
    }

    private static let accountsKey = "mom.pikpak.accounts.v1"
    private static let activeAccountKey = "mom.pikpak.activeAccountID"
    private var clients: [String: PikPakClient] = [:]

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.accountsKey),
           let decoded = try? JSONDecoder().decode([PikPakAccount].self, from: data) {
            accounts = decoded
        }
        let savedActive = UserDefaults.standard.string(forKey: Self.activeAccountKey) ?? ""
        if accounts.contains(where: { $0.id == savedActive }) {
            activeAccountID = savedActive
        } else {
            activeAccountID = accounts.first(where: { self.storedSession(for: $0.id) != nil })?.id ?? accounts.first?.id ?? ""
        }
    }

    public var isLoggedIn: Bool {
        !activeSession().accessToken.isEmpty
    }

    public var activeAccount: PikPakAccount? {
        accounts.first(where: { $0.id == activeAccountID }) ?? accounts.first
    }

    public var loggedInAccounts: [PikPakAccount] {
        accounts.filter { storedSession(for: $0.id) != nil }
    }

    // MARK: - 会话

    public func session(for accountID: String) -> PikPakSession? {
        storedSession(for: accountID)
    }

    public func activeSession() -> PikPakSession {
        guard let account = activeAccount else { return PikPakSession(accessToken: "", refreshToken: "", deviceId: "", username: "") }
        return storedSession(for: account.id) ?? PikPakSession(accessToken: "", refreshToken: "", deviceId: "", username: account.username)
    }

    public func client(for accountID: String) -> PikPakClient {
        let targetID = accounts.contains(where: { $0.id == accountID }) ? accountID : (activeAccount?.id ?? accountID)
        if let cached = clients[targetID] { return cached }
        let session = storedSession(for: targetID)
        let client = PikPakClient(session: session, deviceId: session?.deviceId ?? PikPakDeviceIdentity.current())
        Task { [weak self] in
            await client.setSessionChangeHandler { [weak self] refreshed in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let id = self.accountID(for: refreshed)
                    self.storeSession(refreshed, for: id)
                    if let index = self.accounts.firstIndex(where: { $0.id == id }) {
                        if self.accounts[index].sub.isEmpty { self.accounts[index].sub = refreshed.sub }
                        self.accounts[index].lastVerifiedAt = Date()
                        self.persistAccounts()
                    }
                }
            }
        }
        clients[targetID] = client
        return client
    }

    public func activeClient() -> PikPakClient {
        client(for: activeAccount?.id ?? "")
    }

    public func hasActiveClient() -> Bool {
        isLoggedIn
    }

    // MARK: - 登录 / 登出

    @discardableResult
    public func signIn(username: String, password: String) async throws -> PikPakAccount {
        let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let device = PikPakDeviceIdentity.current()
        let client = PikPakClient(session: nil, deviceId: device)
        let session = try await client.signIn(username: trimmed, password: password)
        let account = adopt(session: session, client: client, fallbackUsername: trimmed)
        return account
    }

    @discardableResult
    public func adopt(session: PikPakSession, client: PikPakClient? = nil, fallbackUsername: String = "") -> PikPakAccount {
        let id = accountID(for: session, fallbackUsername: fallbackUsername)
        var updated = session
        if updated.username.isEmpty { updated.username = fallbackUsername }
        if updated.sub.isEmpty && id != fallbackUsername { updated.sub = id }
        let existing = accounts.first(where: { $0.id == id })
        let account = PikPakAccount(
            id: id,
            username: updated.username.isEmpty ? (existing?.username ?? fallbackUsername) : updated.username,
            nickname: existing?.nickname ?? "",
            sub: updated.sub.isEmpty ? (existing?.sub ?? "") : updated.sub,
            lastVerifiedAt: Date()
        )
        storeSession(updated, for: id)
        if let index = accounts.firstIndex(where: { $0.id == id }) {
            accounts[index] = account
        } else {
            accounts.append(account)
        }
        activeAccountID = id
        persistAccounts()
        if let client {
            let owned = client
            Task { [weak self] in
                await owned.setSessionChangeHandler { [weak self] refreshed in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.storeSession(refreshed, for: self.accountID(for: refreshed))
                        self.persistAccounts()
                    }
                }
            }
            clients[id] = owned
        } else {
            clients.removeValue(forKey: id)
        }
        return account
    }

    public func updateSession(_ session: PikPakSession, for accountID: String) {
        storeSession(session, for: accountID)
        if let index = accounts.firstIndex(where: { $0.id == accountID }) {
            accounts[index].lastVerifiedAt = Date()
            persistAccounts()
        }
        clients[accountID] = nil
    }

    public func logout(accountID: String? = nil, removeAccount: Bool = false) {
        let target = accountID ?? activeAccount?.id ?? ""
        guard !target.isEmpty else { return }
        if let client = clients[target] {
            Task { await client.signOut() }
        }
        clients.removeValue(forKey: target)
        PikPakKeychain.delete(account: Self.sessionKey(target))
        if removeAccount {
            accounts.removeAll { $0.id == target }
            if activeAccountID == target {
                activeAccountID = accounts.first(where: { storedSession(for: $0.id) != nil })?.id ?? accounts.first?.id ?? ""
            }
        } else if let index = accounts.firstIndex(where: { $0.id == target }) {
            accounts[index].lastVerifiedAt = Date()
        }
        persistAccounts()
    }

    public func removeAccount(_ accountID: String) {
        logout(accountID: accountID, removeAccount: true)
    }

    public func verifySession(accountID: String? = nil) async throws -> PikPakAccount? {
        let target = accountID ?? activeAccount?.id ?? ""
        guard !target.isEmpty else { return nil }
        let client = client(for: target)
        let session = try await client.refreshSession(force: true)
        storeSession(session, for: target)
        if let index = accounts.firstIndex(where: { $0.id == target }) {
            accounts[index].lastVerifiedAt = Date()
            persistAccounts()
        }
        return activeAccount
    }

    // MARK: - 内部

    private func accountID(for session: PikPakSession, fallbackUsername: String = "") -> String {
        if !session.sub.isEmpty { return session.sub }
        let username = session.username.isEmpty ? fallbackUsername : session.username
        if let existing = accounts.first(where: { $0.username.lowercased() == username.lowercased() && !username.isEmpty }) {
            return existing.id
        }
        return username.isEmpty ? UUID().uuidString : username
    }

    private static func sessionKey(_ id: String) -> String { "pikpak.session.\(id)" }

    private func storedSession(for accountID: String) -> PikPakSession? {
        guard !accountID.isEmpty else { return nil }
        if let data = PikPakKeychain.getData(account: Self.sessionKey(accountID)),
           let session = try? JSONDecoder().decode(PikPakSession.self, from: data) {
            return session
        }
        return nil
    }

    private func storeSession(_ session: PikPakSession, for accountID: String) {
        guard !accountID.isEmpty, let data = try? JSONEncoder().encode(session) else { return }
        PikPakKeychain.setData(data, account: Self.sessionKey(accountID))
    }

    private func persistAccounts() {
        if let data = try? JSONEncoder().encode(accounts) {
            UserDefaults.standard.set(data, forKey: Self.accountsKey)
        }
    }
}

/// 轻量 Keychain 封装；非 Apple 平台（Linux 夹具测试）退回 UserDefaults 以保持可编译。
enum PikPakKeychain {
    private static let service = "com.mom.pikpak"

    static func setData(_ data: Data, account: String) {
        #if canImport(Security)
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
        #else
        UserDefaults.standard.set(data, forKey: "\(service).\(account)")
        #endif
    }

    static func getData(account: String) -> Data? {
        #if canImport(Security)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
        #else
        return UserDefaults.standard.data(forKey: "\(service).\(account)")
        #endif
    }

    static func delete(account: String) {
        #if canImport(Security)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        #else
        UserDefaults.standard.removeObject(forKey: "\(service).\(account)")
        #endif
    }
}