import Foundation
import SwiftSoup

// MARK: - 自适应选择器自愈（对齐 Scrapling adaptive element tracking / find_similar）

public struct PeachAdaptiveFingerprint: Codable, Equatable, Sendable {
    public let siteKey: String
    public let selector: String
    public let tag: String
    public let id: String
    public let classes: [String]
    public let attributes: [String: String]
    public let text: String
    public let path: String
    public let parentTag: String
    public let parentClasses: [String]
    public let siblingIndex: Int
    public let savedAt: Date

    public init(
        siteKey: String,
        selector: String,
        tag: String,
        id: String,
        classes: [String],
        attributes: [String: String],
        text: String,
        path: String,
        parentTag: String,
        parentClasses: [String],
        siblingIndex: Int,
        savedAt: Date = Date()
    ) {
        self.siteKey = siteKey
        self.selector = selector
        self.tag = tag
        self.id = id
        self.classes = classes
        self.attributes = attributes
        self.text = text
        self.path = path
        self.parentTag = parentTag
        self.parentClasses = parentClasses
        self.siblingIndex = siblingIndex
        self.savedAt = savedAt
    }
}

public struct PeachAdaptiveMatch: Equatable, Sendable {
    public let tag: String
    public let id: String
    public let classes: [String]
    public let text: String
    public let href: String?
    public let src: String?
    public let cssPath: String
    public let score: Double
}

public final class PeachAdaptiveSelectorStore: @unchecked Sendable {
    private let fileURL: URL
    private let lock = PeachLock()
    private var fingerprints: [String: PeachAdaptiveFingerprint] = [:]

    public init(fileURL: URL) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([String: PeachAdaptiveFingerprint].self, from: data) {
            self.fingerprints = decoded
        }
    }

    public func save(_ fingerprint: PeachAdaptiveFingerprint, forKey key: String) {
        lock.lock()
        fingerprints[key] = fingerprint
        let encoded = try? JSONEncoder().encode(fingerprints)
        lock.unlock()
        if let encoded {
            let directory = fileURL.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: directory.path) {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            try? encoded.write(to: fileURL, options: .atomic)
        }
    }

    public func fingerprint(forKey key: String) -> PeachAdaptiveFingerprint? {
        lock.lock()
        defer { lock.unlock() }
        return fingerprints[key]
    }

    public func remove(forKey key: String) {
        lock.lock()
        fingerprints.removeValue(forKey: key)
        let encoded = try? JSONEncoder().encode(fingerprints)
        lock.unlock()
        if let encoded { try? encoded.write(to: fileURL, options: .atomic) }
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return fingerprints.count
    }
}

public enum PeachAdaptiveSelector {
    public static let defaultAttributeKeys = ["href", "src", "data-src", "title", "alt", "content", "itemprop", "rel", "datetime"]
    private static let ignoredTags: Set<String> = ["html", "head", "script", "style", "meta", "link", "base", "title", "noscript", "template"]

    public static func capture(
        in html: String,
        cssSelector: String,
        siteKey: String,
        baseURL: URL? = nil,
        attributeKeys: [String] = defaultAttributeKeys,
        savedAt: Date = Date()
    ) throws -> PeachAdaptiveFingerprint? {
        let document = try SwiftSoup.parse(html, baseURL?.absoluteString ?? "")
        guard let element = try document.select(cssSelector).first() else { return nil }
        return try fingerprint(for: element, selector: cssSelector, siteKey: siteKey, attributeKeys: attributeKeys, savedAt: savedAt)
    }

    public static func fingerprint(
        for element: Element,
        selector: String,
        siteKey: String,
        attributeKeys: [String] = defaultAttributeKeys,
        savedAt: Date = Date()
    ) throws -> PeachAdaptiveFingerprint {
        let tag = element.tagName().lowercased()
        let id = element.id()
        let classes = try sortedClasses(element)
        let attributes = extractAttributes(element, keys: attributeKeys)
        let text = normalizedText(try element.text(), limit: 400)
        let path = try cssPath(for: element)
        let parent = element.parent()
        let parentTag = parent?.tagName().lowercased() ?? ""
        let parentClasses = try parent.map { try sortedClasses($0) } ?? []
        let siblingIndex = try element.elementSiblingIndex()
        return PeachAdaptiveFingerprint(
            siteKey: siteKey,
            selector: selector,
            tag: tag,
            id: id,
            classes: classes,
            attributes: attributes,
            text: text,
            path: path,
            parentTag: parentTag,
            parentClasses: parentClasses,
            siblingIndex: siblingIndex,
            savedAt: savedAt
        )
    }

    public static func relocate(
        in html: String,
        fingerprint: PeachAdaptiveFingerprint,
        threshold: Double = 0.55,
        baseURL: URL? = nil
    ) throws -> PeachAdaptiveMatch? {
        try matches(in: html, fingerprint: fingerprint, threshold: threshold, baseURL: baseURL).first
    }

    public static func findSimilar(
        in html: String,
        fingerprint: PeachAdaptiveFingerprint,
        threshold: Double = 0.55,
        limit: Int = 20,
        baseURL: URL? = nil
    ) throws -> [PeachAdaptiveMatch] {
        Array(try matches(in: html, fingerprint: fingerprint, threshold: threshold, baseURL: baseURL).prefix(max(1, limit)))
    }

    private static func matches(
        in html: String,
        fingerprint: PeachAdaptiveFingerprint,
        threshold: Double,
        baseURL: URL?
    ) throws -> [PeachAdaptiveMatch] {
        let document = try SwiftSoup.parse(html, baseURL?.absoluteString ?? "")
        var scored: [(PeachAdaptiveMatch, Double)] = []
        for element in try document.getAllElements() {
            let tag = element.tagName().lowercased()
            if ignoredTags.contains(tag) { continue }
            let score = similarity(fingerprint, element: element)
            guard score >= threshold else { continue }
            let path = try cssPath(for: element)
            let href = try nonEmptyAbsUrl(element, attribute: "href")
            let src = try nonEmptyAbsUrl(element, attribute: "src") ?? nonEmptyAbsUrl(element, attribute: "data-src")
            let match = PeachAdaptiveMatch(
                tag: tag,
                id: element.id(),
                classes: try sortedClasses(element),
                text: normalizedText(try element.text(), limit: 2000),
                href: href,
                src: src,
                cssPath: path,
                score: score
            )
            scored.append((match, score))
        }
        return scored.sorted { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
            return lhs.0.cssPath < rhs.0.cssPath
        }.map(\.0)
    }

    public static func similarity(_ fingerprint: PeachAdaptiveFingerprint, element: Element) -> Double {
        let tag = element.tagName().lowercased()
        var earned = 0.0
        var total = 0.0

        total += 0.20
        if tag == fingerprint.tag { earned += 0.20 }

        let id = element.id()
        if !fingerprint.id.isEmpty {
            total += 0.14
            if id == fingerprint.id { earned += 0.14 }
        }

        let classes = (try? sortedClasses(element)) ?? []
        if !fingerprint.classes.isEmpty || !classes.isEmpty {
            total += 0.16
            earned += 0.16 * jaccard(Set(fingerprint.classes), Set(classes))
        }

        let attributes = extractAttributes(element, keys: defaultAttributeKeys + Array(fingerprint.attributes.keys))
        if !fingerprint.attributes.isEmpty {
            total += 0.14
            let expected = Set(fingerprint.attributes.map { "\($0.key)=\($0.value)" })
            let actual = Set(attributes.map { "\($0.key)=\($0.value)" })
            earned += 0.14 * jaccard(expected, actual)
        }

        let text = normalizedText((try? element.text()) ?? "", limit: 400)
        if !fingerprint.text.isEmpty {
            total += 0.20
            earned += 0.20 * textSimilarity(fingerprint.text, text)
        }

        let path = (try? cssPath(for: element)) ?? ""
        if !fingerprint.path.isEmpty {
            total += 0.09
            earned += 0.09 * pathSimilarity(fingerprint.path, path)
        }

        let parent = element.parent()
        let parentTag = parent?.tagName().lowercased() ?? ""
        let parentClasses = (try? parent.map { try sortedClasses($0) }) ?? []
        if !fingerprint.parentTag.isEmpty || !fingerprint.parentClasses.isEmpty {
            total += 0.07
            var parentScore = 0.0
            if parentTag == fingerprint.parentTag { parentScore += 0.5 }
            if !fingerprint.parentClasses.isEmpty || !parentClasses.isEmpty {
                parentScore += 0.5 * jaccard(Set(fingerprint.parentClasses), Set(parentClasses))
            }
            earned += 0.07 * parentScore
        }

        let siblingIndex = (try? element.elementSiblingIndex()) ?? -1
        if total > 0 {
            earned += 0.03 * (siblingIndex == fingerprint.siblingIndex ? 1.0 : 0.0)
            total += 0.03
        }
        return total > 0 ? earned / total : 0
    }

    public static func cssPath(for element: Element) throws -> String {
        var parts: [String] = []
        var current: Element? = element
        var guardCount = 0
        while let node = current, guardCount < 64 {
            guardCount += 1
            let tag = node.tagName().lowercased()
            if tag == "[document]" || tag == "#root" { break }
            let parent = node.parent()
            var indexAmongSameTag = 0
            if let parent {
                for sibling in parent.children() where sibling.tagName().lowercased() == tag {
                    indexAmongSameTag += 1
                    if sibling === node { break }
                }
            }
            parts.append("\(tag):nth-of-type(\(max(1, indexAmongSameTag)))")
            if tag == "html" { break }
            current = parent
        }
        return parts.reversed().joined(separator: " > ")
    }

    private static func sortedClasses(_ element: Element) throws -> [String] {
        try element.classNames().map { $0.lowercased() }.sorted()
    }

    private static func extractAttributes(_ element: Element, keys: [String]) -> [String: String] {
        let keySet = Set(keys.map { $0.lowercased() })
        var result: [String: String] = [:]
        guard let attributes = element.getAttributes() else { return result }
        for attribute in attributes.asList() {
            let key = attribute.getKey().lowercased()
            guard keySet.contains(key) || key.hasPrefix("data-") else { continue }
            let value = attribute.getValue().trimmingCharacters(in: .whitespacesAndNewlines)
            if value.isEmpty || value.count > 300 { continue }
            result[key] = value
        }
        return result
    }

    private static func nonEmptyAbsUrl(_ element: Element, attribute: String) throws -> String? {
        let raw = try element.attr(attribute).trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { return nil }
        let absolute = try element.absUrl(attribute).trimmingCharacters(in: .whitespacesAndNewlines)
        return absolute.isEmpty ? raw : absolute
    }

    private static func normalizedText(_ raw: String, limit: Int) -> String {
        let collapsed = raw.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return String(collapsed.prefix(limit))
    }

    private static func jaccard(_ a: Set<String>, _ b: Set<String>) -> Double {
        if a.isEmpty && b.isEmpty { return 1 }
        let union = a.union(b)
        guard !union.isEmpty else { return 0 }
        return Double(a.intersection(b).count) / Double(union.count)
    }

    private static func textSimilarity(_ a: String, _ b: String) -> Double {
        if a == b { return 1 }
        if a.isEmpty || b.isEmpty { return 0 }
        if a.contains(b) || b.contains(a) {
            let small = Double(min(a.count, b.count))
            let large = Double(max(a.count, b.count))
            return max(0.78, small / max(1, large))
        }
        let setA = ngrams(a, size: 2)
        let setB = ngrams(b, size: 2)
        let bigram = jaccard(setA, setB)
        let setA3 = ngrams(a, size: 3)
        let setB3 = ngrams(b, size: 3)
        let trigram = jaccard(setA3, setB3)
        return max(bigram, trigram)
    }

    private static func ngrams(_ text: String, size: Int) -> Set<String> {
        let chars = Array(text)
        guard chars.count >= size else { return [text] }
        var result = Set<String>()
        for index in 0...(chars.count - size) {
            result.insert(String(chars[index..<(index + size)]))
        }
        return result
    }

    private static func pathSimilarity(_ a: String, _ b: String) -> Double {
        let partsA = a.split(separator: ">").map { $0.trimmingCharacters(in: .whitespaces) }
        let partsB = b.split(separator: ">").map { $0.trimmingCharacters(in: .whitespaces) }
        guard !partsA.isEmpty, !partsB.isEmpty else { return 0 }
        var common = 0
        for (left, right) in zip(partsA, partsB) {
            if left == right { common += 1 } else { break }
        }
        let denom = Double(max(partsA.count, partsB.count))
        let prefixScore = Double(common) / max(1, denom)
        let siblingScore = partsA.last == partsB.last ? 1.0 : prefixScore
        return max(prefixScore, siblingScore * 0.9)
    }
}