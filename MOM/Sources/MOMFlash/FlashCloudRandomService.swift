import Foundation
import MOMCloud

struct FlashCloudRandomResponse: Decodable {
    let ok: Bool?
    let items: [FlashCloudItem]?
    let exhausted: Bool?
    let reset: Bool?
    let sourceBlocked: Bool?
    let remaining: Int?

    enum CodingKeys: String, CodingKey {
        case ok, items, exhausted, reset, remaining
        case sourceBlocked = "source_blocked"
    }
}

struct FlashCloudItem: Decodable {
    let id: Int
    let urlCode: String?
    let videoURL: String
    let thumbURL: String?
    let duration: Int
    let account: String?
    let animeTitle: String?
    let views: Int?
    let favorites: Int?
    let pageURL: String?

    enum CodingKeys: String, CodingKey {
        case id
        case urlCode = "url_code"
        case videoURL = "video_url"
        case thumbURL = "thumb_url"
        case duration
        case account
        case animeTitle = "anime_title"
        case views
        case favorites
        case pageURL = "page_url"
    }

    var flashItem: FlashItem? {
        guard let video = URL(string: videoURL) else { return nil }
        return FlashItem(
            id: id,
            urlCode: urlCode,
            videoURL: video,
            thumbURL: thumbURL.flatMap(URL.init(string:)),
            duration: duration,
            account: account,
            animeTitle: animeTitle,
            views: views ?? 0,
            favorites: favorites ?? 0,
            pageURL: pageURL.flatMap(URL.init(string:))
        )
    }
}

enum FlashCloudRandomService {
    static let clientDefaultsKey = "MOMFlashCloudClientID"

    static func clientID() -> String {
        if let saved = UserDefaults.standard.string(forKey: clientDefaultsKey), !saved.isEmpty {
            return saved
        }
        let generated = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        UserDefaults.standard.set(generated, forKey: clientDefaultsKey)
        return generated
    }

    private static let circuitKey = "flash.random"

    static func fetch(limit: Int) async throws -> (items: [FlashItem], exhausted: Bool, reset: Bool) {
        // 云端源站受限或连续失败时熔断，直接交给本机快闪回退，避免每次刷新都白等 45 秒。
        if MOMCloudCircuitBreaker.shouldSkip(circuitKey) {
            return ([], true, false)
        }
        do {
            let response = try await MOMCloudClient.getJSON(
                FlashCloudRandomResponse.self,
                path: "/api/flash/random",
                queryItems: [
                    URLQueryItem(name: "client", value: clientID()),
                    URLQueryItem(name: "limit", value: String(limit)),
                ],
                timeout: 18
            )
            if response.sourceBlocked == true {
                MOMCloudCircuitBreaker.recordFailure(circuitKey, cooldown: 120, threshold: 1)
                return ([], true, false)
            }
            MOMCloudCircuitBreaker.recordSuccess(circuitKey)
            let items = (response.items ?? []).compactMap(\.flashItem)
            return (items, response.exhausted == true, response.reset == true)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            MOMCloudCircuitBreaker.recordFailure(circuitKey, cooldown: 90, threshold: 2)
            throw error
        }
    }
}