import Foundation

extension PeachScraperEngine {
    // MARK: - AIRAV

    static func airav(code: String) async throws -> PeachMediaMetadata {
        guard !code.isEmpty else { throw PeachScrapeFailure.miss("AIRAV 无法识别这个番号") }
        var terms: [String] = []
        let digits = fc2Identifier(code)
        if !digits.isEmpty { terms.append("FC2-PPV-\(digits)") }
        terms.append(code)
        let base = "https://airavmk.com"
        for term in terms {
            try Task.checkCancellation()
            let encoded = term.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? term
            guard let search = try? await request(urlString: "\(base)/search_result?kw=\(encoded)", source: .airav) else { continue }
            let blocks = PeachText.allMatches("<div[^>]*class=\"[^\"]*oneVideo[^\"]*\"([\\s\\S]*?)(?=<div[^>]*class=\"[^\"]*oneVideo|</body|$)", in: search.text)
            for block in blocks {
                let href = PeachText.firstMatch("<a[^>]*href=\"([^\"]+)\"", in: block)
                let title = PeachText.cleanHTMLText(PeachText.firstMatch("<h5[^>]*>([\\s\\S]*?)</h5>", in: block))
                var token = PeachText.firstMatch("^\\s*([A-Za-z0-9_-]+)", in: title)
                let lowerToken = token.lowercased()
                for label in ["caribbeancom", "1pondo", "10musume", "pacopacomama"] where lowerToken.hasPrefix(label) {
                    var rest = String(token.dropFirst(label.count))
                    if rest.hasPrefix("_") || rest.hasPrefix("-") { rest.removeFirst() }
                    if !rest.isEmpty { token = rest }
                    break
                }
                guard !href.isEmpty, !token.isEmpty, sameCode(code, token) else { continue }
                let detailURL = absolute(href, base: search.url)
                guard let detail = try? await request(urlString: detailURL, source: .airav) else { break }
                let page = detail.text
                var number = PeachText.cleanHTMLText(PeachText.firstMatch("<li[^>]*>[^<]*(?:番|番號|番号)[\\s\\S]{0,40}?<span[^>]*>([\\s\\S]*?)</span>", in: page))
                if number.isEmpty { number = PeachText.cleanHTMLText(PeachText.firstMatch("<li[^>]*class=\"[^\"]*video-number[^\"]*\"[^>]*>\\s*([A-Za-z0-9_-]+)", in: page)) }
                guard !number.isEmpty, sameCode(code, number) else { break }
                var metadata = newMetadata(source: .airav, code: code)
                var heading = PeachText.cleanHTMLText(PeachText.firstMatch("<div[^>]*class=\"[^\"]*video-title[^\"]*\"[\\s\\S]{0,300}?<h1[^>]*>([\\s\\S]*?)</h1>", in: page))
                if heading.isEmpty { heading = PeachText.cleanHTMLText(PeachText.firstMatch("<h1[^>]*>([\\s\\S]*?)</h1>", in: page)) }
                let headToken = PeachText.firstMatch("^\\s*([A-Za-z0-9_-]+)", in: heading)
                metadata.title = (!headToken.isEmpty && sameCode(code, headToken)) ? String(heading.dropFirst(headToken.count)).trimmingCharacters(in: .whitespacesAndNewlines) : heading
                var plot = PeachText.cleanHTMLText(PeachText.firstMatch("<div[^>]*class=\"[^\"]*video-info[^\"]*\"[\\s\\S]{0,60}?<p[^>]*>([\\s\\S]*?)</p>", in: page))
                let cover = PeachText.decodeHTMLEntities(PeachText.firstMatch("<meta[^>]*property=\"og:image\"[^>]*content=\"([^\"]+)\"", in: page))
                metadata.posterURLString = absolute(cover, base: detail.url)
                let actorBlocks = PeachText.allMatches("<a[^>]*href=\"[^\"]*actor\\?id=[^\"]*\"[^>]*>([\\s\\S]*?)</a>", in: page).joined(separator: "\n")
                metadata.actorNames = anchorNames(in: actorBlocks)
                let tagBlocks = PeachText.allMatches("<a[^>]*href=\"[^\"]*tag\\?tid=[^\"]*\"[^>]*>([\\s\\S]*?)</a>", in: page).joined(separator: "\n")
                metadata.genre = anchorNames(in: tagBlocks).joined(separator: ", ")
                if !metadata.genre.isEmpty && !plot.isEmpty { plot += "\n" + metadata.genre }
                metadata.plot = plot
                metadata.studio = PeachText.cleanHTMLText(PeachText.firstMatch("<a[^>]*href=\"[^\"]*tag\\?fid=[^\"]*\"[^>]*>([\\s\\S]*?)</a>", in: page))
                metadata.releaseDate = PeachText.cleanHTMLText(PeachText.firstMatch("<i[^>]*class=\"[^\"]*fa-clock[^\"]*\"[^>]*>\\s*</i>\\s*([^<]+)<", in: page))
                metadata.country = "日本"
                return metadata
            }
            break
        }
        throw PeachScrapeFailure.miss("AIRAV 搜索及身份核验完成，没有这个番号")
    }

    // MARK: - AVSOX

    static func avsoxNamedEntity(_ value: Any?, prefix: String) -> String {
        var entity = value
        if let array = value as? [Any] { entity = array.first }
        guard let dict = entity as? [String: Any] else { return "" }
        for suffix in ["", "_ja", "_en", "_cn", "_tw"] {
            if let name = dict["\(prefix)Name\(suffix)"] as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return name.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return ""
    }

    static func avsoxNamedList(_ value: Any?, prefix: String) -> [String] {
        guard let array = value as? [Any] else { return [] }
        var result: [String] = []
        for row in array {
            let name = avsoxNamedEntity(row, prefix: prefix)
            if !name.isEmpty && !result.contains(name) { result.append(name) }
        }
        return result
    }

    static func avsox(code: String) async throws -> PeachMediaMetadata {
        guard !code.isEmpty else { throw PeachScrapeFailure.miss("AVSOX 无法识别这个番号") }
        let shell = try await request(urlString: "https://avsox.click/cn/", source: .avsox)
        var token = PeachText.firstMatch("<meta[^>]*name=\"csrf-token\"[^>]*content=\"([^\"]+)\"", in: shell.text)
        if token.isEmpty { token = PeachText.firstMatch("<meta[^>]*content=\"([^\"]+)\"[^>]*name=\"csrf-token\"", in: shell.text) }
        let encodedCode = code.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? code
        var headers: [String: String] = [
            "Accept": "application/json, text/plain, */*",
            "Content-Type": "application/json",
            "Origin": "https://avsox.click",
            "Referer": "https://avsox.click/cn/search/\(encodedCode)",
            "X-Requested-With": "XMLHttpRequest",
        ]
        if !token.isEmpty { headers["X-CSRF-Token"] = token }
        let searchPayload: [Any] = [["search": code, "lang": "cn"], 60, 1]
        let searchBody = try JSONSerialization.data(withJSONObject: searchPayload)
        let searchJSON = try await requestJSON(urlString: "https://avsox.click/javu/data/api/search", source: .avsox, method: "POST", body: searchBody, headers: headers)
        guard let envelope = searchJSON as? [String: Any], let rows = envelope["data"] as? [[String: Any]] else {
            throw PeachScrapeFailure.transient("AVSOX 搜索响应结构无效")
        }
        var movieID = ""
        for row in rows {
            let fanhao = (row["movieFanHao"] as? String) ?? ""
            let candidate = (row["movieId"] as? String) ?? ""
            if candidate.isEmpty { continue }
            if fanhao.lowercased() == code.lowercased() { movieID = candidate; break }
            if movieID.isEmpty && !fanhao.isEmpty && sameCode(code, fanhao) { movieID = candidate }
        }
        guard !movieID.isEmpty else { throw PeachScrapeFailure.miss("AVSOX 没有这个番号") }
        headers["Referer"] = "https://avsox.click/cn/movies/\(movieID)"
        let moviePayload: [Any] = [movieID, "cn"]
        let movieBody = try JSONSerialization.data(withJSONObject: moviePayload)
        let detailJSON = try await requestJSON(urlString: "https://avsox.click/javu/data/api/getMovie", source: .avsox, method: "POST", body: movieBody, headers: headers)
        guard let detailEnvelope = detailJSON as? [String: Any], let movie = detailEnvelope["data"] as? [String: Any] else {
            throw PeachScrapeFailure.transient("AVSOX 作品响应结构无效")
        }
        let fanhao = (movie["movieFanHao"] as? String) ?? ""
        guard !fanhao.isEmpty, sameCode(code, fanhao) else {
            throw PeachScrapeFailure.miss("AVSOX 返回作品与原始番号不一致")
        }
        var metadata = newMetadata(source: .avsox, code: fanhao)
        for key in ["title", "title_ja", "title_en", "title_cn", "title_tw"] {
            if let value = movie[key] as? String, !value.isEmpty { metadata.title = value; break }
        }
        for key in ["description", "description_cn", "description_ja", "description_en", "description_tw"] {
            if let value = movie[key] as? String, !value.isEmpty { metadata.plot = value; break }
        }
        metadata.releaseDate = (movie["releaseDate"] as? String) ?? ""
        if let length = movie["length"] as? NSNumber { metadata.duration = max(0, length.doubleValue * 60) }
        else if let length = movie["length"] as? String, let value = Double(length) { metadata.duration = max(0, value * 60) }
        metadata.posterURLString = (movie["posterLarge"] as? String) ?? ""
        if metadata.posterURLString.isEmpty { metadata.posterURLString = (movie["posterSmall"] as? String) ?? "" }
        var artworks: [String] = []
        for value in (movie["sampleLarge"] as? [Any]) ?? [] {
            if let url = value as? String, !url.isEmpty, artworks.count < 12 { artworks.append(url) }
        }
        metadata.artworkURLStrings = artworks
        metadata.actorNames = avsoxNamedList(movie["star"], prefix: "star")
        metadata.genre = avsoxNamedList(movie["genre"], prefix: "genre").joined(separator: ", ")
        let studio = avsoxNamedEntity(movie["studio"], prefix: "studio")
        let label = avsoxNamedEntity(movie["label"], prefix: "label")
        let series = avsoxNamedEntity(movie["series"], prefix: "series")
        let director = avsoxNamedEntity(movie["director"], prefix: "director")
        metadata.studio = !label.isEmpty ? label : studio
        metadata.series = series
        metadata.director = director
        var notes: [String] = []
        if !studio.isEmpty { notes.append("片商：\(studio)") }
        if !label.isEmpty { notes.append("厂牌：\(label)") }
        if !series.isEmpty { notes.append("系列：\(series)") }
        if !director.isEmpty { notes.append("导演：\(director)") }
        if !notes.isEmpty {
            let line = notes.joined(separator: " · ")
            metadata.plot = metadata.plot.isEmpty ? line : "\(metadata.plot)\n\(line)"
        }
        metadata.country = "日本"
        return metadata
    }

    // MARK: - Prestige

    static func prestigeStripSKUPrefix(_ sku: String) -> String {
        for prefix in ["JTKT", "GOOE", "CTKT", "STKT", "PTKT", "WTKT", "TKT"] where sku.hasPrefix(prefix) {
            let rest = String(sku.dropFirst(prefix.count))
            if let first = rest.first, first.isLetter || first.isNumber { return rest }
        }
        return sku
    }

    static func prestige(code: String) async throws -> PeachMediaMetadata {
        let upper = code.uppercased()
        let prefix = seriesPrefix(upper)
        let owned: Set<String> = ["ABF", "ABP", "ABS", "ABW", "AKA", "DIC", "DOCP", "FIR", "FIV", "HRV", "JBS", "KBI", "LXVS", "ONEZ", "PPT", "PXH", "SGA", "TRE", "YRH", "YRZ"]
        guard !prefix.isEmpty, owned.contains(prefix) else { throw PeachScrapeFailure.miss("Prestige 只收自家番号，前缀不匹配") }
        let encoded = upper.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? upper
        let searchURL = "https://www.prestige-av.com/api/search?isEnabledQuery=true&searchText=\(encoded)&isEnableAggregation=false&release=false&reservation=false&soldOut=false&from=0&aggregationTermsSize=0&size=20"
        var response: (text: String, data: Data, url: URL)
        do { response = try await request(urlString: searchURL, source: .prestige, headers: ["Accept": "application/json"]) }
        catch let failure as PeachScrapeFailure {
            if case .transient(let message) = failure, message.contains("451") {
                throw PeachScrapeFailure.transient("Prestige 限定日本 IP，当前网络出口被 CloudFront 拦截")
            }
            throw failure
        }
        guard let payload = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
              let hitsRoot = payload["hits"] as? [String: Any], let hits = hitsRoot["hits"] as? [[String: Any]] else {
            throw PeachScrapeFailure.transient("Prestige 搜索响应结构无效")
        }
        var uuids: [String] = []
        for hit in hits {
            guard let source = hit["_source"] as? [String: Any] else { continue }
            let itemID = (source["deliveryItemId"] as? String) ?? ""
            let uuid = ((source["productUuid"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !uuid.isEmpty else { continue }
            let stripped = prestigeStripSKUPrefix(itemID)
            if sameCode(code, itemID) || sameCode(code, stripped) {
                if !uuids.contains(uuid) { uuids.insert(uuid, at: 0) }
            } else if sameCode(code, stripped) || itemID.uppercased().hasSuffix(upper) {
                if !uuids.contains(uuid) { uuids.append(uuid) }
            }
        }
        for uuid in uuids {
            try Task.checkCancellation()
            let encodedUUID = uuid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? uuid
            guard let detail = try? await request(urlString: "https://www.prestige-av.com/api/product/\(encodedUUID)", source: .prestige, headers: ["Accept": "application/json"]),
                  let data = try? JSONSerialization.jsonObject(with: detail.data) as? [String: Any] else { continue }
            var skus: [String] = []
            for row in (data["sku"] as? [[String: Any]]) ?? [] {
                if let itemID = row["deliveryItemId"] as? String, !itemID.isEmpty { skus.append(itemID) }
            }
            var bareNumber = ""
            for sku in skus {
                let stripped = prestigeStripSKUPrefix(sku)
                if stripped.uppercased() == sku.uppercased() { bareNumber = stripped; break }
            }
            let number = bareNumber.isEmpty ? (skus.first.map { prestigeStripSKUPrefix($0) } ?? "") : bareNumber
            guard !number.isEmpty, sameCode(code, number) else { continue }
            var metadata = newMetadata(source: .prestige, code: code)
            metadata.title = (data["title"] as? String) ?? ""
            metadata.plot = PeachText.cleanHTMLText((data["body"] as? String) ?? "")
            if let play = data["playTime"] as? NSNumber { metadata.duration = max(0, play.doubleValue * 60) }
            else if let play = data["playTime"] as? String, let value = Double(play) { metadata.duration = max(0, value * 60) }
            metadata.actorNames = names(from: data["actress"], keys: ["name"])
            metadata.genre = names(from: data["genre"], keys: ["name"]).joined(separator: ", ")
            let deliveryText = (data["mgsStartAt"] as? String) ?? (data["createdAt"] as? String) ?? ""
            let delivery = PeachText.firstMatch("([0-9]{4}-[0-9]{2}-[0-9]{2})", in: deliveryText)
            var notes: [String] = []
            if !delivery.isEmpty { notes.append("配信开始日：\(delivery)") }
            let labelName = !avsoxNamedEntity(data["label"], prefix: "label").isEmpty ? avsoxNamedEntity(data["label"], prefix: "label") : avsoxNamedEntity(data["maker"], prefix: "maker")
            if !labelName.isEmpty { notes.append("厂牌：\(labelName)"); metadata.studio = labelName }
            let seriesName = avsoxNamedEntity(data["series"], prefix: "series")
            if !seriesName.isEmpty { notes.append("系列：\(seriesName)"); metadata.series = seriesName }
            if !notes.isEmpty {
                let line = notes.joined(separator: " · ")
                metadata.plot = metadata.plot.isEmpty ? line : "\(metadata.plot)\n\(line)"
            }
            let frontPath = ((data["thumbnail"] as? [String: Any])?["path"] as? String) ?? ""
            let spreadPath = ((data["packageImage"] as? [String: Any])?["path"] as? String) ?? ""
            func mediaURL(_ path: String) -> String {
                if path.isEmpty { return "" }
                return path.hasPrefix("http") ? path : "https://www.prestige-av.com/api/media/\(path)"
            }
            let poster = mediaURL(frontPath)
            let cover = mediaURL(spreadPath)
            metadata.posterURLString = cover.isEmpty ? poster : cover
            var artworks: [String] = []
            if !poster.isEmpty { artworks.append(poster) }
            for row in (data["media"] as? [[String: Any]]) ?? [] {
                let url = mediaURL((row["path"] as? String) ?? "")
                if !url.isEmpty && !artworks.contains(url) && artworks.count < 12 { artworks.append(url) }
            }
            metadata.artworkURLStrings = artworks
            metadata.country = "日本"
            return metadata
        }
        throw PeachScrapeFailure.miss("Prestige 搜索及身份核验完成，没有这个番号")
    }

    // MARK: - MGStage

    static func mgstage(code: String) async throws -> PeachMediaMetadata {
        let upper = code.uppercased()
        guard !upper.isEmpty else { throw PeachScrapeFailure.miss("MGStage 无法识别这个番号") }
        for variant in queryVariants(upper) {
            try Task.checkCancellation()
            let encoded = encodeQuery(variant)
            var detailURL = "https://www.mgstage.com/product/product_detail/\(encoded)/"
            var detail: (text: String, data: Data, url: URL)? = try? await request(urlString: detailURL, source: .mgstage, seesaa: true)
            var page = detail?.text ?? ""
            if PeachText.firstMatch("<h1[^>]*>([\\s\\S]*?)</h1>", in: page).isEmpty {
                var found = false
                if let search = try? await request(urlString: "https://www.mgstage.com/search/cSearch.php?search_word=\(encoded)", source: .mgstage, seesaa: true) {
                    for candidate in PeachText.allMatches("href=\"[^\"]*/product/product_detail/([^/]+)/\"", in: search.text) where sameCode(code, candidate) {
                        detailURL = "https://www.mgstage.com/product/product_detail/\(candidate)/"; found = true; break
                    }
                    let tail = PeachText.firstMatch("([0-9]+)\\s*$", in: variant)
                    if !found && !tail.isEmpty && tail != variant {
                        if let tailSearch = try? await request(urlString: "https://www.mgstage.com/search/cSearch.php?search_word=\(encodeQuery(tail))", source: .mgstage, seesaa: true) {
                            for candidate in PeachText.allMatches("href=\"[^\"]*/product/product_detail/([^/]+)/\"", in: tailSearch.text) where sameCode(code, candidate) {
                                detailURL = "https://www.mgstage.com/product/product_detail/\(candidate)/"; found = true; break
                            }
                        }
                    }
                }
                guard found else { continue }
                detail = try? await request(urlString: detailURL, source: .mgstage, seesaa: true)
                page = detail?.text ?? ""
            }
            let title = PeachText.cleanHTMLText(PeachText.firstMatch("<h1[^>]*>([\\s\\S]*?)</h1>", in: page))
            guard !title.isEmpty else { continue }
            var metadata = newMetadata(source: .mgstage, code: code)
            metadata.title = title
            let number = PeachText.firstMatch("/product_detail/([^/]+)/", in: detailURL)
            metadata.normalizedNumber = number.isEmpty ? variant : number
            let tagBlock = PeachText.firstMatch("<th[^>]*>[^<]*ジャンル[^<]*</th>\\s*<td[^>]*>([\\s\\S]*?)</td>", in: page)
            metadata.genre = anchorNames(in: tagBlock).joined(separator: ", ")
            let amateurTag = metadata.genre.contains("素人")
            if !amateurTag {
                let actorBlock = PeachText.firstMatch("<th[^>]*>[^<]*出演[^<]*</th>\\s*<td[^>]*>([\\s\\S]*?)</td>", in: page)
                metadata.actorNames = anchorNames(in: actorBlock)
            }
            let studio = PeachText.cleanHTMLText(PeachText.firstMatch("<th[^>]*>[^<]*メーカー[^<]*</th>\\s*<td[^>]*>[\\s\\S]*?<a[^>]*>([\\s\\S]*?)</a>", in: page))
            let label = PeachText.cleanHTMLText(PeachText.firstMatch("<th[^>]*>[^<]*レーベル[^<]*</th>\\s*<td[^>]*>[\\s\\S]*?<a[^>]*>([\\s\\S]*?)</a>", in: page))
            let series = PeachText.cleanHTMLText(PeachText.firstMatch("<th[^>]*>[^<]*シリーズ[^<]*</th>\\s*<td[^>]*>[\\s\\S]*?<a[^>]*>([\\s\\S]*?)</a>", in: page))
            var notes: [String] = []
            if !studio.isEmpty { notes.append("片商：\(studio)"); metadata.studio = studio }
            if !label.isEmpty { notes.append("厂牌：\(label)") }
            if !series.isEmpty { notes.append("系列：\(series)"); metadata.series = series }
            let runtimeText = PeachText.cleanHTMLText(PeachText.firstMatch("<th[^>]*>[^<]*収録時間[^<]*</th>\\s*<td[^>]*>([\\s\\S]*?)</td>", in: page))
            if let minutes = Double(PeachText.firstMatch("([0-9]+)", in: runtimeText)) { metadata.duration = max(0, minutes * 60) }
            metadata.releaseDate = PeachText.cleanHTMLText(PeachText.firstMatch("<th[^>]*>[^<]*配信開始日[^<]*</th>\\s*<td[^>]*>([\\s\\S]*?)</td>", in: page))
            var cover = PeachText.decodeHTMLEntities(PeachText.firstMatch("<a[^>]*id=\"EnlargeImage\"[^>]*href=\"([^\"]+)\"", in: page))
            if cover.isEmpty { cover = PeachText.decodeHTMLEntities(PeachText.firstMatch("<img[^>]*class=\"[^\"]*enlarge_image[^\"]*\"[^>]*src=\"([^\"]+)\"", in: page)) }
            metadata.posterURLString = absolute(cover, base: detail?.url)
            var artworks: [String] = []
            if !cover.isEmpty {
                let directory = (cover as NSString).deletingLastPathComponent
                let fileName = (cover as NSString).lastPathComponent
                if fileName.hasPrefix("pb_e_") {
                    artworks.append("\(directory)/pf_e_\(String(fileName.dropFirst(5)))")
                }
            }
            let sampleBlock = PeachText.firstMatch("<dl[^>]*id=\"sample-photo\"([\\s\\S]*?)</dl>", in: page)
            for href in PeachText.allMatches("<a[^>]*href=\"([^\"]+)\"", in: sampleBlock) {
                let url = absolute(PeachText.decodeHTMLEntities(href), base: detail?.url)
                if !url.isEmpty && !artworks.contains(url) && artworks.count < 12 { artworks.append(url) }
            }
            metadata.artworkURLStrings = artworks
            let intro = PeachText.cleanHTMLText(PeachText.firstMatch("<dl[^>]*id=\"introduction\"[\\s\\S]*?<dd[^>]*>([\\s\\S]*?)</dd>", in: page)).replacingOccurrences(of: "すべてを見る", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !intro.isEmpty { notes.insert(intro, at: 0) }
            metadata.plot = notes.joined(separator: " · ")
            metadata.country = "日本"
            return metadata
        }
        throw PeachScrapeFailure.miss("MGStage 搜索及身份核验完成，没有这个番号")
    }

    // MARK: - FALENO / DAHLIA WordPress works

    static func wpWorks(code: String, host: String, restPrefix: String, studio: String, sourceName: String) async throws -> PeachMediaMetadata {
        let upper = code.uppercased()
        let slug = upper.lowercased().filter { $0.isLetter || $0.isNumber }
        guard !slug.isEmpty else { throw PeachScrapeFailure.miss("\(sourceName) 无法识别这个番号") }
        let url = "https://\(host)\(restPrefix)/wp-json/wp/v2/works?slug=\(slug)"
        let response = try await request(urlString: url, source: sourceName == "FALENO" ? .faleno : .dahlia, headers: ["Accept": "application/json"])
        guard let posts = try? JSONSerialization.jsonObject(with: response.data) as? [[String: Any]] else {
            throw PeachScrapeFailure.transient("\(sourceName) WP works 响应不是数组")
        }
        guard let post = posts.first(where: { (($0["slug"] as? String) ?? "").lowercased() == slug }) else {
            throw PeachScrapeFailure.miss("\(sourceName) 没有这个番号")
        }
        let acf = post["acf"] as? [String: Any] ?? [:]
        let images = post["acf_custom_images"] as? [String: Any] ?? [:]
        var metadata = newMetadata(source: sourceName == "FALENO" ? .faleno : .dahlia, code: code)
        let lowerSlug = ((post["slug"] as? String) ?? slug).lowercased()
        let letters = PeachText.firstMatch("^([a-z]+)", in: lowerSlug)
        let digits = PeachText.firstMatch("^([a-z]+)([0-9]+)", in: lowerSlug, group: 2)
        let tail = PeachText.firstMatch("^([a-z]+)([0-9]+)([a-z]*)$", in: lowerSlug, group: 3)
        metadata.normalizedNumber = letters.isEmpty || digits.isEmpty ? lowerSlug.uppercased() : "\(letters.uppercased())-\(digits)\(tail.uppercased())"
        var actors: [String] = []
        let actorRaw = (acf["出演女優"] as? String) ?? ""
        for part in actorRaw.components(separatedBy: "/") {
            for piece in part.components(separatedBy: "、") {
                let name = piece.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty && !actors.contains(name) { actors.append(name) }
            }
        }
        metadata.actorNames = actors
        var rawTitle = (acf["作品名"] as? String) ?? ""
        if rawTitle.isEmpty, let titleDict = post["title"] as? [String: Any] { rawTitle = (titleDict["rendered"] as? String) ?? "" }
        var title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        for actor in actors where !actor.isEmpty && title.hasSuffix(actor) {
            title = String(title.dropLast(actor.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        metadata.title = title
        metadata.plot = PeachText.cleanHTMLText((acf["作品紹介文"] as? String) ?? "")
        metadata.releaseDate = (acf["発売日（表示用）"] as? String) ?? ""
        if let minutes = Double(PeachText.firstMatch("([0-9]+)", in: (acf["収録時間"] as? String) ?? "")) { metadata.duration = max(0, minutes * 60) }
        let main = (images["main_photo_url"] as? String) ?? ""
        let sub = (images["sub_photo_url"] as? String) ?? ""
        metadata.posterURLString = main.isEmpty ? sub : main
        var artworks: [String] = []
        if !sub.isEmpty { artworks.append(sub) }
        for value in (images["gallery_urls"] as? [String]) ?? [] {
            if !value.isEmpty && !artworks.contains(value) && artworks.count < 12 { artworks.append(value) }
        }
        metadata.artworkURLStrings = artworks
        metadata.studio = studio
        metadata.country = "日本"
        return metadata
    }

    // MARK: - 片商官网（29 家路由）

    static let makerDomainTable: [String: String] = [
        "ATTACKERS": "attackers.net", "BEFREE": "befreebe.com", "BI": "bi-av.com", "BIBIAN": "bibian-av.com",
        "DAS": "dasdas.jp", "EBODY": "www.av-e-body.com", "FETCH": "fitch-av.com", "HAJIME": "hajimekikaku.com",
        "HONNAKA": "honnaka.jp", "HUNTER": "hhh-av.com", "IDEA": "ideapocket.com", "KAWAII": "kawaiikawaii.jp",
        "KIRAKIRA": "kirakira-av.com", "MADONNA": "www.madonna-av.com", "MIMAN": "miman.jp", "MKO": "mko-labo.net",
        "MOODYZ": "moodyz.com", "MUKU": "muku.tv", "MVG": "mvg.jp", "NANPA": "nanpa-japan.jp",
        "OPPAI": "oppai-av.com", "OPERA": "av-opera.jp", "PREMIUM": "premium-beauty.com", "ROOKIE": "rookie-av.jp",
        "S1": "s1s1s1.com", "TAMEIKE": "tameikegoro.jp", "TOSATSU": "to-satsu.com", "V": "v-av.com",
        "WANZ": "www.wanz-factory.com",
    ]

    static let makerSeriesTable: [String: [String]] = [
        "ATTACKERS": ["ATVR", "RBK", "RBD", "SAME", "SHKD", "ATID", "ADN", "ATKD", "JBD", "SSPD", "ATAD", "AZSD"],
        "BEFREE": ["BF"],
        "BI": ["CJVR", "CJOD", "BBI", "BIB", "CJOB", "BEB", "BID", "BIST", "BWB"],
        "BIBIAN": ["BBVR", "BBAN"],
        "DAS": ["DSVR", "DASS", "DAZD", "DASD", "PLA"],
        "EBODY": ["EBVR", "EBOD", "MKCK", "EYAN"],
        "FETCH": ["FCVR", "JUFE", "JUFD", "JFB", "JUNY", "NYB", "FINH", "GCF", "NIMA"],
        "HAJIME": ["HJBB", "HJMO", "AVGL"],
        "HONNAKA": ["HNVR", "HMN", "HNDB", "HND", "KRND", "HNKY", "HNJC", "HNSE"],
        "HUNTER": ["HUNTB", "HUNTA", "HUNT", "HUNBL", "ROYD", "TYSF"],
        "IDEA": ["IPVR", "IPX", "IPZ", "IPTD", "IPSD", "IDBD", "SUPD", "IPIT", "AND", "HPD", "TKIPZ", "IPZZ", "COSD", "ANPD", "DAN", "ALAD", "KIPX"],
        "KAWAII": ["KAVR", "CAWD", "KWBD", "KAWD", "KWSR", "KWSD", "KANE"],
        "KIRAKIRA": ["KIVR", "BLK", "KIBD", "KIFD", "KIRD", "KISD", "SET"],
        "MADONNA": ["JUVR", "JUSD", "JUQ", "JUY", "JUX", "JUL", "JUK", "JUC", "JUKD", "OBA", "ROEB", "ROE", "URE", "MDON", "OBE", "JUMS"],
        "MIMAN": ["MMVR", "MMND", "MMXD", "AOM"],
        "MKO": ["MVR", "MISM", "EMLB"],
        "MOODYZ": ["MDVR", "MIDV", "MIDE", "MIDD", "MIBD", "MIMK", "MIID", "MIGD", "MIFD", "MIAE", "MIAD", "MIAA", "MDL", "MDJ", "MDI", "MDG", "MDF", "MDE", "MDLD", "MDED", "MIZD", "MIRD", "MDJD", "RMID", "MDID", "MDMD", "MIMU", "MDPD", "MIVD", "MDUD", "MDGD", "MDVD", "MIAS", "MIQD", "MINT", "RMPD", "MDRD", "TKMIDE", "TKMIDD", "KMIDE", "TKMIGD", "MDFD", "RMWD", "MIAB"],
        "MUKU": ["MUCD", "MUDR", "MUKD", "SMCD", "MUKC"],
        "MVG": ["MVBD", "MVSD"],
        "NANPA": ["NJVR", "NPPJ", "NPJB"],
        "OPERA": ["OPVR", "OPBD", "OPUD"],
        "OPPAI": ["PPVR", "PPPE", "PPBD", "PPPD", "PPSD", "PPFD"],
        "PREMIUM": ["PRVR", "PGD", "PRED", "PBD", "PJD", "PRTD", "PXD", "PID", "PTV"],
        "ROOKIE": ["RVR", "RBB", "RKI"],
        "S1": ["SIVR", "SSIS", "SSNI", "SNIS", "SOE", "ONED", "ONE", "ONSD", "OFJE", "SPS", "TKSOE"],
        "TAMEIKE": ["MEVR", "MEYD", "MBYD", "MDYD", "MNYD"],
        "TOSATSU": ["CLVR", "STOL", "CLUB"],
        "V": ["VVVD", "VICD", "VIZD", "VSPD"],
        "WANZ": ["WAVR", "WAAA", "BMW", "WANZ"],
    ]

    static func makerDomain(for code: String) -> String {
        let prefix = seriesPrefix(code)
        for (maker, list) in makerSeriesTable where list.contains(prefix) {
            return makerDomainTable[maker] ?? ""
        }
        return ""
    }

    static func makerTableBlock(_ html: String, keyword: String) -> String {
        let parts = html.components(separatedBy: "<div class=\"th\">")
        for index in 1..<max(parts.count, 1) where index < parts.count {
            let chunk = parts[index]
            if chunk.lowercased().hasPrefix(keyword.lowercased()) {
                if let next = chunk.range(of: "<div class=\"th\">") { return String(chunk[..<next.lowerBound]) }
                return chunk
            }
        }
        return ""
    }

    static func makers(code: String) async throws -> PeachMediaMetadata {
        let upper = code.uppercased()
        let domain = makerDomain(for: upper)
        guard !domain.isEmpty else { throw PeachScrapeFailure.miss("片商官网路由表不认这个番号前缀") }
        let number = upper.replacingOccurrences(of: "-", with: "").lowercased()
        let detailURL = "https://\(domain)/works/detail/\(number)"
        let detail = try await request(urlString: detailURL, source: .makers, seesaa: true)
        let page = detail.text
        let rawNumber = PeachText.cleanHTMLText(PeachText.firstMatch("<p[^>]*>([\\s\\S]*?)</p>", in: makerTableBlock(page, keyword: "品番")))
        let shown = !PeachText.firstMatch("([A-Z]+[0-9]+)", in: rawNumber).isEmpty ? PeachText.firstMatch("([A-Z]+[0-9]+)", in: rawNumber) : rawNumber
        guard !shown.isEmpty, sameCode(code, shown) else {
            throw PeachScrapeFailure.miss("片商官网返回作品与原始番号不一致")
        }
        var metadata = newMetadata(source: .makers, code: code)
        metadata.normalizedNumber = shown.uppercased()
        let rawTitle = PeachText.cleanHTMLText(PeachText.firstMatch("<title[^>]*>([\\s\\S]*?)</title>", in: page))
        metadata.title = rawTitle.components(separatedBy: " | ").first ?? rawTitle
        let suffix = rawTitle.components(separatedBy: " | ").dropFirst().joined(separator: " | ")
        let studio = PeachText.firstMatch("【(.+?)】", in: suffix)
        if !studio.isEmpty { metadata.studio = studio }
        metadata.genre = anchorNames(in: makerTableBlock(page, keyword: "ジャンル")).joined(separator: ", ")
        metadata.actorNames = anchorNames(in: makerTableBlock(page, keyword: "女優"))
        metadata.releaseDate = PeachText.cleanHTMLText(PeachText.firstMatch("<a[^>]*>([\\s\\S]*?)</a>", in: makerTableBlock(page, keyword: "発売日")))
        let runtime = PeachText.cleanHTMLText(PeachText.firstMatch("<p[^>]*>([\\s\\S]*?)</p>", in: makerTableBlock(page, keyword: "収録時間")))
        if let minutes = Double(PeachText.firstMatch("([0-9]+)", in: runtime)) { metadata.duration = max(0, minutes * 60) }
        let series = PeachText.cleanHTMLText(PeachText.firstMatch("<a[^>]*>([\\s\\S]*?)</a>", in: makerTableBlock(page, keyword: "シリーズ")))
        let director = PeachText.cleanHTMLText(PeachText.firstMatch("<p[^>]*>([\\s\\S]*?)</p>", in: makerTableBlock(page, keyword: "監督")))
        if !series.isEmpty { metadata.series = series }
        if !director.isEmpty && director != "---" { metadata.director = director }
        var notes: [String] = []
        if !studio.isEmpty { notes.append("片商：\(studio.components(separatedBy: "(").first ?? studio)") }
        if !series.isEmpty { notes.append("系列：\(series)") }
        if !director.isEmpty && director != "---" { notes.append("导演：\(director)") }
        metadata.plot = notes.joined(separator: " · ")
        // 作品页封面与全部剧照都在同一个 p-slider/swiper 容器里，一次性提取全部懒加载图；
        // 去掉旧的“每个容器只取第一张 + 派生低清缩略图”逻辑，避免缺剧照或只有低清图。
        let slides = PeachMakerArtworkExtractor.sliderImageURLs(in: page, base: detail.url)
        if let first = slides.first {
            metadata.posterURLString = first
            if slides.count > 1 { metadata.artworkURLStrings = Array(slides.dropFirst()) }
        }
        if metadata.posterURLString.isEmpty {
            metadata.posterURLString = ogImage(in: page, base: detail.url)
        }
        metadata.country = "日本"
        return metadata
    }

    // MARK: - FC2Club / FreeJavBT / JavArchive

    static func fc2Club(code: String) async throws -> PeachMediaMetadata {
        let digits = fc2Identifier(code)
        guard !digits.isEmpty else { throw PeachScrapeFailure.miss("FC2Club 只收 FC2 番号") }
        let result = try await request(urlString: "https://fc2club.top/html/FC2-\(digits).html", source: .fc2club, seesaa: true)
        let page = result.text
        guard page.contains("show-top-grids") else { throw PeachScrapeFailure.miss("FC2Club 没有这个番号") }
        var metadata = newMetadata(source: .fc2club, code: code)
        metadata.title = PeachText.cleanHTMLText(PeachText.firstMatch("<div[^>]*class=\"[^\"]*show-top-grids[^\"]*\"[\\s\\S]{0,4000}?<h3[^>]*>([\\s\\S]*?)</h3>", in: page))
        let cover = PeachText.decodeHTMLEntities(PeachText.firstMatch("<div[^>]*class=\"[^\"]*show-top-grids[^\"]*\"[\\s\\S]{0,2000}?<img[^>]*src=\"([^\"]+)\"", in: page))
        metadata.posterURLString = absolute(cover, base: result.url)
        let slides = PeachText.firstMatch("<ul[^>]*class=\"[^\"]*slides[^\"]*\"[\\s\\S]*?</ul>", in: page)
        metadata.actorNames = anchorNames(in: slides)
        let tagBlocks = PeachText.allMatches("<a[^>]*href=\"[^\"]*/tag/[^\"]*\"[^>]*>([\\s\\S]*?)</a>", in: page).joined(separator: "\n")
        metadata.genre = anchorNames(in: tagBlocks).joined(separator: ", ")
        var released = PeachText.cleanHTMLText(PeachText.firstMatch("<p[^>]*>[^<]*(?:日期|発売)[^<]*</p>\\s*<p[^>]*>([0-9]{4}[-/][0-9]{2}[-/][0-9]{2})", in: page))
        if released.isEmpty { released = PeachText.cleanHTMLText(PeachText.firstMatch("(?:日期|発売)[：:]?\\s*([0-9]{4}[-/][0-9]{2}[-/][0-9]{2})", in: page)) }
        metadata.releaseDate = released.replacingOccurrences(of: "/", with: "-")
        metadata.country = "日本"
        return metadata
    }

    static func freeJavBT(code: String) async throws -> PeachMediaMetadata {
        guard !code.isEmpty else { throw PeachScrapeFailure.miss("FreeJavBT 无法识别这个番号") }
        for variant in queryVariants(code) {
            try Task.checkCancellation()
            guard let search = try? await request(urlString: "https://freejavbt.com/search/\(encodeQuery(variant))", source: .freejavbt, seesaa: true) else { continue }
            var detailURLs: [String] = []
            for href in PeachText.allMatches("<div[^>]*class=\"[^\"]*category-page[^\"]*video-list-item[^\"]*\"[\\s\\S]*?<a[^>]*href=\"([^\"]+)\"", in: search.text) {
                let path = href.components(separatedBy: "?").first ?? href
                let last = (path as NSString).lastPathComponent.removingPercentEncoding ?? (path as NSString).lastPathComponent
                if !last.isEmpty, sameCode(code, last) {
                    let url = absolute(href, base: search.url)
                    if !url.isEmpty && !detailURLs.contains(url) { detailURLs.append(url) }
                }
            }
            for detailURL in detailURLs {
                guard let detail = try? await request(urlString: detailURL, source: .freejavbt, seesaa: true) else { continue }
                let page = detail.text
                var canonical = PeachText.firstMatch("<link[^>]*rel=\"canonical\"[^>]*href=\"([^\"]+)\"", in: page)
                if canonical.isEmpty { canonical = PeachText.firstMatch("<meta[^>]*property=\"og:url\"[^>]*content=\"([^\"]+)\"", in: page) }
                let canonicalPath = (canonical.components(separatedBy: "?").first ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if !canonicalPath.isEmpty {
                    let last = ((canonicalPath as NSString).lastPathComponent as NSString).deletingPathExtension
                    if !sameCode(code, last) { continue }
                }
                let heading = PeachText.cleanHTMLText(PeachText.firstMatch("<h1[^>]*>([\\s\\S]*?)</h1>", in: page))
                let suffixPattern = "\\s*(?:免費AV在線看|免费AV在线看|Watch for free|Смотреть онлайн)\\s*$"
                var title = heading.replacingOccurrences(of: suffixPattern, with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
                title = stripPrefix(title, prefix: code)
                guard !title.isEmpty else { continue }
                var metadata = newMetadata(source: .freejavbt, code: code)
                metadata.title = title
                let actorRaw = PeachText.allMatches("<a[^>]*class=\"[^\"]*actress[^\"]*\"[^>]*>([\\s\\S]*?)</a>", in: page).joined(separator: "\n")
                metadata.actorNames = anchorNames(in: actorRaw)
                let genreRaw = PeachText.allMatches("<div[^>]*class=\"[^\"]*single-video-meta[^\"]*\"[\\s\\S]{0,200}?<a[^>]*class=\"[^\"]*btn-danger[^\"]*\"[^>]*>([\\s\\S]*?)</a>", in: page).joined(separator: "\n")
                metadata.genre = anchorNames(in: genreRaw).joined(separator: ", ")
                for row in PeachText.allMatches("<div[^>]*class=\"[^\"]*single-video-meta[^\"]*\"(?![\\s\\S]*?<a)[\\s\\S]*?</div>", in: page).prefix(16) {
                    if row.contains("<a ") { continue }
                    var value = PeachText.cleanHTMLText(PeachText.firstMatch(">([^<]*:[^<]*)<", in: row))
                    if value.isEmpty { value = PeachText.cleanHTMLText(row) }
                    let date = PeachText.firstMatch("([0-9]{4}-[0-9]{2}-[0-9]{2})", in: value)
                    if !date.isEmpty && metadata.releaseDate.isEmpty { metadata.releaseDate = date; continue }
                    let minutes = PeachText.firstMatch("^\\s*([0-9]+)", in: value)
                    if !minutes.isEmpty && metadata.duration <= 0 { metadata.duration = max(0, (Double(minutes) ?? 0) * 60) }
                }
                metadata.posterURLString = ogImage(in: page, base: detail.url)
                var previews: [String] = []
                for href in PeachText.allMatches("<div[^>]*class=\"[^\"]*preview[^\"]*\"[\\s\\S]*?<a[^>]*class=\"[^\"]*tile-item[^\"]*\"[^>]*href=\"([^\"]+)\"", in: page) {
                    let url = absolute(href, base: detail.url)
                    if !url.isEmpty && !previews.contains(url) && previews.count < 12 { previews.append(url) }
                }
                metadata.artworkURLStrings = previews
                metadata.country = "日本"
                return metadata
            }
        }
        throw PeachScrapeFailure.miss("FreeJavBT 搜索及身份核验完成，没有这个番号")
    }

    static func javArchive(code: String) async throws -> PeachMediaMetadata {
        let digits = fc2Identifier(code)
        guard !digits.isEmpty else { throw PeachScrapeFailure.miss("JavArchive 只收 FC2 番号") }
        let search = try await request(urlString: "https://javarchive.com/search?q=FC2-PPV-\(digits)", source: .javarchive, seesaa: true)
        let boundary = "(?<!\\d)\(digits)(?!\\d)"
        let linkConfiguration = PeachLinkExtractorConfiguration(
            allowPatterns: ["^https://javarchive\\.com/[0-9]+-[^/?#]+\\.html(?:\\?.*)?$"],
            allowDomains: ["javarchive.com"],
            maxLinks: 64
        )
        var links: [String] = []
        for candidate in PeachLinkExtractor.extract(from: search.text, baseURL: search.url, configuration: linkConfiguration) {
            let decoded = candidate.removingPercentEncoding ?? candidate
            if PeachText.firstMatch(boundary, in: decoded) != "" {
                links.append(candidate)
                if links.count >= 4 { break }
            }
        }
        guard !links.isEmpty else { throw PeachScrapeFailure.miss("JavArchive 搜索没有这个番号") }
        for link in links {
            try Task.checkCancellation()
            let detailURL = link
            guard let detail = try? await request(urlString: detailURL, source: .javarchive, seesaa: true) else { continue }
            let page = detail.text
            let heading = PeachText.cleanHTMLText(PeachText.firstMatch("<h1[^>]*>([\\s\\S]*?)</h1>", in: page))
            guard !heading.isEmpty, PeachText.firstMatch(boundary, in: heading) != "" else { continue }
            var metadata = newMetadata(source: .javarchive, code: code)
            var title = heading
            for prefix in ["FC2-PPV-\(digits) ", "FC2-PPV-\(digits)", "FC2-\(digits) ", "FC2-\(digits)"] where title.hasPrefix(prefix) {
                title = String(title.dropFirst(prefix.count)); break
            }
            metadata.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            var covers: [String] = []
            let slots = [
                "<div[^>]*class=\"[^\"]*fisrst_sc[^\"]*\"[^>]*>[\\s\\S]*?<img[^>]*src=\"([^\"]+)\"",
                "<img[^>]*itemprop=\"image\"[^>]*src=\"([^\"]+)\"",
                "<img[^>]*src=\"([^\"]+)\"[^>]*itemprop=\"image\"",
            ]
            for slot in slots {
                for found in PeachText.allMatches(slot, in: page) {
                    let url = absolute(PeachText.decodeHTMLEntities(found), base: detail.url)
                    let lower = url.lowercased()
                    if !url.isEmpty, !lower.hasSuffix("_s.jpg"), !lower.hasSuffix("_s.png"), !covers.contains(url) { covers.append(url) }
                }
            }
            if let first = covers.first {
                metadata.posterURLString = first
                metadata.artworkURLStrings = covers
            }
            let newsBlock = PeachText.firstMatch("<div[^>]*class=\"[^\"]*news[^\"]*\"[^>]*>([\\s\\S]*?)</div>", in: page)
            if !newsBlock.isEmpty {
                let tags = PeachText.firstMatch("(?:标签|タグ)[：:]\\s*([\\s\\S]*?)<br", in: newsBlock)
                if !tags.isEmpty {
                    var genres: [String] = []
                    for tag in tags.components(separatedBy: "｜") {
                        for part in tag.components(separatedBy: "|") {
                            let name = part.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !name.isEmpty && name != "--" && !genres.contains(name) { genres.append(name) }
                        }
                    }
                    metadata.genre = genres.joined(separator: ", ")
                }
                let y = PeachText.firstMatch("(?:日期|日付)[：:]\\s*([0-9]{4})/([0-9]{2})/([0-9]{2})", in: newsBlock, group: 1)
                let m = PeachText.firstMatch("(?:日期|日付)[：:]\\s*([0-9]{4})/([0-9]{2})/([0-9]{2})", in: newsBlock, group: 2)
                let d = PeachText.firstMatch("(?:日期|日付)[：:]\\s*([0-9]{4})/([0-9]{2})/([0-9]{2})", in: newsBlock, group: 3)
                if !y.isEmpty && !m.isEmpty && !d.isEmpty { metadata.releaseDate = "\(y)-\(m)-\(d)" }
                let hours = PeachText.firstMatch("(?:时长|時間)[：:]\\s*([0-9]+):([0-9]{2})", in: newsBlock, group: 1)
                let mins = PeachText.firstMatch("(?:时长|時間)[：:]\\s*([0-9]+):([0-9]{2})", in: newsBlock, group: 2)
                if !hours.isEmpty, !mins.isEmpty { metadata.duration = max(0, Double((Int(hours) ?? 0) + (Int(mins) ?? 0)) * 60) }
            }
            metadata.country = "日本"
            return metadata
        }
        throw PeachScrapeFailure.miss("JavArchive 各条目均未通过身份复核")
    }
}