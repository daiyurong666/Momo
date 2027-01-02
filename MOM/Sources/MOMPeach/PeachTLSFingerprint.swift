import Foundation

// MARK: - TLS / HTTP2 指纹画像（对齐 Scrapling Fetcher TLS fingerprint + header order）
// 说明：iOS 公共 URLSession 无法自定义 ClientHello 的 cipher 顺序；本模块提供
// 可测试的 ClientHello 构造器（供自定义传输层/远端网关使用）与系统层可落地配置。

public enum PeachTLSProfile: String, Codable, CaseIterable, Sendable {
    case chrome124
    case safari17
    case firefox126

    public var displayName: String {
        switch self {
        case .chrome124: return "Chrome 124"
        case .safari17: return "Safari 17"
        case .firefox126: return "Firefox 126"
        }
    }
}

public struct PeachTLSFingerprint: Codable, Equatable, Sendable {
    public let profile: PeachTLSProfile
    public let tlsVersions: [String]
    public let cipherSuitesHex: [String]
    public let extensionNames: [String]
    public let alpnProtocols: [String]
    public let http2Settings: [String]
    public let headerOrder: [String]
    public let userAgent: String

    public var ja3LikeString: String {
        "\(profile.rawValue)|\(tlsVersions.joined(separator: ","))|\(cipherSuitesHex.joined(separator: "-"))|\(extensionNames.joined(separator: "-"))|\(alpnProtocols.joined(separator: "-"))"
    }

    /// URLSession 系统栈支持情况：可设置 TLS 最低版本与 ALPN；cipher/扩展顺序由系统决定。
    public func appleTransportDescription() -> String {
        "TLSmin=\(tlsVersions.last ?? "TLS 1.2"); ALPN=\(alpnProtocols.joined(separator: ",")); cipher/extension order controlled by BoringSSL/Network.framework"
    }
}

public enum PeachTLSFingerprintBuilder {
    public static let platformLimitation = "iOS 公共 URLSession 不允许自定义 ClientHello cipher/扩展顺序；ClientHello 描述器用于网关/自定义传输层，系统栈仅落地 TLS 版本、ALPN、UA 与请求头顺序"

    public static func fingerprint(for profile: PeachTLSProfile) -> PeachTLSFingerprint {
        switch profile {
        case .chrome124:
            return PeachTLSFingerprint(
                profile: .chrome124,
                tlsVersions: ["TLS 1.3", "TLS 1.2"],
                cipherSuitesHex: ["1301", "1302", "1303", "c02b", "c02f", "cca9", "cca8", "c02c", "c030", "c00a", "c009", "c013", "c014", "009c", "009d", "002f", "0035"],
                extensionNames: [
                    "server_name", "extended_master_secret", "renegotiation_info", "supported_groups",
                    "ec_point_formats", "session_ticket", "application_layer_protocol_negotiation",
                    "status_request", "signature_algorithms", "signed_certificate_timestamp",
                    "key_share", "psk_key_exchange_modes", "supported_versions",
                    "compress_certificate", "application_settings", "padding"
                ],
                alpnProtocols: ["h2", "http/1.1"],
                http2Settings: ["HEADER_TABLE_SIZE=65536", "ENABLE_PUSH=0", "MAX_CONCURRENT_STREAMS=1000", "INITIAL_WINDOW_SIZE=6291456", "MAX_HEADER_LIST_SIZE=262144"],
                headerOrder: ["Host", "Connection", "Content-Length", "Cache-Control", "sec-ch-ua", "sec-ch-ua-mobile", "sec-ch-ua-platform", "Origin", "Content-Type", "Upgrade-Insecure-Requests", "User-Agent", "Accept", "Sec-Fetch-Site", "Sec-Fetch-Mode", "Sec-Fetch-User", "Sec-Fetch-Dest", "Referer", "Accept-Encoding", "Accept-Language", "Cookie"],
                userAgent: PeachBrowserProfile.desktop.userAgent
            )
        case .safari17:
            return PeachTLSFingerprint(
                profile: .safari17,
                tlsVersions: ["TLS 1.3", "TLS 1.2"],
                cipherSuitesHex: ["1301", "1302", "1303", "c02c", "c02b", "cca9", "cca8", "c030", "c02f", "c00a", "c009", "c013", "c014", "009c", "009d", "002f", "0035"],
                extensionNames: [
                    "server_name", "renegotiation_info", "extended_master_secret", "supported_groups",
                    "ec_point_formats", "application_layer_protocol_negotiation", "status_request",
                    "signature_algorithms", "signed_certificate_timestamp", "key_share",
                    "psk_key_exchange_modes", "supported_versions", "session_ticket"
                ],
                alpnProtocols: ["h2", "http/1.1"],
                http2Settings: ["HEADER_TABLE_SIZE=4096", "ENABLE_PUSH=0", "MAX_CONCURRENT_STREAMS=100", "INITIAL_WINDOW_SIZE=2097152", "MAX_HEADER_LIST_SIZE=65536"],
                headerOrder: ["Host", "Accept", "Content-Type", "Origin", "Accept-Language", "Accept-Encoding", "User-Agent", "Referer", "Connection", "Cookie"],
                userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Safari/605.1.15"
            )
        case .firefox126:
            return PeachTLSFingerprint(
                profile: .firefox126,
                tlsVersions: ["TLS 1.3", "TLS 1.2"],
                cipherSuitesHex: ["1301", "1303", "1302", "c02b", "c02f", "cca9", "cca8", "c02c", "c030", "c00a", "c009", "c013", "c014", "009c", "009d", "002f", "0035"],
                extensionNames: [
                    "server_name", "extended_master_secret", "supported_groups", "ec_point_formats",
                    "session_ticket", "application_layer_protocol_negotiation", "status_request",
                    "signature_algorithms", "signed_certificate_timestamp", "key_share",
                    "psk_key_exchange_modes", "supported_versions", "compress_certificate",
                    "delegated_credentials", "record_size_limit", "padding"
                ],
                alpnProtocols: ["h2", "http/1.1"],
                http2Settings: ["HEADER_TABLE_SIZE=65536", "ENABLE_PUSH=0", "MAX_CONCURRENT_STREAMS=1000", "INITIAL_WINDOW_SIZE=131072", "MAX_HEADER_LIST_SIZE=262144"],
                headerOrder: ["Host", "User-Agent", "Accept", "Accept-Language", "Accept-Encoding", "Connection", "Upgrade-Insecure-Requests", "Sec-Fetch-Dest", "Sec-Fetch-Mode", "Sec-Fetch-Site", "Sec-Fetch-User", "Cookie"],
                userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:126.0) Gecko/20100101 Firefox/126.0"
            )
        }
    }

    public static func allFingerprints() -> [PeachTLSFingerprint] {
        PeachTLSProfile.allCases.map { fingerprint(for: $0) }
    }

    // MARK: - TLS ClientHello 编码器（RFC 8446 / RFC 6066）

    public static func clientHelloRecord(profile: PeachTLSProfile, serverName: String) -> Data {
        let fp = fingerprint(for: profile)
        var body = Data()
        body.append(contentsOf: [0x03, 0x03]) // legacy_version TLS 1.2
        // Deterministic 32-byte random (for reproducible fingerprint tests).
        var seed: UInt64 = 0x9E3779B97F4A7C15
        for byte in fp.profile.rawValue.utf8 { seed = seed &* 0x100000001B3 ^ UInt64(byte) }
        for _ in 0..<32 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            body.append(UInt8((seed >> 33) & 0xFF))
        }
        var sessionID = Data()
        let sessionBase = Int(seed % 251)
        for index in 0..<32 { sessionID.append(UInt8((sessionBase + index * 17) & 0xFF)) }
        body.append(UInt8(sessionID.count))
        body.append(sessionID)

        var ciphers = Data()
        for hex in fp.cipherSuitesHex {
            if let value = UInt16(hex, radix: 16) {
                ciphers.append(UInt8((value >> 8) & 0xFF))
                ciphers.append(UInt8(value & 0xFF))
            }
        }
        body.append(UInt8((ciphers.count >> 8) & 0xFF))
        body.append(UInt8(ciphers.count & 0xFF))
        body.append(ciphers)
        body.append(contentsOf: [0x01, 0x00]) // compression_methods: null

        var extensions = Data()
        for name in fp.extensionNames {
            guard let type = extensionType(for: name) else { continue }
            let payload = extensionPayload(name: name, host: serverName, alpn: fp.alpnProtocols, versions: fp.tlsVersions)
            extensions.append(contentsOf: [UInt8((type >> 8) & 0xFF), UInt8(type & 0xFF)])
            extensions.append(contentsOf: [UInt8((payload.count >> 8) & 0xFF), UInt8(payload.count & 0xFF)])
            extensions.append(payload)
        }
        body.append(contentsOf: [UInt8((extensions.count >> 8) & 0xFF), UInt8(extensions.count & 0xFF)])
        body.append(extensions)

        var handshake = Data([0x01])
        let length = body.count
        handshake.append(contentsOf: [UInt8((length >> 16) & 0xFF), UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF)])
        handshake.append(body)

        var record = Data([0x16, 0x03, 0x01])
        let recordLength = handshake.count
        record.append(contentsOf: [UInt8((recordLength >> 8) & 0xFF), UInt8(recordLength & 0xFF)])
        record.append(handshake)
        return record
    }

    public struct ParsedClientHello: Equatable, Sendable {
        public let legacyVersion: UInt16
        public let cipherSuites: [UInt16]
        public let extensionTypes: [UInt16]
        public let serverName: String?
        public let alpn: [String]
        public let supportedVersions: [UInt16]
    }

    public static func parseClientHello(_ record: Data) -> ParsedClientHello? {
        let bytes = [UInt8](record)
        guard bytes.count > 9, bytes[0] == 0x16, bytes[5] == 0x01 else { return nil }
        var offset = 9
        guard offset + 2 + 32 <= bytes.count else { return nil }
        let legacyVersion = UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
        offset += 2 + 32
        guard offset < bytes.count else { return nil }
        let sessionLength = Int(bytes[offset]); offset += 1 + sessionLength
        guard offset + 2 <= bytes.count else { return nil }
        let cipherLength = Int(bytes[offset]) << 8 | Int(bytes[offset + 1]); offset += 2
        guard offset + cipherLength <= bytes.count else { return nil }
        var ciphers: [UInt16] = []
        var cursor = offset
        while cursor + 1 < offset + cipherLength {
            ciphers.append(UInt16(bytes[cursor]) << 8 | UInt16(bytes[cursor + 1]))
            cursor += 2
        }
        offset += cipherLength
        guard offset < bytes.count else { return nil }
        let compressionLength = Int(bytes[offset]); offset += 1 + compressionLength
        guard offset + 2 <= bytes.count else { return nil }
        let extensionsLength = Int(bytes[offset]) << 8 | Int(bytes[offset + 1]); offset += 2
        let end = min(bytes.count, offset + extensionsLength)
        var types: [UInt16] = []
        var serverName: String?
        var alpn: [String] = []
        var versions: [UInt16] = []
        while offset + 4 <= end {
            let type = UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
            let length = Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            offset += 4
            guard offset + length <= end else { return nil }
            let payload = Array(bytes[offset..<(offset + length)])
            types.append(type)
            switch type {
            case 0x0000: // server_name
                if payload.count >= 5 {
                    let nameLength = Int(payload[3]) << 8 | Int(payload[4])
                    if payload.count >= 5 + nameLength {
                        serverName = String(bytes: payload[5..<(5 + nameLength)], encoding: .utf8)
                    }
                }
            case 0x0010: // ALPN
                if payload.count >= 2 {
                    var cursor = 2
                    while cursor < payload.count {
                        let itemLength = Int(payload[cursor]); cursor += 1
                        guard cursor + itemLength <= payload.count else { break }
                        if let text = String(bytes: payload[cursor..<(cursor + itemLength)], encoding: .utf8) { alpn.append(text) }
                        cursor += itemLength
                    }
                }
            case 0x002B: // supported_versions
                if payload.count >= 1 {
                    var cursor = 1
                    while cursor + 1 < payload.count {
                        versions.append(UInt16(payload[cursor]) << 8 | UInt16(payload[cursor + 1]))
                        cursor += 2
                    }
                }
            default:
                break
            }
            offset += length
        }
        return ParsedClientHello(
            legacyVersion: legacyVersion,
            cipherSuites: ciphers,
            extensionTypes: types,
            serverName: serverName,
            alpn: alpn,
            supportedVersions: versions
        )
    }

    private static func extensionType(for name: String) -> UInt16? {
        switch name {
        case "server_name": return 0x0000
        case "status_request": return 0x0005
        case "supported_groups": return 0x000A
        case "ec_point_formats": return 0x000B
        case "signature_algorithms": return 0x000D
        case "application_layer_protocol_negotiation": return 0x0010
        case "signed_certificate_timestamp": return 0x0012
        case "padding": return 0x0015
        case "extended_master_secret": return 0x0017
        case "compress_certificate": return 0x001B
        case "record_size_limit": return 0x001C
        case "delegated_credentials": return 0x0022
        case "session_ticket": return 0x0023
        case "psk_key_exchange_modes": return 0x002D
        case "supported_versions": return 0x002B
        case "key_share": return 0x0033
        case "application_settings": return 0x4469
        case "renegotiation_info": return 0xFF01
        default: return nil
        }
    }

    private static func extensionPayload(name: String, host: String, alpn: [String], versions: [String]) -> Data {
        var data = Data()
        switch name {
        case "server_name":
            let hostBytes = Array(host.utf8)
            let entryLength = hostBytes.count + 3
            data.append(contentsOf: [UInt8((entryLength >> 8) & 0xFF), UInt8(entryLength & 0xFF), 0x00, UInt8((hostBytes.count >> 8) & 0xFF), UInt8(hostBytes.count & 0xFF)])
            data.append(contentsOf: hostBytes)
        case "renegotiation_info":
            data.append(0x00)
        case "supported_groups":
            data.append(contentsOf: [0x00, 0x08, 0x00, 0x1D, 0x00, 0x17, 0x00, 0x18, 0x00, 0x19])
        case "ec_point_formats":
            data.append(contentsOf: [0x01, 0x00])
        case "signature_algorithms":
            data.append(contentsOf: [0x00, 0x0C, 0x04, 0x03, 0x08, 0x04, 0x04, 0x01, 0x05, 0x03, 0x08, 0x05, 0x06, 0x01])
        case "application_layer_protocol_negotiation":
            var inner = Data()
            for proto in alpn {
                let bytes = Array(proto.utf8)
                inner.append(UInt8(bytes.count))
                inner.append(contentsOf: bytes)
            }
            data.append(contentsOf: [UInt8((inner.count >> 8) & 0xFF), UInt8(inner.count & 0xFF)])
            data.append(inner)
        case "supported_versions":
            var versionBytes: [UInt8] = []
            if versions.contains("TLS 1.3") { versionBytes += [0x03, 0x04] }
            if versions.contains("TLS 1.2") { versionBytes += [0x03, 0x03] }
            if versions.contains("TLS 1.1") { versionBytes += [0x03, 0x02] }
            if versions.contains("TLS 1.0") { versionBytes += [0x03, 0x01] }
            data.append(UInt8(versionBytes.count))
            data.append(contentsOf: versionBytes)
        case "key_share":
            data.append(contentsOf: [0x00, 0x24, 0x00, 0x1D, 0x00, 0x20])
            data.append(Data(repeating: 0x5A, count: 32))
        case "psk_key_exchange_modes":
            data.append(contentsOf: [0x01, 0x01])
        case "compress_certificate":
            data.append(contentsOf: [0x02, 0x00, 0x02])
        case "application_settings":
            data.append(contentsOf: [0x00, 0x02, 0x00, 0x02])
        case "record_size_limit":
            data.append(contentsOf: [0x40, 0x01])
        case "status_request":
            data.append(contentsOf: [0x01, 0x00, 0x00, 0x00, 0x00])
        case "padding":
            data.append(Data(repeating: 0x00, count: 16))
        default:
            break
        }
        return data
    }
}