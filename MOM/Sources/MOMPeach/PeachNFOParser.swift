import Foundation

/// NFO 解析器（对齐 5.1 Peach115MetadataReader：裸 & 转义保留 CDATA、uniqueid 优先、actor/fanart/set 字段）。
public final class PeachNFOParser: NSObject, XMLParserDelegate {
    private var stack: [String] = []
    private var text = ""
    private var attributes: [String: String] = [:]
    private var actorName = ""
    private var actorThumb = ""
    private var inFanart = false
    private var inActor = false

    private var title = ""
    private var originalTitle = ""
    private var year = ""
    private var plot = ""
    private var rating = ""
    private var country = ""
    private var studio = ""
    private var series = ""
    private var director = ""
    private var releaseDate = ""
    private var durationSeconds: Double = 0
    private var genreParts: [String] = []
    private var tagParts: [String] = []
    private var posterURL = ""
    private var artwork: [String] = []
    private var actorNames: [String] = []
    private var actorAvatars: [String: String] = [:]
    private var uniqueIDs: [(type: String, value: String)] = []
    private var numValue = ""
    private var idValue = ""

    private override init() { super.init() }

    public static func parse(data: Data, fallbackCode: String = "") throws -> PeachMediaMetadata {
        let parser = PeachNFOParser()
        let xmlParser = XMLParser(data: data)
        xmlParser.delegate = parser
        xmlParser.shouldResolveExternalEntities = false
        guard xmlParser.parse() else {
            let reason = xmlParser.parserError?.localizedDescription ?? "NFO 解析失败"
            throw PeachError.message(reason)
        }
        return parser.build(fallbackCode: fallbackCode)
    }

    public static func parse(xml: String, fallbackCode: String = "") throws -> PeachMediaMetadata {
        guard let data = xml.data(using: .utf8) else { throw PeachError.message("NFO 文本编码失败") }
        return try parse(data: data, fallbackCode: fallbackCode)
    }

    /// 将 XML 正文中未转义的裸 & 转为 &amp;，保留已存在实体与 CDATA 原样。
    public static func escapeBareAmpersands(_ xml: String) -> String {
        var result = ""
        var index = xml.startIndex
        while index < xml.endIndex {
            if xml[index...].hasPrefix("<![CDATA[") {
                if let end = xml.range(of: "]]>", range: index..<xml.endIndex) {
                    result += xml[index..<end.upperBound]
                    index = end.upperBound
                    continue
                }
            }
            if xml[index] == "&" {
                let tail = xml[index...]
                let pattern = "^&(amp|lt|gt|quot|apos|#[0-9]+|#x[0-9A-Fa-f]+);"
                if tail.range(of: pattern, options: .regularExpression) != nil {
                    result.append("&")
                } else {
                    result += "&amp;"
                }
            } else {
                result.append(xml[index])
            }
            index = xml.index(after: index)
        }
        return result
    }

    public func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let name = elementName.lowercased()
        stack.append(name)
        text = ""
        attributes = attributeDict
        if name == "actor" {
            inActor = true
            actorName = ""
            actorThumb = ""
        }
        if name == "fanart" { inFanart = true }
    }

    public func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    public func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let value = String(data: CDATABlock, encoding: .utf8) { text += value }
    }

    public func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let name = elementName.lowercased()
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parent = stack.count >= 2 ? stack[stack.count - 2] : ""
        let inFanartNow = inFanart || stack.contains("fanart")
        switch name {
        case "title":
            if parent == "movie" || parent.isEmpty { if title.isEmpty { title = value } }
        case "originaltitle", "sorttitle":
            if name == "originaltitle" && originalTitle.isEmpty { originalTitle = value }
        case "year":
            if year.isEmpty { year = value }
        case "plot", "outline":
            if plot.isEmpty || name == "plot" { plot = value }
        case "rating":
            if rating.isEmpty { rating = value }
        case "country":
            if country.isEmpty { country = value }
        case "studio", "maker", "publisher":
            if studio.isEmpty { studio = value }
        case "set":
            break
        case "name":
            if parent == "actor" {
                actorName = value
            } else if parent == "set" {
                if series.isEmpty { series = value }
            }
        case "director":
            if director.isEmpty { director = value }
        case "premiered", "releasedate", "aired":
            if releaseDate.isEmpty { releaseDate = value }
        case "runtime":
            if durationSeconds == 0, let minutes = Double(value) { durationSeconds = minutes * 60 }
        case "genre":
            if !value.isEmpty { genreParts.append(value) }
        case "tag":
            if !value.isEmpty && !tagParts.contains(value) { tagParts.append(value) }
        case "thumb":
            if inActor || stack.contains("actor") {
                actorThumb = value
            } else if inFanartNow {
                if !value.isEmpty && !artwork.contains(value) { artwork.append(value) }
            } else if posterURL.isEmpty {
                posterURL = value
            }
        case "poster", "cover":
            if posterURL.isEmpty && !value.isEmpty { posterURL = value }
        case "fanart":
            inFanart = false
        case "actor":
            let cleanName = value.isEmpty ? actorName : value
            if !cleanName.isEmpty {
                actorNames.append(cleanName)
                if !actorThumb.isEmpty { actorAvatars[cleanName] = actorThumb }
            }
            inActor = false
            actorName = ""
            actorThumb = ""
        case "uniqueid":
            if !value.isEmpty {
                let type = (attributes["type"] ?? attributes["Type"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                uniqueIDs.append((type, value))
            }
        case "num":
            if numValue.isEmpty { numValue = value }
        case "id":
            if idValue.isEmpty { idValue = value }
        default:
            break
        }
        if !stack.isEmpty { stack.removeLast() }
        text = ""
        attributes = [:]
    }

    private func build(fallbackCode: String) -> PeachMediaMetadata {
        let preferredTypes: Set<String> = ["num", "jav", "javid", "javboss", "dvdid"]
        var code = ""
        if let preferred = uniqueIDs.first(where: { preferredTypes.contains($0.type.lowercased()) }) {
            code = preferred.value
        } else if let first = uniqueIDs.first {
            code = first.value
        } else if !numValue.isEmpty {
            code = numValue
        } else if !idValue.isEmpty && idValue.range(of: "^tt[0-9]+$", options: [.regularExpression, .caseInsensitive]) == nil {
            code = idValue
        }
        if code.isEmpty { code = fallbackCode }
        let normalizedCode = PeachFilenameCodeRules.normalizedForComparison(code)
        let cleanActors = PeachPerformerRules.sanitizedNames(actorNames)
        var filteredAvatars: [String: String] = [:]
        for actor in cleanActors {
            if let avatar = actorAvatars.first(where: { $0.key.caseInsensitiveCompare(actor) == .orderedSame })?.value, !avatar.isEmpty {
                filteredAvatars[actor] = avatar
            }
        }
        return PeachMediaMetadata(
            normalizedTitle: title,
            normalizedNumber: normalizedCode,
            title: title,
            year: year,
            plot: plot,
            rating: rating,
            genre: genreParts.joined(separator: ", "),
            releaseDate: releaseDate,
            contentRating: "18+",
            posterURLString: posterURL,
            localPosterURLString: "",
            country: country,
            duration: durationSeconds,
            artworkURLStrings: artwork,
            actorNames: cleanActors,
            actorAvatarURLStrings: filteredAvatars,
            avatarURLString: cleanActors.first.flatMap { filteredAvatars[$0] } ?? "",
            studio: studio,
            series: series,
            originalTitle: originalTitle,
            director: director,
            tags: tagParts,
            sourceName: "localNFO",
            adultVerified: true,
            ageKnown: true,
            minimumPerformerAge: 18,
            confidence: normalizedCode.isEmpty ? 0.8 : 1.0
        )
    }
}