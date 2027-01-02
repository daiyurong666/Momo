import Foundation

@MainActor
public final class HubRuntimeManager {
    public static let shared = HubRuntimeManager()

    private var runtimes: [String: HubRuntime] = [:]
    private var order: [String] = []

    public func runtime(for package: SubscriptionPackage) throws -> HubRuntime {
        let codeDigest = package.code.map { String(HubCrypto.sha256Hex($0).prefix(16)) } ?? "nocode"
        let key = "\(package.id)@\(package.version ?? "")@\(codeDigest)"
        if let existing = runtimes[key] { return existing }
        HubImageLoader.shared.registerDecrypt(package.media?.imageDecrypt)
        let runtime = try HubRuntime(package: package)
        runtimes[key] = runtime
        order.append(key)
        while order.count > 10 {
            let oldest = order.removeFirst()
            if oldest != key { runtimes.removeValue(forKey: oldest) }
        }
        HubLog.write("runtime 就绪 id=\(package.id) version=\(package.version ?? "-") code=\(codeDigest)")
        return runtime
    }
}