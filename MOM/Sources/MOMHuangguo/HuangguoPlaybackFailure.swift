import Foundation
import AVFoundation

/// 5.1 `presentNetworkConditionForError:` 与 `PeachNetworkConditionClassifier` 的分类口径，
/// 供黄果播放器失败页使用。网络层能拿到的 HTTP 状态码必须一并传入，避免把 403 误判成 502。
enum HGPlaybackFailure: Equatable {
    case offline
    case proxyUnavailable
    case proxyNodeFailure
    case edgeGatewayUnavailable
    case dns
    case tls
    case timeout
    case connectionLost
    case weakNetwork
    case cannotConnect
    case serverRefused(String)
    case sourceMissing(String)
    case serverError(String)
    case rejected(String)
    case line(String)
    case gateway(String)
    case engineReset
    case sniffUnavailable
    case unknown(String)

    var title: String {
        switch self {
        case .offline:
            return "当前没有网络"
        case .proxyUnavailable:
            return "代理不可用"
        case .proxyNodeFailure:
            return "代理节点失效"
        case .edgeGatewayUnavailable:
            return "边缘网关不可用"
        case .dns:
            return "域名解析失败"
        case .tls:
            return "安全连接失败"
        case .timeout:
            return "连接超时"
        case .connectionLost:
            return "连接已中断"
        case .weakNetwork:
            return "当前网络较弱"
        case .cannotConnect:
            return "无法连接服务器"
        case .serverRefused:
            return "源站拒绝访问"
        case .sourceMissing:
            return "视频地址已失效"
        case .serverError:
            return "源站服务异常"
        case .rejected:
            return "源站拒绝访问"
        case .line:
            return "线路不可用"
        case .gateway:
            return "本地播放网关异常"
        case .engineReset:
            return "系统播放服务被重置"
        case .sniffUnavailable:
            return "解析未命中"
        case .unknown:
            return "播放失败"
        }
    }

    var message: String {
        switch self {
        case .offline:
            return "请检查蜂窝网络或 Wi-Fi 后重试。"
        case .proxyUnavailable:
            return "系统代理端口无法连接，请检查代理 App 是否在运行。"
        case .proxyNodeFailure:
            return "代理可达，但当前节点连不上视频源；请切换节点后重试。"
        case .edgeGatewayUnavailable:
            return "边缘网关已启用但节点全部不可达；可关闭网关后重试。"
        case .dns:
            return "当前网络无法解析源站域名，请检查 DNS 或代理。"
        case .tls:
            return "TLS 握手失败，可能是网络代理、证书或线路问题。"
        case .timeout:
            return "网络响应过慢，已停止等待；可稍后重试或切换线路。"
        case .connectionLost:
            return "连接被中断，可能是弱网抖动、节点断开或源站重置。"
        case .weakNetwork:
            return "短时间内多次缓冲，已尝试切换线路；建议切换网络或稍后重试。"
        case .cannotConnect:
            return "无法建立连接，源站可能不可达或当前线路已失效。"
        case .serverRefused(let text):
            return text
        case .sourceMissing(let text):
            return text
        case .serverError(let text):
            return text
        case .rejected(let text):
            return text
        case .line(let text):
            return text
        case .gateway(let text):
            return text
        case .engineReset:
            return "系统媒体服务被重置，点重试会重新装载当前分集。"
        case .sniffUnavailable:
            return "黄果分集解析未命中，线路恢复重试仍未成功，且本源详情页不支持网页嗅探；请稍后重试或在设置-黄果线路中手动切换。"
        case .unknown(let text):
            return text
        }
    }

    var canSwitchLine: Bool {
        switch self {
        case .offline, .dns, .sniffUnavailable, .weakNetwork:
            return false
        default:
            return true
        }
    }

    static func classify(_ error: Error, httpStatus: Int = 0) -> HGPlaybackFailure {
        if httpStatus > 0, let statusFailure = failure(forHTTPStatus: httpStatus) {
            return statusFailure
        }

        if let hg = error as? HGError {
            switch hg {
            case .http(let code, let text):
                if let statusFailure = failure(forHTTPStatus: code) { return statusFailure }
                return .line(text.isEmpty ? "源站返回 HTTP \(code)" : text)
            case .network(let text):
                let lower = text.lowercased()
                if lower.contains("offline") || lower.contains("not connected") || lower.contains("无网络") {
                    return .offline
                }
                if lower.contains("timeout") || lower.contains("timed out") || lower.contains("超时") {
                    return .timeout
                }
                if lower.contains("connection lost") || lower.contains("连接中断") {
                    return .connectionLost
                }
                if lower.contains("proxy") || lower.contains("代理") {
                    return .proxyUnavailable
                }
                if lower.contains("网关") || lower.contains("gateway") {
                    return .gateway(text)
                }
                return .cannotConnect
            case .invalidResponse(let text):
                return .unknown(text)
            case .business(let text):
                return .rejected(text)
            case .empty(let text):
                return .unknown(text)
            }
        }

        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNotConnectedToInternet:
                return .offline
            case NSURLErrorNetworkConnectionLost:
                return .connectionLost
            case NSURLErrorTimedOut:
                return .timeout
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
                return .dns
            case NSURLErrorSecureConnectionFailed,
                 NSURLErrorServerCertificateHasBadDate,
                 NSURLErrorServerCertificateUntrusted,
                 NSURLErrorServerCertificateHasUnknownRoot,
                 NSURLErrorServerCertificateNotYetValid,
                 NSURLErrorClientCertificateRejected,
                 NSURLErrorClientCertificateRequired:
                return .tls
            case NSURLErrorCannotConnectToHost, NSURLErrorCannotLoadFromNetwork:
                return .cannotConnect
            default:
                return .cannotConnect
            }
        }

        if ns.domain == AVFoundationErrorDomain || ns.domain == "AVFoundationErrorDomain" {
            switch ns.code {
            case AVError.mediaServicesWereReset.rawValue:
                return .engineReset
            case AVError.decoderNotFound.rawValue, AVError.decoderTemporarilyUnavailable.rawValue:
                return .unknown("当前视频编码不受支持，已停止解码。")
            default:
                return .unknown(ns.localizedDescription)
            }
        }

        return .unknown(error.localizedDescription)
    }

    static func failure(forHTTPStatus status: Int) -> HGPlaybackFailure? {
        switch status {
        case 401, 403, 429:
            return .serverRefused("源站返回 HTTP \(status)：防盗链、限额或权限不足。")
        case 404, 410:
            return .sourceMissing("源站返回 HTTP \(status)：该分集已下架或地址已失效。")
        case 500...599:
            return .serverError("源站返回 HTTP \(status)：服务端异常，请稍后重试。")
        default:
            return nil
        }
    }
}