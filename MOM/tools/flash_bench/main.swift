import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main
struct FlashSample {
    static func main() async {
        let pages = [6, 7]
        var all: [FlashItem] = []
        var seen = Set<Int>()
        let session = URLSession(configuration: .ephemeral)
        for page in pages {
            guard let url = URL(string: "https://pektino.com/zh-CN?sort=favorite&page=\(page)") else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
            request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
            do {
                let (data, _) = try await session.data(for: request)
                guard let html = String(data: data, encoding: .utf8) else { continue }
                let parsed = FlashParser.parse(html)
                for item in parsed where seen.insert(item.id).inserted {
                    all.append(item)
                }
                FileHandle.standardError.write(Data("[flash_sample] page \(page) parsed=\(parsed.count) total=\(all.count)\n".utf8))
            } catch {
                FileHandle.standardError.write(Data("[flash_sample] page \(page) err=\(error)\n".utf8))
            }
        }
        let encoder = JSONEncoder()
        if let out = try? encoder.encode(all), let text = String(data: out, encoding: .utf8) {
            print(text)
        }
    }
}
