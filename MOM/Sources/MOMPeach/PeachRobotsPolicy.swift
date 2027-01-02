import Foundation

// MARK: - robots.txt 解析与策略（对齐 Scrapling RobotsTxtManager + RFC 9309 最长匹配 / 动态 UA）

public struct PeachRobotsRule: Equatable, Sendable {
    public let allow: Bool
    public let pattern: String

    public init(allow: Bool, pattern: String) {
        self.allow = allow
        self.pattern = pattern
    }

    public func matches(pathAndQuery: String) -> Bool {
        guard !pattern.isEmpty else { return false }
        let anchoredEnd = pattern.hasSuffix("$")
        let body = anchoredEnd ? String(pattern.dropLast()) : pattern
        let escaped = NSRegularExpression.escapedPattern(for: body)
            .replacingOccurrences(of: "\\*", with: ".*")
        let expression = "^" + escaped + (anchoredEnd ? "$" : "")
        guard let regex = try? NSRegularExpression(pattern: expression) else { return false }
        let range = NSRange(location: 0, length: (pathAndQuery as NSString).length)
        return regex.firstMatch(in: pathAndQuery, range: range) != nil
    }
}

public struct PeachRobotsRequestRate: Equatable, Sendable {
    public let requests: Int
    public let seconds: TimeInterval

    public init(requests: Int, seconds: TimeInterval) {
        self.requests = max(1, requests)
        self.seconds = max(0.001, seconds)
    }

    public var minimumInterval: TimeInterval {
        seconds / Double(requests)
    }
}

public struct PeachRobotsTxtSection: Equatable, Sendable {
    public let agents: [String]
    public let rules: [PeachRobotsRule]
    public let crawlDelay: TimeInterval?
    public let requestRate: PeachRobotsRequestRate?

    public init(agents: [String], rules: [PeachRobotsRule], crawlDelay: TimeInterval? = nil, requestRate: PeachRobotsRequestRate? = nil) {
        self.agents = agents
        self.rules = rules
        self.crawlDelay = crawlDelay
        self.requestRate = requestRate
    }
}

public struct PeachRobotsTxt: Equatable, Sendable {
    public let rules: [PeachRobotsRule]
    public let crawlDelay: TimeInterval?
    public let requestRate: PeachRobotsRequestRate?
    public let sections: [PeachRobotsTxtSection]

    public init(
        rules: [PeachRobotsRule],
        crawlDelay: TimeInterval? = nil,
        requestRate: PeachRobotsRequestRate? = nil,
        sections: [PeachRobotsTxtSection] = []
    ) {
        self.rules = rules
        self.crawlDelay = crawlDelay
        self.requestRate = requestRate
        self.sections = sections
    }

    public static let allowAll = PeachRobotsTxt(rules: [])
    public static let disallowAll = PeachRobotsTxt(rules: [PeachRobotsRule(allow: false, pattern: "/")])

    public static func parse(_ raw: String) -> PeachRobotsTxt {
        var text = raw
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        var groups: [PeachRobotsTxtSection] = []
        var agents: [String] = []
        var rules: [PeachRobotsRule] = []
        var crawlDelay: TimeInterval?
        var requestRate: PeachRobotsRequestRate?
        var seenDirectiveInGroup = false
        var lastLineWasUserAgent = false

        func flushGroup() {
            guard !agents.isEmpty else { return }
            groups.append(PeachRobotsTxtSection(agents: agents, rules: rules, crawlDelay: crawlDelay, requestRate: requestRate))
            agents = []
            rules = []
            crawlDelay = nil
            requestRate = nil
            seenDirectiveInGroup = false
            lastLineWasUserAgent = false
        }

        for rawLine in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let withoutComment: Substring
            if let hash = rawLine.firstIndex(of: "#") {
                withoutComment = rawLine[..<hash]
            } else {
                withoutComment = rawLine
            }
            let line = withoutComment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)

            switch key {
            case "user-agent":
                if seenDirectiveInGroup || (!agents.isEmpty && !lastLineWasUserAgent) {
                    flushGroup()
                }
                let token = value.lowercased()
                if !token.isEmpty { agents.append(token) }
                lastLineWasUserAgent = true
            case "disallow", "allow":
                guard !agents.isEmpty else { continue }
                seenDirectiveInGroup = true
                lastLineWasUserAgent = false
                if value.isEmpty { continue }
                rules.append(PeachRobotsRule(allow: key == "allow", pattern: value))
            case "crawl-delay":
                guard !agents.isEmpty else { continue }
                seenDirectiveInGroup = true
                lastLineWasUserAgent = false
                if let seconds = TimeInterval(value), seconds.isFinite, seconds >= 0 {
                    crawlDelay = max(crawlDelay ?? 0, seconds)
                }
            case "request-rate":
                guard !agents.isEmpty else { continue }
                seenDirectiveInGroup = true
                lastLineWasUserAgent = false
                let pieces = value.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }
                if pieces.count == 2, let count = Int(pieces[0]), let seconds = TimeInterval(pieces[1]), count > 0, seconds > 0 {
                    requestRate = PeachRobotsRequestRate(requests: count, seconds: seconds)
                }
            default:
                if key == "sitemap" { continue }
                lastLineWasUserAgent = false
            }
        }
        flushGroup()

        let specific = groups.filter { section in
            section.agents.contains { agent in
                let product = agent.split(separator: "/").first.map(String.init) ?? agent
                return product == "mom" || product == "peach"
            }
        }
        let wildcardGroups = groups.filter { $0.agents.contains("*") }
        let matching = specific.isEmpty ? wildcardGroups : specific
        return merged(sections: matching, rawSections: groups)
    }

    private static func merged(sections: [PeachRobotsTxtSection], rawSections: [PeachRobotsTxtSection]) -> PeachRobotsTxt {
        let mergedRules = sections.flatMap(\.rules)
        let delays = sections.compactMap(\.crawlDelay)
        let rates = sections.compactMap(\.requestRate)
        return PeachRobotsTxt(
            rules: mergedRules,
            crawlDelay: delays.max(),
            requestRate: rates.max { $0.minimumInterval < $1.minimumInterval },
            sections: rawSections
        )
    }

    /// 根据请求实际 User-Agent 动态选择匹配分组；无 sections 时退回预合并规则。
    public func resolved(forUserAgent userAgent: String) -> PeachRobotsTxt {
        guard !sections.isEmpty else { return self }
        let uaLower = userAgent.lowercased()
        let tokens = uaLower.split(whereSeparator: { $0 == " " || $0 == "/" || $0 == ";" || $0 == "(" || $0 == ")" }).map(String.init)
        var bestScore = 0
        var matched: [PeachRobotsTxtSection] = []
        for section in sections {
            var sectionScore = 0
            for agent in section.agents {
                if agent == "*" { continue }
                let product = agent.split(separator: "/").first.map(String.init) ?? agent
                if product.isEmpty { continue }
                if tokens.contains(where: { $0 == product || $0.hasPrefix(product) }) || uaLower.contains(product) {
                    sectionScore = max(sectionScore, product.count)
                }
            }
            if sectionScore > bestScore {
                bestScore = sectionScore
                matched = [section]
            } else if sectionScore > 0 && sectionScore == bestScore {
                matched.append(section)
            }
        }
        if matched.isEmpty {
            matched = sections.filter { $0.agents.contains("*") }
        }
        return Self.merged(sections: matched, rawSections: sections)
    }

    public func allows(_ url: URL, userAgent: String = "*") -> Bool {
        let policy = userAgent == "*" ? self : resolved(forUserAgent: userAgent)
        let path = url.path.isEmpty ? "/" : url.path
        var pathAndQuery = path
        if let query = url.query, !query.isEmpty { pathAndQuery += "?" + query }
        var best: PeachRobotsRule?
        for rule in policy.rules where rule.matches(pathAndQuery: pathAndQuery) {
            if let current = best {
                if rule.pattern.count > current.pattern.count {
                    best = rule
                } else if rule.pattern.count == current.pattern.count && rule.allow && !current.allow {
                    best = rule
                }
            } else {
                best = rule
            }
        }
        return best?.allow ?? true
    }

    public func allows(urlString: String, userAgent: String = "*") -> Bool {
        guard let url = URL(string: urlString) else { return false }
        return allows(url, userAgent: userAgent)
    }

    public func effectiveCrawlDelay(userAgent: String = "*") -> TimeInterval {
        let policy = userAgent == "*" ? self : resolved(forUserAgent: userAgent)
        let delay = policy.crawlDelay ?? 0
        let rateDelay = policy.requestRate?.minimumInterval ?? 0
        return max(delay, rateDelay)
    }
}

// MARK: - Crawl-delay 槽位门（与 PeachDomainThrottle 独立；仅当 robots 延迟更大时启用）

public final class PeachCrawlDelayGate: @unchecked Sendable {
    private let lock = PeachLock()
    private var nextAllowedAt: [String: TimeInterval] = [:]

    public init() {}

    private func normalize(_ host: String) -> String {
        var value = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while value.hasSuffix(".") { value.removeLast() }
        return value.isEmpty ? "_" : value
    }

    @discardableResult
    public func reserve(host: String, delay: TimeInterval, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval {
        guard delay > 0, delay.isFinite else { return 0 }
        let key = normalize(host)
        lock.lock()
        defer { lock.unlock() }
        let next = nextAllowedAt[key] ?? 0
        let wait = max(0, next - now)
        let base = max(now, next)
        nextAllowedAt[key] = base + delay
        return wait
    }

    public func waitIfNeeded(host: String, delay: TimeInterval) async throws {
        guard delay > 0, delay.isFinite else { return }
        let wait = reserve(host: host, delay: delay)
        guard wait > 0 else { return }
        let nanos = UInt64(min(wait * 1_000_000_000, Double(UInt64.max / 2)))
        do {
            try await Task.sleep(nanoseconds: nanos)
        } catch is CancellationError {
            throw PeachError.cancelled
        }
        if Task.isCancelled { throw PeachError.cancelled }
    }

    public func reset(host: String) {
        let key = normalize(host)
        lock.lock()
        nextAllowedAt.removeValue(forKey: key)
        lock.unlock()
    }

    public func resetAll() {
        lock.lock()
        nextAllowedAt.removeAll()
        lock.unlock()
    }
}