import Foundation

/// 5.1 番号链刮削引擎：所有 28 个站点解析逐源移植；每个结果都做原始番号一致复核。
public enum PeachScraperEngine {
    public static let codePattern = "(?:FC2[-_. ]?(?:PPV)?[-_. ]?[0-9]{5,}|(?<![A-Z0-9])(?:[0-9]{3}|7|49)?[A-Z]{2,8}-?[0-9]{2,5}[A-Z]{0,2}(?![A-Z0-9])|(?<![0-9])[0-9]{6}[-_][0-9]{2,4}(?![0-9]))"

    public static func metadata(for code: String, source: PeachScraperSourceKind) async throws -> PeachMediaMetadata {
        try await fetchMetadata(query: code, originalCode: code, source: source, allowMismatch: false)
    }

    /// 5.1 手动搜索同口径：查询词不构成可识别番号（名称/关键词）时放宽同号拒绝，直接接受来源返回候选。
    public static func searchMetadata(for query: String, source: PeachScraperSourceKind) async throws -> PeachMediaMetadata {
        let allowMismatch = PeachScraperSourceChain.codeType(forCode: query) == .unknown
        return try await fetchMetadata(query: query, originalCode: query, source: source, allowMismatch: allowMismatch)
    }

    private static func fetchMetadata(query input: String, originalCode: String, source: PeachScraperSourceKind, allowMismatch: Bool) async throws -> PeachMediaMetadata {
        try Task.checkCancellation()
        let trimmedInput = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInput.isEmpty else { throw PeachScrapeFailure.miss("搜索词为空") }
        var variants = allowMismatch ? [trimmedInput] : queryVariants(trimmedInput)
        if variants.isEmpty { variants = [trimmedInput] }
        var lastFailure: PeachScrapeFailure = .miss("\(source.title) 搜索完成，没有匹配结果")
        for variant in variants {
            try Task.checkCancellation()
            do {
                let candidate = try await query(code: variant, originalCode: originalCode, source: source)
                // Vixen 官方站按搜索词返回作品页，站点标题不带日式番号，允许按搜索词直接接收首条命中。
                let same = source == .onepondo || source == .dmm || source == .fanza || source == .vixenNetwork || sameCode(originalCode, candidate.normalizedNumber)
                if allowMismatch || same {
                    return try finalize(candidate, code: originalCode, source: source)
                }
                throw PeachScrapeFailure.transient("\(source.title) 返回作品与原始番号不一致，已拒绝")
            } catch let failure as PeachScrapeFailure {
                lastFailure = failure
                if case .miss = failure { continue }
                throw failure
            } catch let error as PeachError {
                if error.isCancellation { throw PeachScrapeFailure.cancelled }
                throw mapError(error, source: source)
            } catch {
                if Task.isCancelled { throw PeachScrapeFailure.cancelled }
                throw PeachScrapeFailure.transient("\(source.title) 解析失败：\(error.localizedDescription)")
            }
        }
        throw lastFailure
    }

    private static func query(code: String, originalCode: String, source: PeachScraperSourceKind) async throws -> PeachMediaMetadata {
        switch source {
        case .javranking: return try await javRanking(code: code)
        case .jable: return try await jable(code: code)
        case .whos: return try await whos(code: code)
        case .dmm: return try await dmm(code: code)
        case .fanza: return try await fanza(code: code)
        case .onepondo: return try await onepondo(code: code)
        case .kmib: return try await kmib(code: code)
        case .fc2: return try await fc2(code: code)
        case .fc2cmadb: return try await fc2cmadb(code: code)
        case .fc2ppvdb: return try await fc2ppvdb(code: code)
        case .javten: return try await javten(code: code)
        case .avbase: return try await avbase(code: code)
        case .javbus: return try await javbus(code: code)
        case .javdb: return try await javdb(code: code)
        case .javlibrary: return try await javlibrary(code: code)
        case .sougouwiki, .av_neme, .av_name: return try await seesaa(code: code, source: source)
        case .r18dev: return try await r18dev(code: code)
        case .javarchive: return try await javArchive(code: code)
        case .fc2club: return try await fc2Club(code: code)
        case .freejavbt: return try await freeJavBT(code: code)
        case .airav: return try await airav(code: code)
        case .avsox: return try await avsox(code: code)
        case .prestige: return try await prestige(code: code)
        case .mgstage: return try await mgstage(code: code)
        case .faleno:
            guard ["FSDSS", "FCDSS", "FNS", "MGOLD", "JIMMY"].contains(seriesPrefix(code)) else { throw PeachScrapeFailure.miss("FALENO 只收自家番号，前缀不匹配") }
            return try await wpWorks(code: code, host: "faleno.jp", restPrefix: "/top", studio: "FALENO", sourceName: "FALENO")
        case .dahlia:
            guard seriesPrefix(code) == "DLDSS" else { throw PeachScrapeFailure.miss("DAHLIA 只收自家番号，前缀不匹配") }
            return try await wpWorks(code: code, host: "dahlia-av.jp", restPrefix: "", studio: "DAHLIA", sourceName: "DAHLIA")
        case .makers: return try await makers(code: code)
        case .vixenNetwork:
            return try await vixen(code: code)
        case .stashdb, .theporndb:
            throw PeachScrapeFailure.miss("\(source.title) 需要个人 API Key，未配置时跳过")
        }
    }

    // MARK: - Vixen Media Group（欧美片商官方，无个人 Key 的欧美来源）

    static func vixen(code: String) async throws -> PeachMediaMetadata {
        let encoded = code.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? code
        let searchURL = "https://www.vixen.com/search?q=\(encoded)"
        let result = try await request(urlString: searchURL, source: .vixenNetwork, headers: ["Accept": "text/html,application/xhtml+xml"])
        let structured = parseVixenMetadata(in: result.text, base: result.url)
        if let first = structured.first {
            return try vixenFilled(first, sourceCode: code)
        }
        // 搜索页没有 JSON-LD 时，取第一条场景/视频链接进详情页解析结构化数据。
        let anchors = anchorBlocks(in: result.text)
        let candidateHref = anchors.compactMap { anchor -> String? in
            let href = anchor.href.lowercased()
            guard href.contains("/scene") || href.contains("/video") || href.contains("/watch") else { return nil }
            guard !anchor.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return anchor.href
        }.first
        guard let candidateHref, let detailURL = URL(string: candidateHref, relativeTo: result.url)?.absoluteURL else {
            throw PeachScrapeFailure.miss("Vixen 搜索没有匹配的结果")
        }
        let detail = try await request(urlString: detailURL.absoluteString, source: .vixenNetwork, headers: ["Referer": searchURL, "Accept": "text/html,application/xhtml+xml"])
        if var metadata = parseVixenMetadata(in: detail.text, base: detail.url).first {
            if metadata.title.isEmpty { metadata.title = anchorText(for: candidateHref, in: result.text) }
            if metadata.posterURLString.isEmpty { metadata.posterURLString = ogImage(in: detail.text, base: detail.url) }
            return try vixenFilled(metadata, sourceCode: code)
        }
        var fallback = newMetadata(source: .vixenNetwork, code: code)
        fallback.title = anchorText(for: candidateHref, in: result.text)
        fallback.posterURLString = ogImage(in: result.text, base: result.url)
        fallback.country = "欧美"
        guard !fallback.title.isEmpty || !fallback.posterURLString.isEmpty else {
            throw PeachScrapeFailure.miss("Vixen 详情页没有可读元数据")
        }
        return fallback
    }

    private static func anchorText(for href: String, in html: String) -> String {
        anchorBlocks(in: html).first(where: { $0.href == href })?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private static func vixenFilled(_ input: PeachMediaMetadata, sourceCode: String) throws -> PeachMediaMetadata {
        var metadata = input
        metadata.sourceName = PeachScraperSourceKind.vixenNetwork.rawValue
        metadata.country = "欧美"
        metadata.normalizedNumber = sourceCode
        metadata.normalizedTitle = metadata.title.isEmpty ? sourceCode : metadata.title
        metadata.adultVerified = true
        metadata.ageKnown = true
        metadata.minimumPerformerAge = 18
        guard !metadata.title.isEmpty || !metadata.posterURLString.isEmpty else {
            throw PeachScrapeFailure.transient("Vixen 没有返回可用元数据")
        }
        return metadata
    }

    private static func parseVixenMetadata(in html: String, base: URL?) -> [PeachMediaMetadata] {
        var results: [PeachMediaMetadata] = []
        let scripts = PeachText.allMatches("<script[^>]*type=\"application/ld\\+json\"[^>]*>([\\s\\S]*?)</script>", in: html)
        for script in scripts {
            guard let data = script.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) else { continue }
            collectVixenNodes(json, base: base, into: &results)
        }
        // 同一作品避免重复。
        var seen = Set<String>()
        return results.filter { item in
            let key = "\(item.title)|\(item.posterURLString)|\(item.releaseDate)"
            return seen.insert(key).inserted
        }
    }

    private static func collectVixenNodes(_ node: Any, base: URL?, into results: inout [PeachMediaMetadata]) {
        if let array = node as? [Any] {
            for item in array { collectVixenNodes(item, base: base, into: &results) }
            return
        }
        guard let dict = node as? [String: Any] else { return }
        if let graph = dict["@graph"] { collectVixenNodes(graph, base: base, into: &results) }
        if let list = dict["itemListElement"] { collectVixenNodes(list, base: base, into: &results) }
        let typeText: String
        if let text = dict["@type"] as? String { typeText = text.lowercased() }
        else if let types = dict["@type"] as? [String] { typeText = types.joined(separator: ",").lowercased() }
        else { typeText = "" }
        let isMedia = typeText.contains("movie") || typeText.contains("videoobject") || typeText.contains("episode")
        if isMedia {
            let title = (dict["name"] as? String ?? dict["headline"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let date = httpDateISO(dict["datePublished"] ?? dict["uploadDate"])
            let description = (dict["description"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var imageURL = ""
            if let image = dict["image"] as? String { imageURL = image }
            else if let image = dict["image"] as? [String: Any] { imageURL = image["url"] as? String ?? image["contentUrl"] as? String ?? "" }
            else if let image = dict["thumbnailUrl"] as? String { imageURL = image }
            var actors: [String] = []
            func appendActor(_ value: Any?) {
                if let name = value as? String, !name.isEmpty { if !actors.contains(name) { actors.append(name) } }
                else if let person = value as? [String: Any], let name = person["name"] as? String, !name.isEmpty { if !actors.contains(name) { actors.append(name) } }
            }
            if let actor = dict["actor"] {
                if let list = actor as? [Any] { list.forEach { appendActor($0) } } else { appendActor(actor) }
            }
            if let performer = dict["performer"] {
                if let list = performer as? [Any] { list.forEach { appendActor($0) } } else { appendActor(performer) }
            }
            let genres: [String] = (dict["genre"] as? [String]) ?? (dict["genre"] as? String).map { [$0] } ?? []
            if !title.isEmpty || !imageURL.isEmpty || !date.isEmpty {
                var metadata = newMetadata(source: .vixenNetwork, code: "")
                metadata.title = title
                metadata.releaseDate = date
                metadata.year = date.count >= 4 ? String(date.prefix(4)) : ""
                metadata.plot = description
                metadata.posterURLString = absolute(imageURL, base: base)
                metadata.actorNames = actors
                metadata.genre = genres.joined(separator: ", ")
                metadata.studio = "Vixen Media Group"
                if let duration = dict["duration"] as? String {
                    metadata.duration = parseISODuration(duration)
                }
                results.append(metadata)
            }
        }
    }

    private static func parseISODuration(_ raw: String) -> Double {
        let iso = raw.uppercased()
        let hours = Double(PeachText.firstMatch("([0-9]+(?:\\.[0-9]+)?)H", in: iso, group: 1, options: [.caseInsensitive])) ?? 0
        let minutes = Double(PeachText.firstMatch("([0-9]+(?:\\.[0-9]+)?)M", in: iso, group: 1, options: [.caseInsensitive])) ?? 0
        let seconds = Double(PeachText.firstMatch("([0-9]+(?:\\.[0-9]+)?)S", in: iso, group: 1, options: [.caseInsensitive])) ?? 0
        return hours * 3600 + minutes * 60 + seconds
    }

    // MARK: - HTTP / 文本 / 通用工具

    static func mapError(_ error: PeachError, source: PeachScraperSourceKind) -> PeachScrapeFailure {
        switch error {
        case .cancelled: return .cancelled
        case .network(let status, _):
            if status == 404 || status == 410 { return .miss("\(source.title) 没有这个番号（HTTP \(status)）") }
            if status == 403 || status == 401 { return .verification("\(source.title) 需要验证或登录（HTTP \(status)）") }
            if status == 451 { return .transient("\(source.title) 地域限制（HTTP 451）") }
            return .transient("\(source.title) 网络错误 HTTP \(status)")
        default: return .transient("\(source.title)：\(error.localizedDescription)")
        }
    }

    static func request(
        urlString: String,
        source: PeachScraperSourceKind,
        method: String = "GET",
        body: Data? = nil,
        headers: [String: String] = [:],
        timeout: TimeInterval = 20,
        allowBrowserFallback: Bool = true,
        seesaa: Bool = false
    ) async throws -> (text: String, data: Data, url: URL) {
        try Task.checkCancellation()
        let response: PeachHTTPResponse
        do {
            response = try await PeachHTTPClient.shared.fetch(
                urlString: urlString, method: method, headers: headers, body: body,
                timeout: timeout, allowBrowserFallback: allowBrowserFallback
            )
        } catch let error as PeachError {
            throw mapError(error, source: source)
        } catch {
            if Task.isCancelled { throw PeachScrapeFailure.cancelled }
            throw PeachScrapeFailure.transient("\(source.title) 网络失败：\(error.localizedDescription)")
        }
        let html = decodeHTML(response.data, seesaa: seesaa)
        if looksLikeChallenge(html) {
            throw PeachScrapeFailure.verification("\(source.title) 要求 Cloudflare / 浏览器验证")
        }
        let finalURL = response.finalURL ?? URL(string: urlString) ?? URL(string: "https://\(source.host)")!
        return (html, response.data, finalURL)
    }

    static func requestJSON(
        urlString: String,
        source: PeachScraperSourceKind,
        method: String = "GET",
        body: Data? = nil,
        headers: [String: String] = [:],
        timeout: TimeInterval = 20,
        allowBrowserFallback: Bool = true
    ) async throws -> Any {
        var merged = headers
        if merged["Accept"] == nil { merged["Accept"] = "application/json" }
        let result = try await request(urlString: urlString, source: source, method: method, body: body, headers: merged, timeout: timeout, allowBrowserFallback: allowBrowserFallback)
        guard let object = try? JSONSerialization.jsonObject(with: result.data) else {
            throw PeachScrapeFailure.transient("\(source.title) 响应不是有效 JSON")
        }
        return object
    }

    static func decodeHTML(_ data: Data, seesaa: Bool) -> String {
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        if seesaa, let euc = String(data: data, encoding: .japaneseEUC) { return euc }
        if let latin = String(data: data, encoding: .shiftJIS) { return latin }
        if let latin = String(data: data, encoding: .isoLatin1) { return latin }
        return ""
    }

    static func looksLikeChallenge(_ html: String) -> Bool {
        let lower = html.lowercased()
        return lower.contains("cf-chl") || lower.contains("just a moment") || lower.contains("attention required") ||
            (lower.contains("cloudflare") && lower.contains("verify")) || lower.contains("challenge-platform")
    }

    static func anchorBlocks(in html: String, maxCount: Int = 400) -> [(href: String, text: String, raw: String)] {
        let pattern = "<a\\b([^>]*)>([\\s\\S]*?)</a>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var result: [(String, String, String)] = []
        for match in matches.prefix(maxCount) {
            let attrs = ns.substring(with: match.range(at: 1))
            let body = ns.substring(with: match.range(at: 2))
            let href = attrValue("href", in: attrs)
            let text = PeachText.cleanHTMLText(body)
            result.append((href, text, ns.substring(with: match.range)))
        }
        return result
    }

    static func attrValue(_ name: String, in attrs: String) -> String {
        let pattern = "\\b\(name)\\s*=\\s*[\"']([^\"']*)[\"']"
        return PeachText.decodeHTMLEntities(PeachText.firstMatch(pattern, in: attrs))
    }

    static func anchorNames(in html: String) -> [String] {
        var names: [String] = []
        for anchor in anchorBlocks(in: html) {
            let name = anchor.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard name.count >= 1, name.count <= 80, name != "--", !name.contains("?"), !name.contains("？"), !name.contains("▲") else { continue }
            if !names.contains(name) { names.append(name) }
        }
        return names
    }

    static func names(from rows: Any?, keys: [String]) -> [String] {
        guard let array = rows as? [Any] else { return [] }
        var result: [String] = []
        for row in array {
            var name = ""
            if let text = row as? String { name = text.trimmingCharacters(in: .whitespacesAndNewlines) }
            else if let dict = row as? [String: Any] {
                for key in keys {
                    if let value = dict[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        name = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        break
                    }
                }
            }
            if !name.isEmpty, !name.contains("?"), !name.contains("？"), !result.contains(name) { result.append(name) }
        }
        return result
    }

    static func absolute(_ raw: String, base: URL?) -> String {
        PeachText.absoluteURLString(raw, base: base)
    }

    static func ogImage(in html: String, base: URL?) -> String {
        var value = PeachText.firstMatch("<meta[^>]*property=\"og:image\"[^>]*content=\"([^\"]+)\"", in: html)
        if value.isEmpty { value = PeachText.firstMatch("<meta[^>]*content=\"([^\"]+)\"[^>]*property=\"og:image\"", in: html) }
        return absolute(value, base: base)
    }

    static func stripPrefix(_ title: String, prefix: String) -> String {
        var text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !prefix.isEmpty, text.lowercased().hasPrefix(prefix.lowercased()) {
            text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    static func httpDateISO(_ value: Any?) -> String {
        let text: String
        if let string = value as? String { text = string }
        else if let number = value as? NSNumber { text = number.stringValue }
        else { return "" }
        if text.count >= 10, text.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}", options: .regularExpression) != nil {
            return String(text.prefix(10))
        }
        return text
    }

    static func finalize(_ input: PeachMediaMetadata, code: String, source: PeachScraperSourceKind) throws -> PeachMediaMetadata {
        var metadata = input
        if metadata.normalizedNumber.isEmpty { metadata.normalizedNumber = code }
        if metadata.normalizedTitle.isEmpty { metadata.normalizedTitle = metadata.title.isEmpty ? metadata.normalizedNumber : metadata.title }
        if metadata.year.isEmpty, metadata.releaseDate.count >= 4 { metadata.year = String(metadata.releaseDate.prefix(4)) }
        if metadata.country.isEmpty { metadata.country = "日本" }
        if metadata.contentRating.isEmpty { metadata.contentRating = "18+" }
        if metadata.sourceName.isEmpty { metadata.sourceName = source.rawValue }
        if metadata.title.isEmpty && metadata.actorNames.isEmpty && metadata.posterURLString.isEmpty && metadata.releaseDate.isEmpty && metadata.plot.isEmpty && metadata.genre.isEmpty {
            throw PeachScrapeFailure.transient("\(source.title) 没有返回可用元数据")
        }
        return metadata
    }

    static func newMetadata(source: PeachScraperSourceKind, code: String) -> PeachMediaMetadata {
        PeachMediaMetadata(normalizedTitle: code, normalizedNumber: code, sourceName: source.rawValue, adultVerified: true, ageKnown: true, minimumPerformerAge: 18, confidence: 0.90)
    }

    static func sameCode(_ left: String, _ right: String) -> Bool {
        PeachCodeMatcher.same(left, right)
    }

    static func seriesPrefix(_ code: String) -> String {
        var cleaned = code.uppercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "")
        while let first = cleaned.first, first.isNumber { cleaned.removeFirst() }
        let letters = cleaned.prefix(while: { $0.isLetter })
        return String(letters).uppercased()
    }

    static func codeFromDMMCID(_ value: String) -> String {
        let cid = value.lowercased()
        let labelMarked = cid.hasPrefix("h_")
        let prefix = PeachText.firstMatch("^(?:h_)?([0-9]{1,4})?[a-z]+[0-9]", in: cid, group: 1, options: [.caseInsensitive])
        let letters = PeachText.firstMatch("^(?:h_)?(?:[0-9]{1,4})?([a-z]+)[0-9]+[a-z]*$", in: cid, group: 1, options: [.caseInsensitive])
        let digits = PeachText.firstMatch("^(?:h_)?(?:[0-9]{1,4})?[a-z]+([0-9]+)[a-z]*$", in: cid, group: 1, options: [.caseInsensitive])
        let suffix = PeachText.firstMatch("^(?:h_)?(?:[0-9]{1,4})?[a-z]+[0-9]+([a-z]*)$", in: cid, group: 1, options: [.caseInsensitive])
        guard !letters.isEmpty, !digits.isEmpty else { return "" }
        return "\(labelMarked ? "" : prefix)\(letters.uppercased())-\(digits)\(suffix.uppercased())"
    }

    static func fc2Identifier(_ code: String) -> String {
        PeachText.firstMatch("^FC2(?:[-_. ]?PPV)?[-_. ]?([0-9]{5,})$", in: code.uppercased(), group: 1, options: [.caseInsensitive])
    }

    static func queryVariants(_ code: String) -> [String] {
        PeachCodeRules.codeQueryVariants(code)
    }

    // MARK: - JavRanking

    static func javRanking(code: String) async throws -> PeachMediaMetadata {
        let index = try await PeachJavRankingIndexStore.shared.index()
        let match = try PeachJavRankingIndexStore.shared.match(code: code, index: index)
        let video = match.video
        guard let videoID = (video["videoId"] as? NSNumber)?.int64Value ?? Int64(video["videoId"] as? String ?? ""), videoID > 0 else {
            throw PeachScrapeFailure.transient("JavRanking 索引缺少有效作品 ID")
        }
        let detailURL = "https://javranking.cc/zh-hans/videos/\(videoID)/"
        let result = try await request(urlString: detailURL, source: .javranking, headers: ["Referer": "https://javranking.cc/zh-hans/"])
        var movie: [String: Any]?
        for script in PeachText.allMatches("<script[^>]*type=\"application/ld\\+json\"[^>]*>([\\s\\S]*?)</script>", in: result.text) {
            guard let data = script.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) else { continue }
            let candidates: [Any] = (json as? [Any]) ?? [json]
            for value in candidates {
                guard let dict = value as? [String: Any], (dict["@type"] as? String) == "Movie" else { continue }
                let alternate = dict["alternateName"] as? String ?? ""
                if sameCode(code, alternate) { movie = dict; break }
            }
            if movie != nil { break }
        }
        guard let movie else { throw PeachScrapeFailure.transient("JavRanking 详情页没有匹配的 Movie 结构化数据") }
        let shown = (movie["alternateName"] as? String ?? code)
        var metadata = newMetadata(source: .javranking, code: shown)
        metadata.title = ((movie["name"] as? String)?.isEmpty == false ? movie["name"] as? String : video["title"] as? String) ?? ""
        metadata.releaseDate = ((movie["datePublished"] as? String)?.isEmpty == false ? movie["datePublished"] as? String : video["releaseDate"] as? String) ?? ""
        metadata.posterURLString = absolute(movie["image"] as? String ?? "", base: result.url)
        if metadata.posterURLString.isEmpty { metadata.posterURLString = absolute(video["coverUrl"] as? String ?? "", base: result.url) }
        if metadata.posterURLString.isEmpty { metadata.posterURLString = "https://static.javranking.cc/video/cover/\(videoID).webp" }
        let iso = (movie["duration"] as? String ?? "").uppercased()
        let hours = Double(PeachText.firstMatch("([0-9]+(?:\\.[0-9]+)?)H", in: iso, group: 1, options: [.caseInsensitive])) ?? 0
        let minutes = Double(PeachText.firstMatch("([0-9]+(?:\\.[0-9]+)?)M", in: iso, group: 1, options: [.caseInsensitive])) ?? 0
        let seconds = Double(PeachText.firstMatch("([0-9]+(?:\\.[0-9]+)?)S", in: iso, group: 1, options: [.caseInsensitive])) ?? 0
        metadata.duration = max(0, hours * 3600 + minutes * 60 + seconds)
        if let rating = movie["aggregateRating"] as? [String: Any] {
            if let value = rating["ratingValue"] { metadata.rating = "\(value)" }
        }
        metadata.country = "日本"
        var actors: [String] = []
        var avatars: [String: String] = [:]
        var entitiesBySlug: [String: [String: Any]] = [:]
        for entity in match.entities where (entity["kind"] as? String) == "actor" {
            if let slug = entity["slug"] as? String, !slug.isEmpty { entitiesBySlug[slug] = entity }
        }
        for link in (video["actorLinks"] as? [[String: Any]]) ?? [] {
            let gender = (link["gender"] as? String ?? "").lowercased()
            if !gender.isEmpty && gender != "female" { continue }
            guard let name = link["name"] as? String, !name.isEmpty, !actors.contains(name) else { continue }
            actors.append(name)
            if let slug = link["slug"] as? String, let rawAvatar = entitiesBySlug[slug]?["imageUrl"] as? String {
                let avatar = absolute(rawAvatar, base: result.url)
                if !avatar.isEmpty { avatars[name] = avatar }
            }
        }
        if actors.isEmpty {
            let rawActors: [Any]
            if let list = movie["actor"] as? [Any] { rawActors = list }
            else if let one = movie["actor"] { rawActors = [one] }
            else { rawActors = [] }
            for raw in rawActors {
                let name: String
                if let dict = raw as? [String: Any] { name = dict["name"] as? String ?? "" }
                else if let text = raw as? String { name = text }
                else { continue }
                guard !name.isEmpty, !actors.contains(name) else { continue }
                actors.append(name)
            }
        }
        metadata.actorNames = actors
        metadata.actorAvatarURLStrings = avatars
        var genres: [String] = []
        for anchor in anchorBlocks(in: result.text) where anchor.href.contains("/explore/?cat=") {
            let name = anchor.text
            if !name.isEmpty && !genres.contains(name) { genres.append(name) }
        }
        metadata.genre = genres.joined(separator: ", ")
        var samples: [String] = []
        for href in PeachText.allMatches("(?:href|src|data-src)=\"([^\"]+/samples/[^\"]+)\"", in: result.text) {
            let url = absolute(href, base: result.url)
            if !url.isEmpty && !samples.contains(url) { samples.append(url) }
        }
        metadata.artworkURLStrings = samples
        return metadata
    }

    // MARK: - Whos

    static func whos(code: String) async throws -> PeachMediaMetadata {
        let searchURL = "https://whos.tv/result?search=\(encodeQuery(code))"
        let search = try await request(urlString: searchURL, source: .whos)
        var matches: [String: (path: String, raw: String)] = [:]
        for anchor in anchorBlocks(in: search.text) {
            guard let url = URL(string: anchor.href, relativeTo: search.url)?.absoluteURL else { continue }
            let slug = url.lastPathComponent.lowercased()
            guard !slug.isEmpty, sameCode(code, slug), url.path.hasPrefix("/videos/") else { continue }
            if matches[slug] == nil { matches[slug] = (url.path, anchor.raw) }
        }
        if matches.count != 1 {
            if matches.count > 1 { throw PeachScrapeFailure.transient("whos.tv 同番号对应多个作品，已拒绝猜测") }
            throw PeachScrapeFailure.miss("whos.tv 搜索完成，没有这个番号")
        }
        let match = matches.values.first!
        let detail = try await request(urlString: "https://whos.tv\(match.path)", source: .whos)
        let html = detail.text
        let title = PeachText.cleanHTMLText(PeachText.firstMatch("<h1\\b[^>]*>([\\s\\S]*?)</h1>", in: html))
        let shown = title.components(separatedBy: " ").first ?? ""
        guard sameCode(code, shown) else { throw PeachScrapeFailure.transient("whos.tv 详情页番号与搜索不一致") }
        var metadata = newMetadata(source: .whos, code: shown.uppercased())
        metadata.title = stripPrefix(title, prefix: shown)
        let actorBlock = PeachText.firstMatch("<span[^>]*>演员</span>([\\s\\S]*?)</div>", in: html)
        metadata.actorNames = anchorNames(in: actorBlock)
        metadata.releaseDate = PeachText.firstMatch("<span[^>]*>发行日期</span>\\s*<span[^>]*>([0-9]{4}-[0-9]{2}-[0-9]{2})</span>", in: html)
        let runtime = Double(PeachText.firstMatch("<span[^>]*>时长：?</span>\\s*<span[^>]*>([0-9]+)\\s*分钟</span>", in: html))
        metadata.duration = max(0, (runtime ?? 0) * 60)
        let encoded = PeachText.firstMatch("\\bdata-cover-src=\"([0-9A-Fa-f]+)\"", in: match.raw)
        metadata.posterURLString = decodeWhosCover(encoded, base: search.url)
        var frames: [String] = []
        for raw in PeachText.allMatches("<img\\b[^>]*src=\"([^\"]+/video_frames/[^\"]+)\"", in: html) {
            let url = absolute(raw, base: detail.url)
            if !url.isEmpty && !frames.contains(url) { frames.append(url) }
        }
        metadata.artworkURLStrings = frames
        metadata.country = "日本"
        return metadata
    }

    static func decodeWhosCover(_ hex: String, base: URL?) -> String {
        guard !hex.isEmpty, hex.count % 2 == 0 else { return "" }
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let value = UInt8(hex[index..<next], radix: 16) else { return "" }
            bytes.append(value)
            index = next
        }
        guard let first = bytes.first else { return "" }
        let key = first ^ UInt8(ascii: "h")
        for i in bytes.indices { bytes[i] ^= key }
        var text = String(bytes: bytes, encoding: .utf8) ?? ""
        if let zero = text.firstIndex(of: "\0") { text = String(text[..<zero]) }
        return absolute(text, base: base)
    }

    // MARK: - Jable

    static func jable(code: String) async throws -> PeachMediaMetadata {
        let search = try await request(urlString: "https://jable.tv/search/\(encodeQuery(code.lowercased()))/", source: .jable)
        if looksLikeChallenge(search.text) { throw PeachScrapeFailure.verification("jable.tv 要求验证") }
        var matches: [String: URL] = [:]
        for anchor in anchorBlocks(in: search.text) {
            guard let url = URL(string: anchor.href, relativeTo: search.url)?.absoluteURL else { continue }
            let slug = url.lastPathComponent.lowercased()
            guard !slug.isEmpty, sameCode(code, slug), url.path.hasPrefix("/videos/") else { continue }
            if matches[slug] == nil { matches[slug] = url }
        }
        if matches.count != 1 {
            if matches.count > 1 { throw PeachScrapeFailure.transient("Jable 同番号对应多个作品路径，已拒绝猜测") }
            throw PeachScrapeFailure.miss("Jable 搜索完成，没有这个番号")
        }
        let detail = try await request(urlString: matches.values.first!.absoluteString, source: .jable)
        let html = detail.text
        if looksLikeChallenge(html) { throw PeachScrapeFailure.verification("jable.tv 要求验证") }
        let heading = PeachText.cleanHTMLText(PeachText.firstMatch("<h[12]\\b[^>]*>([\\s\\S]*?)</h[12]>", in: html))
        var shown = PeachText.cleanHTMLText(PeachText.firstMatch("(?:品番|番號|番号|識別碼|识别码)[^<]*</span>\\s*<span[^>]*>([^<]+)</span>", in: html))
        if shown.isEmpty { shown = heading.components(separatedBy: " ").first ?? "" }
        guard sameCode(code, shown) else { throw PeachScrapeFailure.transient("Jable 详情页番号与搜索不一致") }
        var metadata = newMetadata(source: .jable, code: shown.uppercased())
        metadata.title = stripPrefix(heading, prefix: shown)
        metadata.posterURLString = ogImage(in: html, base: detail.url)
        var stills: [String] = []
        for raw in PeachText.allMatches("<img\\b[^>]*(?:data-src|src)=\"([^\"]+)\"", in: html) {
            let url = absolute(raw, base: detail.url)
            if !url.isEmpty && !stills.contains(url) && stills.count < 24 { stills.append(url) }
        }
        metadata.artworkURLStrings = stills
        metadata.actorNames = anchorNames(in: PeachText.firstMatch("(?:演員|演员|女優|女优)[^<]*</span>([\\s\\S]*?)</div>", in: html))
        metadata.genre = anchorNames(in: PeachText.firstMatch("(?:類別|类别|標籤|标签|ジャンル)[^<]*</span>([\\s\\S]*?)</div>", in: html)).joined(separator: ", ")
        metadata.releaseDate = PeachText.firstMatch("(?:發行日期|发行日期|日期)[^<]*</span>\\s*<span[^>]*>([0-9]{4}-[0-9]{2}-[0-9]{2})</span>", in: html)
        let minutes = Double(PeachText.firstMatch("(?:時長|时长|片長|片长)[^<]*</span>\\s*<span[^>]*>([0-9]+)\\s*分鐘?</span>", in: html))
        metadata.duration = max(0, (minutes ?? 0) * 60)
        metadata.country = "日本"
        return metadata
    }

    // MARK: - JavBus / JavDB / JavLibrary

    static func javbus(code: String) async throws -> PeachMediaMetadata {
        PeachHTTPClient.shared.setCookie(host: "www.javbus.com", name: "age", value: "verified")
        PeachHTTPClient.shared.setCookie(host: "www.javbus.com", name: "existmag", value: "all")
        PeachHTTPClient.shared.setCookie(host: "www.javbus.com", name: "dv", value: "1")
        let detail = try await request(urlString: "https://www.javbus.com/\(encodeQuery(code))", source: .javbus)
        let html = detail.text
        let shown = PeachText.cleanHTMLText(PeachText.firstMatch("<span class=\"header\">識別碼[:：]</span>([\\s\\S]*?)</p>", in: html))
        guard sameCode(code, shown) else { throw PeachScrapeFailure.transient("JavBus 未返回匹配作品页，可能需要年龄确认 Cookie") }
        var metadata = newMetadata(source: .javbus, code: shown)
        metadata.title = stripPrefix(PeachText.cleanHTMLText(PeachText.firstMatch("<h3>([\\s\\S]*?)</h3>", in: html)), prefix: shown)
        var actors: [String] = []
        for block in PeachText.allMatches("<div class=\"star-name\">([\\s\\S]*?)</div>", in: html) {
            let name = PeachText.cleanHTMLText(block)
            if !name.isEmpty && !actors.contains(name) { actors.append(name) }
        }
        metadata.actorNames = actors
        var avatars: [String: String] = [:]
        for block in PeachText.allMatches("<a\\b[^>]*class=\"[^\"]*avatar-box[^\"]*\"[^>]*>[\\s\\S]*?</a>", in: html) {
            let name = PeachText.cleanHTMLText(PeachText.firstMatch("<div class=\"star-name\">([\\s\\S]*?)</div>", in: block))
            let url = absolute(PeachText.firstMatch("<img\\b[^>]*src=\"([^\"]+)\"", in: block), base: detail.url)
            if !name.isEmpty && !url.isEmpty { avatars[name] = url }
        }
        metadata.actorAvatarURLStrings = avatars
        metadata.releaseDate = PeachText.cleanHTMLText(PeachText.firstMatch("<span class=\"header\">發行日期[:：]</span>([\\s\\S]*?)</p>", in: html))
        let runtime = PeachText.cleanHTMLText(PeachText.firstMatch("<span class=\"header\">長度[:：]</span>([\\s\\S]*?)</p>", in: html))
        metadata.duration = max(0, (Double(PeachText.firstMatch("([0-9]+)", in: runtime)) ?? 0) * 60)
        metadata.country = "日本"
        var poster = ""
        for tag in PeachText.allMatches("(<a\\b[^>]*>)", in: html) {
            if tag.contains("bigImage") {
                poster = absolute(attrValue("href", in: tag), base: detail.url)
                if !poster.isEmpty { break }
            }
        }
        if poster.isEmpty { poster = ogImage(in: html, base: detail.url) }
        metadata.posterURLString = poster
        var samples: [String] = []
        for block in PeachText.allMatches("(<a\\b[^>]*class=\"[^\"]*sample-box[^\"]*\"[^>]*>[\\s\\S]*?</a>)", in: html) {
            let href = absolute(PeachText.firstMatch("href=\"([^\"]+)\"", in: block), base: detail.url)
            let image = absolute(PeachText.firstMatch("<img\\b[^>]*(?:data-src|src)=\"([^\"]+)\"", in: block), base: detail.url)
            for url in [href, image] where !url.isEmpty && !samples.contains(url) { samples.append(url) }
        }
        metadata.artworkURLStrings = samples
        return metadata
    }

    static func javdb(code: String) async throws -> PeachMediaMetadata {
        let search = try await request(urlString: "https://javdb.com/search?q=\(encodeQuery(code))&f=all", source: .javdb)
        let searchHTML = search.text
        if looksLikeChallenge(searchHTML) || searchHTML.contains("登入") || (searchHTML.contains("登录") && searchHTML.contains("password")) {
            throw PeachScrapeFailure.verification("JavDB 要求登录或通过 Cloudflare 验证")
        }
        var candidates: [String: String] = [:]
        for anchor in anchorBlocks(in: searchHTML) {
            guard anchor.href.contains("/v/") else { continue }
            let id = PeachText.firstMatch("/v/([A-Za-z0-9]+)", in: anchor.href)
            guard !id.isEmpty else { continue }
            let combined = anchor.text + " " + anchor.raw
            let matched = sameCode(code, combined) || combined.uppercased().contains(code.uppercased()) || PeachText.allMatches(codePattern, in: combined, group: 0).contains(where: { sameCode(code, $0) })
            if matched && candidates[id] == nil { candidates[id] = "/v/\(id)" }
        }
        var detailHTML = ""
        var detailURL = URL(string: "https://javdb.com/")!
        if candidates.count == 1 {
            let path = candidates.values.first!
            let detail = try await request(urlString: "https://javdb.com\(path)?locale=zh", source: .javdb)
            detailHTML = detail.text; detailURL = detail.url
        } else if candidates.count > 1 {
            var verified: [(String, String, URL)] = []
            for path in candidates.values {
                guard let detail = try? await request(urlString: "https://javdb.com\(path)?locale=zh", source: .javdb) else { continue }
                let number = PeachText.cleanHTMLText(PeachText.firstMatch("<strong>番號[:：]</strong>\\s*(?:&nbsp;)?\\s*<span class=\"value\">([\\s\\S]*?)</span>", in: detail.text))
                guard sameCode(code, number) else { continue }
                let title = PeachText.cleanHTMLText(PeachText.firstMatch("<[^>]*class=\"[^\"]*origin-title[^\"]*\"[^>]*>([\\s\\S]*?)</[^>]+>", in: detail.text))
                let isRegular = !title.contains("特典") && !title.contains("生写真") && !title.contains("限定") && !title.contains("セット")
                if isRegular { verified.append((path, detail.text, detail.url)) }
            }
            if verified.count == 1 {
                detailHTML = verified[0].1; detailURL = verified[0].2
            } else {
                throw PeachScrapeFailure.transient("JavDB 同番号对应多个作品，已拒绝猜测")
            }
        } else {
            throw PeachScrapeFailure.miss("JavDB 搜索完成，没有这个番号")
        }
        let html = detailHTML
        func panel(_ labels: [String]) -> String {
            for label in labels {
                let value = PeachText.firstMatch("<strong>\(label)[:：]</strong>\\s*(?:&nbsp;)?\\s*<span class=\"value\">([\\s\\S]*?)</span>", in: html)
                if !value.isEmpty { return value }
            }
            return ""
        }
        let shown = PeachText.cleanHTMLText(panel(["番號", "番号"]))
        guard sameCode(code, shown) else { throw PeachScrapeFailure.transient("JavDB 详情页番号与搜索不一致") }
        var metadata = newMetadata(source: .javdb, code: shown)
        var titleHTML = PeachText.firstMatch("<[^>]*class=\"[^\"]*origin-title[^\"]*\"[^>]*>([\\s\\S]*?)</[^>]+>", in: html)
        if titleHTML.isEmpty { titleHTML = PeachText.firstMatch("<strong class=\"current-title\">([\\s\\S]*?)</strong>", in: html) }
        metadata.title = PeachText.cleanHTMLText(titleHTML)
        let actorsPanel = panel(["演員", "演员"])
        var actors: [String] = []
        var avatars: [String: String] = [:]
        for anchor in PeachText.allMatches("(<a\\b[^>]*actor-female[^>]*>[\\s\\S]*?</a>)", in: actorsPanel) {
            let name = PeachText.cleanHTMLText(anchor)
            if !name.isEmpty && !actors.contains(name) { actors.append(name) }
            let url = absolute(PeachText.firstMatch("<img\\b[^>]*src=\"([^\"]+)\"", in: anchor), base: detailURL)
            if !name.isEmpty && !url.isEmpty { avatars[name] = url }
        }
        metadata.actorNames = actors
        metadata.actorAvatarURLStrings = avatars
        metadata.releaseDate = PeachText.cleanHTMLText(panel(["日期"]))
        let durationText = PeachText.cleanHTMLText(panel(["時長", "时长"]))
        metadata.duration = max(0, (Double(PeachText.firstMatch("([0-9]+)", in: durationText)) ?? 0) * 60)
        metadata.country = "日本"
        metadata.genre = anchorNames(in: panel(["類別", "类别"])).joined(separator: ", ")
        let imageTag = PeachText.firstMatch("(<img\\b[^>]*class=\"video-cover\"[^>]*>)", in: html)
        metadata.posterURLString = absolute(PeachText.firstMatch("\\bsrc=\"([^\"]+)\"", in: imageTag), base: detailURL)
        var samples: [String] = []
        for tag in PeachText.allMatches("(<a\\b[^>]*class=\"[^\"]*(?:tile-item|preview-image)[^\"]*\"[^>]*>)", in: html) {
            let url = absolute(PeachText.firstMatch("href=\"([^\"]+)\"", in: tag), base: detailURL)
            if !url.isEmpty && !samples.contains(url) { samples.append(url) }
        }
        metadata.artworkURLStrings = samples
        return metadata
    }

    static func javlibrary(code: String) async throws -> PeachMediaMetadata {
        let base = "https://www.javlibrary.com/cn/"
        let search = try await request(urlString: "\(base)vl_searchbyid.php?keyword=\(encodeQuery(code.uppercased()))", source: .javlibrary)
        if looksLikeChallenge(search.text) { throw PeachScrapeFailure.verification("JAVLibrary 要求 Cloudflare 自动过门验证") }
        var html = search.text
        if !html.contains("id=\"video_id\"") {
            let candidates = PeachText.allMatches("<a\\b[^>]*href=\"([^\"]*(?:\\?v=javli|/cn/jav|\\./jav)[^\"]*)\"", in: html)
            if candidates.isEmpty { throw PeachScrapeFailure.miss("JAVLibrary 搜索完成，没有匹配作品") }
            var visited = Set<String>()
            var matched = false
            for candidate in candidates where visited.count < 4 {
                let url: String
                if candidate.hasPrefix("./") { url = base + String(candidate.dropFirst(2)) }
                else if candidate.hasPrefix("/") { url = "https://www.javlibrary.com" + candidate }
                else if !candidate.hasPrefix("http") { url = base + candidate }
                else { url = candidate }
                if !visited.insert(url).inserted { continue }
                guard let detail = try? await request(urlString: url, source: .javlibrary) else { continue }
                let detailHTML = detail.text
                var candidateCode = PeachText.cleanHTMLText(PeachText.firstMatch("id=\"video_id\"[\\s\\S]{0,800}?class=\"text\"[^>]*>([\\s\\S]*?)</td>", in: detailHTML))
                if candidateCode.isEmpty { candidateCode = PeachText.cleanHTMLText(PeachText.firstMatch("id=\"video_id\"[\\s\\S]{0,800}?<td[^>]*>([\\s\\S]*?)</td>", in: detailHTML)) }
                if candidateCode.isEmpty { throw PeachScrapeFailure.transient("JAVLibrary 详情页缺少可核验番号") }
                if sameCode(code, candidateCode) { html = detailHTML; matched = true; break }
            }
            if !matched { throw PeachScrapeFailure.transient("JAVLibrary 搜索候选均与原始番号不一致") }
        }
        var shown = PeachText.cleanHTMLText(PeachText.firstMatch("id=\"video_id\"[\\s\\S]{0,800}?class=\"text\"[^>]*>([\\s\\S]*?)</td>", in: html))
        if shown.isEmpty { shown = PeachText.cleanHTMLText(PeachText.firstMatch("id=\"video_id\"[\\s\\S]{0,800}?<td[^>]*>([\\s\\S]*?)</td>", in: html)) }
        guard sameCode(code, shown) else { throw PeachScrapeFailure.transient("JAVLibrary 详情页番号与搜索不一致") }
        var metadata = newMetadata(source: .javlibrary, code: shown)
        var title = PeachText.cleanHTMLText(PeachText.firstMatch("<h3[^>]*class=\"[^\"]*post-title[^\"]*\"[^>]*>([\\s\\S]*?)</h3>", in: html))
        if title.isEmpty { title = PeachText.cleanHTMLText(PeachText.firstMatch("id=\"video_title\"[\\s\\S]{0,500}?<a[^>]*>([\\s\\S]*?)</a>", in: html)) }
        metadata.title = stripPrefix(title, prefix: shown)
        metadata.normalizedNumber = shown
        var poster = PeachText.firstMatch("<img\\b[^>]*id=\"video_jacket_img\"[^>]*src=\"([^\"]+)\"", in: html)
        if poster.isEmpty { poster = PeachText.firstMatch("<img\\b[^>]*src=\"([^\"]+)\"[^>]*id=\"video_jacket_img\"", in: html) }
        poster = PeachText.decodeHTMLEntities(poster)
        if poster.hasPrefix("//") { poster = "https:" + poster }
        metadata.posterURLString = absolute(poster, base: URL(string: base))
        metadata.releaseDate = PeachText.cleanHTMLText(PeachText.firstMatch("id=\"video_date\"[\\s\\S]{0,800}?class=\"text\"[^>]*>([\\s\\S]*?)</td>", in: html))
        let lengthText = PeachText.cleanHTMLText(PeachText.firstMatch("id=\"video_length\"[\\s\\S]{0,500}?<span[^>]*>([\\s\\S]*?)</span>", in: html))
        if let minutes = Double(PeachText.firstMatch("(\\d+)", in: lengthText)), minutes > 0 { metadata.duration = minutes * 60 }
        let genresBlock = PeachText.firstMatch("id=\"video_genres\"([\\s\\S]{0,1200}?)</td>", in: html)
        metadata.genre = anchorNames(in: genresBlock).joined(separator: ", ")
        let castBlock = PeachText.firstMatch("id=\"video_cast\"([\\s\\S]{0,2000}?)</td>", in: html)
        let actors = anchorNames(in: castBlock)
        if !actors.isEmpty { metadata.actorNames = actors }
        let maker = PeachText.cleanHTMLText(PeachText.firstMatch("<span[^>]*class=\"maker\"[^>]*>[\\s\\S]{0,300}?<a[^>]*>([\\s\\S]*?)</a>", in: html))
        let label = PeachText.cleanHTMLText(PeachText.firstMatch("<span[^>]*class=\"label\"[^>]*>[\\s\\S]{0,300}?<a[^>]*>([\\s\\S]*?)</a>", in: html))
        let director = PeachText.cleanHTMLText(PeachText.firstMatch("<span[^>]*class=\"director\"[^>]*>[\\s\\S]{0,300}?<a[^>]*>([\\s\\S]*?)</a>", in: html))
        var notes: [String] = []
        if !maker.isEmpty { notes.append("片商：\(maker)"); metadata.studio = maker }
        if !label.isEmpty { notes.append("厂牌：\(label)") }
        if !director.isEmpty { notes.append("导演：\(director)"); metadata.director = director }
        metadata.plot = notes.joined(separator: " · ")
        let previewBlock = PeachText.firstMatch("class=\"previewthumbs\"([\\s\\S]{0,6000}?)</div>", in: html)
        var samples: [String] = []
        for href in PeachText.allMatches("<a\\b[^>]*href=\"([^\"]+)\"", in: previewBlock) {
            let url = absolute(PeachText.decodeHTMLEntities(href), base: URL(string: base))
            if !url.isEmpty && !samples.contains(url) && samples.count < 12 { samples.append(url) }
        }
        metadata.artworkURLStrings = samples
        metadata.country = "日本"
        return metadata
    }

    // MARK: - Seesaa 系（sougouwiki / av_neme / av_name）

    static func seesaa(code: String, source: PeachScraperSourceKind) async throws -> PeachMediaMetadata {
        let baseString: String
        switch source {
        case .sougouwiki: baseString = "https://seesaawiki.jp/w/sougouwiki/"
        case .av_neme: baseString = "https://seesaawiki.jp/av_neme/"
        case .av_name: baseString = "https://seesaawiki.jp/av_name/"
        default: baseString = "https://seesaawiki.jp/"
        }
        let search = try await request(urlString: "\(baseString)search?keywords=\(encodeQuery(code))", source: source, seesaa: true)
        let linkConfiguration = PeachLinkExtractorConfiguration(
            allowPatterns: ["/d/|%2[fF]"],
            allowDomains: ["seesaawiki.jp"],
            maxLinks: 3
        )
        let links = PeachLinkExtractor.extract(from: search.text, baseURL: search.url, configuration: linkConfiguration)
        for urlString in links {
            try Task.checkCancellation()
            guard let detail = try? await request(urlString: urlString, source: source, seesaa: true) else { continue }
            let page = detail.text
            var exact = page.uppercased().contains(code.uppercased())
            if !exact {
                exact = PeachText.allMatches(codePattern, in: page, group: 0).contains(where: { sameCode(code, $0) })
            }
            guard exact else { continue }
            var metadata = newMetadata(source: source, code: code)
            let rows = PeachText.allMatches("<tr[^>]*>([\\s\\S]{0,8192}?)</tr>", in: page)
            for row in rows.prefix(1200) {
                let rowText = PeachText.cleanHTMLText(row)
                let shownCode = PeachText.firstMatch(codePattern, in: rowText, group: 0)
                guard sameCode(code, shownCode) else { continue }
                let cell = PeachText.firstMatch("(?:出演女優|ACTRESS|名前\\(女優名\\))</t[hd]>([\\s\\S]*?)</tr>", in: row)
                if !cell.isEmpty { metadata.actorNames = anchorNames(in: cell) }
                if source == .sougouwiki {
                    let cells = PeachText.allMatches("<t[dh][^>]*>([\\s\\S]{0,4096}?)</t[dh]>", in: row)
                    if cells.count >= 5 {
                        metadata.title = PeachText.cleanHTMLText(cells[2])
                        metadata.releaseDate = PeachText.cleanHTMLText(cells[4]).replacingOccurrences(of: "/", with: "-")
                    }
                }
            }
            if metadata.actorNames.isEmpty {
                let near = PeachText.firstMatch("(?:出演女優|名前\\(女優名\\))\\s*[:：]?([\\s\\S]{0,2000}?)(?:<br|</li|</tr)", in: page)
                metadata.actorNames = anchorNames(in: near)
            }
            let usable = try finalize(metadata, code: code, source: source)
            if !usable.title.isEmpty || !usable.actorNames.isEmpty || !usable.posterURLString.isEmpty { return usable }
        }
        throw PeachScrapeFailure.miss("\(source.title) 搜索范围内未取得精确番号与出演记录")
    }

    // MARK: - AVBase / 1pondo / FC2 系 / JavTen

    static func avbase(code: String) async throws -> PeachMediaMetadata {
        let response = try await request(urlString: "https://www.avbase.net/works?q=\(encodeQuery(code))", source: .avbase)
        if looksLikeChallenge(response.text) { throw PeachScrapeFailure.verification("AVBase 要求 Cloudflare 验证") }
        let jsonText = PeachText.decodeHTMLEntities(PeachText.firstMatch("<script id=\"__NEXT_DATA__\" type=\"application/json\">([\\s\\S]*?)</script>", in: response.text))
        guard let data = jsonText.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PeachScrapeFailure.transient("AVBase __NEXT_DATA__ 结构无效")
        }
        let props = json["props"] as? [String: Any] ?? [:]
        let page = props["pageProps"] as? [String: Any] ?? [:]
        guard let works = page["works"] as? [[String: Any]] else { throw PeachScrapeFailure.transient("AVBase 搜索响应缺少有效作品数组") }
        guard let work = works.first(where: { sameCode(code, ($0["work_id"] as? String) ?? "") }) else {
            throw PeachScrapeFailure.miss("AVBase 搜索完成，没有这个番号")
        }
        let products = work["products"] as? [[String: Any]] ?? []
        var own = products.filter { sameCode(code, ($0["product_id"] as? String) ?? "") }
        if own.isEmpty { own = products.filter { (($0["title"] as? String) ?? "") == ((work["title"] as? String) ?? "") } }
        let order = ["fanza": 0, "mgstage": 1, "duga": 2]
        own.sort { (order[($0["source"] as? String) ?? ""] ?? 9) < (order[($1["source"] as? String) ?? ""] ?? 9) }
        var metadata = newMetadata(source: .avbase, code: (work["work_id"] as? String) ?? code)
        let ownTitle = (own.first?["title"] as? String) ?? ""
        metadata.title = ownTitle.isEmpty ? ((work["title"] as? String) ?? "") : ownTitle
        metadata.actorNames = names(from: work["actors"], keys: ["name"])
        for product in own {
            metadata.posterURLString = absolute((product["image_url"] as? String) ?? "", base: response.url)
            if !metadata.posterURLString.isEmpty { break }
        }
        let dateRaw = !(((own.first?["date"] as? String) ?? "").isEmpty) ? (own.first?["date"] as? String ?? "") : ((work["min_date"] as? String) ?? "")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE MMM dd yyyy"
        if let parsed = formatter.date(from: dateRaw) {
            formatter.dateFormat = "yyyy-MM-dd"
            metadata.releaseDate = formatter.string(from: parsed)
        } else if dateRaw.count >= 10 {
            metadata.releaseDate = String(dateRaw.prefix(10))
        }
        return metadata
    }

    static func onepondo(code: String) async throws -> PeachMediaMetadata {
        let movieRaw = PeachText.firstMatch("^([0-9]{6})[-_]([0-9]{2,4})$", in: code, group: 0)
        guard !movieRaw.isEmpty else { throw PeachScrapeFailure.miss("一本道番号格式无效") }
        let movie = movieRaw.replacingOccurrences(of: "-", with: "_")
        let json = try await requestJSON(urlString: "https://www.1pondo.tv/dyn/phpauto/movie_details/movie_id/\(movie).json", source: .onepondo)
        guard let raw = json as? [String: Any], (raw["MovieID"] as? String) == movie else {
            throw PeachScrapeFailure.miss("一本道作品号不匹配")
        }
        var metadata = newMetadata(source: .onepondo, code: movie)
        metadata.title = (raw["Title"] as? String) ?? ""
        metadata.plot = (raw["Desc"] as? String) ?? ""
        metadata.releaseDate = (raw["Release"] as? String) ?? ""
        metadata.actorNames = names(from: raw["ActressesJa"], keys: [])
        if metadata.actorNames.isEmpty, let actor = raw["Actor"] as? String, !actor.isEmpty { metadata.actorNames = [actor] }
        metadata.genre = names(from: raw["UCNAME"], keys: []).joined(separator: ", ")
        for key in ["ThumbUltra", "ThumbHigh", "ThumbMed", "ThumbLow", "MovieThumb"] {
            if let value = raw[key] as? String, !value.isEmpty {
                metadata.posterURLString = value
                break
            }
        }
        return metadata
    }

    static func fc2(code: String) async throws -> PeachMediaMetadata {
        let identifier = fc2Identifier(code)
        guard !identifier.isEmpty else { throw PeachScrapeFailure.miss("无法识别 FC2 商品号") }
        let result = try await request(urlString: "https://adult.contents.fc2.com/article/\(identifier)/", source: .fc2)
        var product: [String: Any]?
        for script in PeachText.allMatches("<script[^>]*type=\"application/ld\\+json\"[^>]*>([\\s\\S]*?)</script>", in: result.text) {
            guard let data = script.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if (json["@type"] as? String) == "Product", (json["sku"] as? String) == identifier { product = json; break }
        }
        guard let product else { throw PeachScrapeFailure.miss("FC2 商品不存在、已下架或番号不匹配") }
        var metadata = newMetadata(source: .fc2, code: code)
        metadata.title = (product["name"] as? String) ?? ""
        metadata.plot = (product["description"] as? String) ?? ""
        if let image = product["image"] as? [String: Any] { metadata.posterURLString = absolute((image["url"] as? String) ?? "", base: result.url) }
        else if let image = product["image"] as? String { metadata.posterURLString = absolute(image, base: result.url) }
        let date = PeachText.firstMatch("販売日\\s*[:：]\\s*([0-9]{4}/[0-9]{2}/[0-9]{2})", in: result.text)
        metadata.releaseDate = date.replacingOccurrences(of: "/", with: "-")
        return metadata
    }

    static func fc2cmadb(code: String) async throws -> PeachMediaMetadata {
        let identifier = fc2Identifier(code)
        guard !identifier.isEmpty else { throw PeachScrapeFailure.miss("无法识别 FC2 商品号") }
        let urlString = "https://fc2cmadb.com/articles/\(identifier)"
        let result = try await request(urlString: urlString, source: .fc2cmadb)
        var page: [String: Any]?
        for script in PeachText.allMatches("<script[^>]*type=\"application/json\"[^>]*>([\\s\\S]*?)</script>", in: result.text) {
            guard let data = script.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], json["props"] is [String: Any] else { continue }
            page = json; break
        }
        let props = page?["props"] as? [String: Any] ?? [:]
        guard let article = props["article"] as? [String: Any], (article["video_id"] as? String) == identifier else {
            throw PeachScrapeFailure.miss("FC2CMADB 没有这个商品")
        }
        var metadata = newMetadata(source: .fc2cmadb, code: code)
        metadata.title = (article["title"] as? String) ?? ""
        metadata.releaseDate = httpDateISO(article["release_date"])
        metadata.posterURLString = absolute((article["image_url"] as? String) ?? "", base: result.url)
        metadata.actorNames = names(from: props["actresses"], keys: ["name"])
        metadata.genre = names(from: article["tags"], keys: ["name"]).joined(separator: ", ")
        if metadata.actorNames.isEmpty, let version = page?["version"] as? String, !version.isEmpty {
            let headers = [
                "X-Inertia": "true", "X-Inertia-Version": version,
                "X-Inertia-Partial-Component": "Articles/Show", "X-Inertia-Partial-Data": "actresses",
                "Accept": "text/html, application/xhtml+xml", "Referer": urlString,
            ]
            if let partial = try? await request(urlString: urlString, source: .fc2cmadb, headers: headers),
               let json = try? JSONSerialization.jsonObject(with: partial.data) as? [String: Any],
               let partialProps = json["props"] as? [String: Any] {
                metadata.actorNames = names(from: partialProps["actresses"], keys: ["name"])
            }
        }
        return metadata
    }

    static func fc2ppvdb(code: String) async throws -> PeachMediaMetadata {
        let identifier = fc2Identifier(code)
        guard !identifier.isEmpty else { throw PeachScrapeFailure.miss("无法识别 FC2 商品号") }
        let result = try await request(urlString: "https://fc2ppv-db.com/ja/videos/\(identifier)", source: .fc2ppvdb)
        if looksLikeChallenge(result.text) || result.url.path.contains("/age-verify") {
            throw PeachScrapeFailure.verification("FC2PPV-DB 要求年龄确认或 Cloudflare 验证")
        }
        let title = PeachText.cleanHTMLText(PeachText.firstMatch("<h1[^>]*>([\\s\\S]*?)</h1>", in: result.text))
        guard title.contains(identifier) else { throw PeachScrapeFailure.miss("FC2PPV-DB 没有这个商品") }
        var metadata = newMetadata(source: .fc2ppvdb, code: code)
        metadata.title = title.replacingOccurrences(of: "^\\s*FC2[-_. ]?(?:PPV)?[-_. ]?\(identifier)\\s*[-—:：]?", with: "", options: [.regularExpression, .caseInsensitive]).trimmingCharacters(in: .whitespacesAndNewlines)
        var description = PeachText.firstMatch("<meta[^>]*name=\"description\"[^>]*content=\"([^\"]*)\"", in: result.text)
        if description.isEmpty { description = PeachText.firstMatch("<meta[^>]*content=\"([^\"]*)\"[^>]*name=\"description\"", in: result.text) }
        metadata.plot = PeachText.decodeHTMLEntities(description)
        var date = PeachText.firstMatch("販売日</p>\\s*<p[^>]*>([0-9]{4}年[0-9]{1,2}月[0-9]{1,2}日)</p>", in: result.text)
        if date.isEmpty { date = PeachText.firstMatch("公開日:\\s*([0-9]{4}年[0-9]{1,2}月[0-9]{1,2}日)", in: description) }
        let year = PeachText.firstMatch("([0-9]{4})", in: date)
        let month = Int(PeachText.firstMatch("年([0-9]{1,2})月", in: date)) ?? 0
        let day = Int(PeachText.firstMatch("月([0-9]{1,2})日", in: date)) ?? 0
        if !year.isEmpty && month > 0 && day > 0 { metadata.releaseDate = String(format: "%@-%02d-%02d", year, month, day) }
        if let castRange = result.text.range(of: "出演女優") {
            let block = String(result.text[castRange.lowerBound...].prefix(8000))
            metadata.actorNames = anchorNames(in: PeachText.allMatches("<a[^>]*href=\"[^\"]*/actresses/[^\"]*\"[^>]*>([\\s\\S]*?)</a>", in: block).joined(separator: "\n"))
        }
        return metadata
    }

    static func javten(code: String) async throws -> PeachMediaMetadata {
        let identifier = fc2Identifier(code)
        guard !identifier.isEmpty else { throw PeachScrapeFailure.miss("无法识别 FC2 商品号") }
        var response = try await request(urlString: "https://javten.com/search?kw=\(identifier)", source: .javten)
        if looksLikeChallenge(response.text) { throw PeachScrapeFailure.verification("JAVten 要求 Cloudflare 验证") }
        var html = response.text
        var canonical = PeachText.firstMatch("<meta[^>]*property=\"og:url\"[^>]*content=\"([^\"]+)\"", in: html)
        if !canonical.contains("/id\(identifier)/") {
            for link in PeachText.allMatches("(?:href=\")?(https?://javten\\.com/(?:(?:tw|en|ko)/)?video/[0-9]+/id[0-9]+/[^\"'\\s#?]*)", in: html, group: 1) {
                let translated = PeachText.firstMatch("javten\\.com/(tw|en|ko)/", in: link) != ""
                if link.contains("/id\(identifier)/") && !translated { canonical = link; break }
            }
        }
        if !canonical.isEmpty {
            response = try await request(urlString: canonical, source: .javten)
            html = response.text
        }
        let shown = PeachText.cleanHTMLText(PeachText.firstMatch("<h1[^>]*class=\"fc2-id\"[^>]*>([\\s\\S]*?)</h1>", in: html))
        guard !fc2Identifier(shown).isEmpty, fc2Identifier(shown) == identifier else {
            throw PeachScrapeFailure.miss("JAVten 没有这个商品或只返回译文页")
        }
        var metadata = newMetadata(source: .javten, code: code)
        var title = PeachText.decodeHTMLEntities(PeachText.firstMatch("<meta[^>]*property=\"og:title\"[^>]*content=\"([^\"]*)\"", in: html))
        title = title.replacingOccurrences(of: "^\\[?FC2[-_. ]?PPV[-_. ]?\(identifier)\\]?\\s*", with: "", options: [.regularExpression, .caseInsensitive])
        metadata.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        metadata.posterURLString = ogImage(in: html, base: response.url)
        metadata.releaseDate = PeachText.firstMatch("<meta[^>]*property=\"videos:published_time\"[^>]*content=\"([0-9]{4}-[0-9]{2}-[0-9]{2})", in: html)
        return metadata
    }

    // MARK: - r18.dev / KMIB / DMM / FANZA

    static func r18dev(code: String) async throws -> PeachMediaMetadata {
        let upper = code.uppercased()
        let response = try await request(urlString: "https://r18.dev/videos/vod/movies/detail/-/dvd_id=\(encodeQuery(upper))/json", source: .r18dev, headers: ["Accept": "application/json"])
        guard let raw = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any] else {
            throw PeachScrapeFailure.transient("r18.dev 响应不是作品 JSON")
        }
        let contentID = (raw["content_id"] as? String) ?? ""
        guard sameCode(code, contentID) || sameCode(code, codeFromDMMCID(contentID)) else {
            throw PeachScrapeFailure.miss("r18.dev 返回作品与原始番号不一致")
        }
        var metadata = newMetadata(source: .r18dev, code: code)
        metadata.title = (raw["title"] as? String) ?? ""
        metadata.normalizedNumber = code
        metadata.genre = names(from: raw["categories"], keys: ["name"]).joined(separator: ", ")
        metadata.releaseDate = httpDateISO(raw["release_date"])
        if let minutes = raw["runtime_minutes"] as? NSNumber { metadata.duration = max(0, minutes.doubleValue * 60) }
        else if let minutes = raw["runtime_minutes"] as? String, let value = Double(minutes) { metadata.duration = max(0, value * 60) }
        var plotLine = ""
        if let maker = raw["maker"] as? [String: Any], let name = maker["name"] as? String, !name.isEmpty { plotLine = "片商：\(name)"; metadata.studio = name }
        if let label = raw["label"] as? [String: Any], let name = label["name"] as? String, !name.isEmpty {
            plotLine = plotLine.isEmpty ? "厂牌：\(name)" : "\(plotLine) · 厂牌：\(name)"
        }
        metadata.plot = plotLine
        var covers: [String] = []
        if let images = raw["images"] as? [String: Any], let jacket = images["jacket_image"] as? [String: Any] {
            for key in jacket.keys.sorted() {
                let value = ((jacket[key] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if value.hasPrefix("https"), !covers.contains(value) { covers.append(value) }
            }
        }
        if let first = covers.first {
            metadata.posterURLString = first
            metadata.artworkURLStrings = covers
        }
        if !contentID.isEmpty {
            if let combinedResponse = try? await request(urlString: "https://r18.dev/videos/vod/movies/detail/-/combined=\(encodeQuery(contentID))/json", source: .r18dev, headers: ["Accept": "application/json"]),
               let combined = try? JSONSerialization.jsonObject(with: combinedResponse.data) as? [String: Any],
               (combined["content_id"] as? String) == contentID {
                if let ja = combined["title_ja"] as? String, !ja.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { metadata.title = ja }
                metadata.genre = names(from: combined["categories"], keys: ["name_ja", "name_en"]).joined(separator: ", ")
                var actors: [String] = []
                var avatars: [String: String] = [:]
                for row in (combined["actresses"] as? [[String: Any]]) ?? [] {
                    guard let name = row["name_kanji"] as? String, !name.isEmpty else { continue }
                    actors.append(name)
                    if let imageFile = row["image_url"] as? String, !imageFile.isEmpty, !imageFile.contains("/"), !imageFile.contains("\\") {
                        let encoded = imageFile.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? imageFile
                        avatars[name] = "https://pics.dmm.co.jp/mono/actjpgs/\(encoded)"
                    }
                }
                if !actors.isEmpty {
                    metadata.actorNames = actors
                    metadata.actorAvatarURLStrings = avatars
                }
                if let series = combined["series_name_ja"] as? String, !series.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    metadata.plot = metadata.plot.isEmpty ? "系列：\(series)" : "\(metadata.plot) · 系列：\(series)"
                }
            }
        }
        metadata.country = "日本"
        return metadata
    }

    static func kmib(code: String) async throws -> PeachMediaMetadata {
        let listURL = "https://www.k-mib.com/video/video-list.php?keyword=\(encodeQuery(code))&sort=N&filter=T&filterIdx=&page=1"
        let list = try await request(urlString: listURL, source: .kmib, allowBrowserFallback: false)
        var candidates: [String] = []
        if let regex = try? NSRegularExpression(pattern: "view\\('([0-9]+)'\\s*,\\s*'([^']*)'\\)", options: []) {
            let ns = list.text as NSString
            for match in regex.matches(in: list.text, range: NSRange(location: 0, length: ns.length)) {
                let idx = ns.substring(with: match.range(at: 1))
                let target = ns.substring(with: match.range(at: 2))
                if target.contains("video-view"), !candidates.contains(idx) { candidates.append(idx); if candidates.count >= 32 { break } }
            }
        }
        guard !candidates.isEmpty else { throw PeachScrapeFailure.miss("K-MIB 官网搜索没有返回作品页") }
        for idx in candidates.prefix(3) {
            try Task.checkCancellation()
            guard let detail = try? await request(urlString: "https://www.k-mib.com/video/video-view.php?idx=\(idx)", source: .kmib, allowBrowserFallback: false) else { continue }
            let page = detail.text
            var fields: [String: String] = [:]
            if let regex = try? NSRegularExpression(pattern: "<div class=\"info-box\">[\\s\\S]*?<div class=\"head\">([\\s\\S]*?)</div>[\\s\\S]*?<div class=\"conts\">([\\s\\S]*?)</div>", options: [.caseInsensitive]) {
                let ns = page as NSString
                for match in regex.matches(in: page, range: NSRange(location: 0, length: ns.length)) {
                    let key = PeachText.cleanHTMLText(ns.substring(with: match.range(at: 1))).replacingOccurrences(of: " ", with: "").uppercased()
                    if fields[key] == nil { fields[key] = ns.substring(with: match.range(at: 2)) }
                }
            }
            var shown = PeachText.cleanHTMLText(fields["CODE"] ?? "").replacingOccurrences(of: "_", with: "-")
            if shown.uppercased().contains(" ") { shown = shown.components(separatedBy: " ").first ?? shown }
            let releaseDate = PeachText.cleanHTMLText(fields["RELEASEDATE"] ?? "")
            guard !shown.isEmpty, !releaseDate.isEmpty, releaseDate != "1970-01-01", sameCode(code, shown) else { continue }
            var metadata = newMetadata(source: .kmib, code: shown)
            metadata.normalizedNumber = shown
            metadata.title = PeachText.cleanHTMLText(fields["TITLE"] ?? "")
            metadata.plot = PeachText.cleanHTMLText(fields["INTRODUCTION"] ?? "")
            metadata.releaseDate = releaseDate
            if let runtimeText = fields["PLAYINGTIME"] {
                let text = PeachText.cleanHTMLText(runtimeText)
                let h = Double(PeachText.firstMatch("^([0-9]{1,2}):([0-9]{2}):([0-9]{2})$", in: text, group: 1)) ?? 0
                let m = Double(PeachText.firstMatch("^([0-9]{1,2}):([0-9]{2}):([0-9]{2})$", in: text, group: 2)) ?? 0
                let s = Double(PeachText.firstMatch("^([0-9]{1,2}):([0-9]{2}):([0-9]{2})$", in: text, group: 3)) ?? 0
                metadata.duration = max(0, h * 3600 + m * 60 + s)
            }
            let partnerLabels: [String: String] = ["JSMEDIA": "JS MEDIA", "STUDIOREAL": "Studio REAL", "SETFLIX": "SETFLIX", "PEEKO": "PEEKO", "MMP": "MMP", "JOGLOBAL": "JO GLOBAL"]
            let actorRaw = PeachText.cleanHTMLText(fields["ACTOR"] ?? "")
            var actors: [String] = []
            for part in actorRaw.components(separatedBy: CharacterSet(charactersIn: ",，")) {
                let name = part.trimmingCharacters(in: .whitespacesAndNewlines)
                let labelKey = name.replacingOccurrences(of: " ", with: "").uppercased()
                if !name.isEmpty && partnerLabels[labelKey] == nil && !actors.contains(name) { actors.append(name) }
            }
            metadata.actorNames = actors
            metadata.genre = PeachText.cleanHTMLText(fields["CATEGORY"] ?? "").components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ",")
            let cover = PeachText.firstMatch("div[^>]*class=\"[^\"]*video-wrap[^\"]*\"[\\s\\S]{0,3000}?<img[^>]*src=\"([^\"]+)\"", in: page)
            metadata.posterURLString = absolute(cover, base: detail.url)
            metadata.country = "韩国"
            return metadata
        }
        throw PeachScrapeFailure.transient("K-MIB 官网没有可核验的这个番号")
    }

    static func dmmGraphQL(_ query: String, variables: [String: Any], source: PeachScraperSourceKind) async throws -> [String: Any] {
        let body = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        let json = try await requestJSON(urlString: "https://api.video.dmm.co.jp/graphql", source: source, method: "POST", body: body, headers: ["Content-Type": "application/json", "Accept": "application/json"])
        guard let root = json as? [String: Any], let data = root["data"] as? [String: Any] else {
            throw PeachScrapeFailure.transient("DMM GraphQL 查询被拒绝或结构已变化")
        }
        return data
    }

    static func dmmContent(_ cid: String) async throws -> [String: Any]? {
        let query = "query PeachContent($id: ID!) { ppvContent(id: $id) { id title description makerContentId makerReleasedAt duration maker { id name } label { id name } series { id name } actresses { id name } directors { id name } genres { id name } packageImage { largeUrl mediumUrl } sampleImages { imageUrl } } }"
        let data = try await dmmGraphQL(query, variables: ["id": cid], source: .dmm)
        return data["ppvContent"] as? [String: Any]
    }

    static func dmm(code: String) async throws -> PeachMediaMetadata {
        let upper = code.uppercased()
        let letters = PeachText.firstMatch("^(?:[0-9]{3}|7|49)?([A-Z]{2,8})-?[0-9]", in: upper, group: 1, options: [.caseInsensitive])
        let digits = PeachText.firstMatch("[A-Z]{2,8}-?([0-9]{1,5})(?:[A-Z]{0,2})?$", in: upper, group: 1, options: [.caseInsensitive])
        let suffix = PeachText.firstMatch("[A-Z]{2,8}-?[0-9]{1,5}([A-Z]{0,2})$", in: upper, group: 1, options: [.caseInsensitive])
        guard !letters.isEmpty, let digitValue = Int(digits) else { throw PeachScrapeFailure.miss("DMM 无法识别这个番号") }
        let guess = String(format: "%@%05d%@", letters.lowercased(), digitValue, suffix.lowercased())
        func matches(_ item: [String: Any]) -> Bool {
            let maker = (item["makerContentId"] as? String) ?? ""
            let id = (item["id"] as? String) ?? ""
            return sameCode(code, maker) || sameCode(code, id) || sameCode(code, codeFromDMMCID(id))
        }
        var item: [String: Any]?
        var cachedFailure: PeachScrapeFailure?
        do { item = try await dmmContent(guess) } catch let failure as PeachScrapeFailure { cachedFailure = failure }
        if let found = item, !matches(found) { item = nil }
        if item == nil {
            let query = "query PeachSearch($limit: Int!, $sort: ContentSearchPPVSort!, $queryWord: String) { legacySearchPPV(limit: $limit, sort: $sort, queryWord: $queryWord) { result { contents { id } } } }"
            let body = try JSONSerialization.data(withJSONObject: ["query": query, "variables": ["limit": 30, "sort": "RELEASE_DATE", "queryWord": "\(letters) \(digits)"]] as [String: Any])
            do {
                let json = try await requestJSON(urlString: "https://api.video.dmm.co.jp/graphql", source: .dmm, method: "POST", body: body, headers: ["Content-Type": "application/json", "Accept": "application/json"])
                guard let root = json as? [String: Any], let data = root["data"] as? [String: Any], let search = data["legacySearchPPV"] as? [String: Any], let result = search["result"] as? [String: Any], let contents = result["contents"] as? [[String: Any]] else {
                    throw PeachScrapeFailure.transient("DMM 搜索响应结构无效")
                }
                var attempts = 0
                for row in contents {
                    let cid = (row["id"] as? String) ?? ""
                    if cid.isEmpty || cid == guess || !sameCode(code, codeFromDMMCID(cid)) { continue }
                    attempts += 1
                    if let candidate = try? await dmmContent(cid), matches(candidate) { item = candidate; break }
                    if attempts >= 2 { break }
                }
            } catch let failure as PeachScrapeFailure {
                if item == nil, cachedFailure != nil { throw cachedFailure! }
                if case .miss = failure {} else if item == nil { throw failure }
            }
        }
        guard let item else {
            if let cachedFailure, case .miss = cachedFailure { throw cachedFailure }
            throw PeachScrapeFailure.miss("DMM 搜索及身份核验完成，没有这个番号")
        }
        var metadata = newMetadata(source: .dmm, code: code)
        metadata.title = (item["title"] as? String) ?? ""
        metadata.plot = (item["description"] as? String) ?? ""
        metadata.releaseDate = httpDateISO(item["makerReleasedAt"])
        metadata.actorNames = names(from: item["actresses"], keys: ["name"])
        metadata.genre = names(from: item["genres"], keys: ["name"]).joined(separator: ", ")
        if let package = item["packageImage"] as? [String: Any] {
            let large = package["largeUrl"] as? String ?? ""
            let medium = package["mediumUrl"] as? String ?? ""
            metadata.posterURLString = large.isEmpty ? medium : large
        }
        metadata.country = "日本"
        if let duration = item["duration"] as? NSNumber { metadata.duration = max(0, duration.doubleValue) }
        else if let duration = item["duration"] as? String, let value = Double(duration) { metadata.duration = max(0, value) }
        var samples: [String] = []
        for image in (item["sampleImages"] as? [[String: Any]]) ?? [] {
            if let url = image["imageUrl"] as? String, !url.isEmpty, !samples.contains(url) { samples.append(url) }
        }
        metadata.artworkURLStrings = samples
        return metadata
    }

    static func fanza(code: String) async throws -> PeachMediaMetadata {
        let search = try await request(urlString: "https://www.dmm.co.jp/digital/videoa/-/list/=/searchstr=\(encodeQuery(code))/", source: .fanza, seesaa: true)
        if search.url.absoluteString.contains("not-available-in-your-region") || search.text.contains("not-available") {
            throw PeachScrapeFailure.transient("FANZA 地域限制：当前网络出口不在日本，无法访问 FANZA web 站点")
        }
        var cids: [String] = []
        for cid in PeachText.allMatches("detail/=/cid=([a-z0-9]+)/", in: search.text) where !cids.contains(cid) {
            cids.append(cid)
            if cids.count >= 3 { break }
        }
        guard !cids.isEmpty else { throw PeachScrapeFailure.miss("FANZA 搜索没有返回作品") }
        for cid in cids {
            try Task.checkCancellation()
            guard let detail = try? await request(urlString: "https://www.dmm.co.jp/digital/videoa/-/detail/=/cid=\(cid)/", source: .fanza, seesaa: true) else { continue }
            let page = detail.text
            var exact = page.uppercased().contains(code.uppercased())
            if !exact { exact = PeachText.allMatches(codePattern, in: page, group: 0).contains(where: { sameCode(code, $0) }) }
            guard exact else { continue }
            var metadata = newMetadata(source: .fanza, code: code)
            var title = PeachText.cleanHTMLText(PeachText.firstMatch("<meta property=\"og:title\" content=\"([^\"]*)\"", in: page))
            if title.isEmpty { title = PeachText.cleanHTMLText(PeachText.firstMatch("<h1[^>]*>([\\s\\S]*?)</h1>", in: page)) }
            metadata.title = title
            metadata.plot = PeachText.cleanHTMLText(PeachText.firstMatch("<meta property=\"og:description\" content=\"([^\"]*)\"", in: page))
            var cover = PeachText.firstMatch("<meta property=\"og:image\" content=\"([^\"]*)\"", in: page)
            if cover.isEmpty { cover = PeachText.firstMatch("<img[^>]+src=\"(https://pics\\.dmm\\.co\\.jp/[^\"]+)\"", in: page) }
            let large = cover.replacingOccurrences(of: "ps.jpg", with: "pl.jpg")
            metadata.posterURLString = large.isEmpty ? cover : large
            let actorBlocks = PeachText.allMatches("<a[^>]*href=\"[^\"]*/actress/=/actress_id=[^\"]*\"[^>]*>([\\s\\S]*?)</a>", in: page).joined(separator: "\n")
            metadata.actorNames = anchorNames(in: actorBlocks)
            let released = PeachText.cleanHTMLText(PeachText.firstMatch("(?:発売日|商品発売日)[^0-9<]{0,20}([0-9]{4}/[0-9]{2}/[0-9]{2})", in: page))
            metadata.releaseDate = released.replacingOccurrences(of: "/", with: "-")
            let runtime = PeachText.cleanHTMLText(PeachText.firstMatch("収録時間[^0-9<]{0,10}([0-9]+)分", in: page))
            metadata.duration = max(0, (Double(runtime) ?? 0) * 60)
            let genreBlocks = PeachText.allMatches("<a[^>]*href=\"[^\"]*/digital/videoa/-/genre/=/[^\"]*\"[^>]*>([\\s\\S]*?)</a>", in: page).joined(separator: "\n")
            metadata.genre = anchorNames(in: genreBlocks).joined(separator: ", ")
            metadata.country = "日本"
            return metadata
        }
        throw PeachScrapeFailure.miss("FANZA 搜索及身份核验完成，没有这个番号")
    }

    static func encodeQuery(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
    }
}