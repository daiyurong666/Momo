import Foundation

let codes = [
    "FNS-124",
    "FNS-092",
    "JUY-745",
    "IPTD-998",
    "EKW-018",
    "IPZ-441",
    "VENX-019",
    "NSSTH-004",
    "MIAA-140",
    "KTB-096",
    "ABW-092",
    "START-271",
    "MIDV-390",
    "SONE-139",
    "JUL-698",
    "ABP-836",
    "SONE-708",
    "EBWH-134",
    "XVSR-864",
    "JUL-120"
]

struct Outcome: Sendable {
    let index: Int
    let code: String
    let ok: Bool
    let detail: String
}

@main
struct SubtitleSim {
    static func main() async {
        let started = Date()
        let outcomes = await withTaskGroup(of: Outcome.self, returning: [Outcome].self) { group in
            var iterator = codes.enumerated().makeIterator()
            let limit = 4
            for _ in 0..<limit {
                guard let (index, code) = iterator.next() else { break }
                group.addTask { await run(index: index, code: code) }
            }
            var results: [Outcome] = []
            while let outcome = await group.next() {
                results.append(outcome)
                if let (index, code) = iterator.next() {
                    group.addTask { await run(index: index, code: code) }
                }
            }
            return results
        }
        let sorted = outcomes.sorted { $0.index < $1.index }
        for outcome in sorted {
            let mark = outcome.ok ? "PASS" : "FAIL"
            print("SUBTITLE_TEST[\(outcome.index + 1)/\(codes.count)] \(mark) \(outcome.code) \(outcome.detail)")
        }
        let passed = sorted.filter { $0.ok }.count
        let elapsed = String(format: "%.1f", Date().timeIntervalSince(started))
        print("SUBTITLE_SUMMARY total=\(codes.count) passed=\(passed) failed=\(codes.count - passed) elapsed=\(elapsed)s")
        if passed != codes.count { exit(1) }
    }

    static func run(index: Int, code: String) async -> Outcome {
        let service = MOMSubtitleService.shared
        let extracted = MOMSubtitleService.extractCode(from: code) ?? "-"
        let candidates = await service.search(code: code, title: code)
        let chinese = candidates.filter { $0.languagePriority >= 3 }
        let unlabeled = candidates.filter { $0.languagePriority < 3 }
        guard !chinese.isEmpty || !unlabeled.isEmpty else {
            let langs = candidates.prefix(3).map { "\($0.sourceName)/\($0.language)" }.joined(separator: ",")
            return Outcome(index: index, code: code, ok: false, detail: "extracted=\(extracted) candidates=\(candidates.count) chinese=0 langs=[\(langs)]")
        }
        var lastError: String = ""
        for candidate in chinese + unlabeled {
            do {
                let text = try await service.download(candidate)
                if candidate.languagePriority < 3, !MOMSubtitleService.containsChineseText(text) { continue }
                let upper = text.uppercased()
                let hasCue = text.contains("-->") || upper.contains("[EVENTS]") || upper.contains("DIALOGUE")
                let ok = text.count >= 32 && hasCue
                if ok {
                    return Outcome(index: index, code: code, ok: true, detail: "extracted=\(extracted) candidates=\(candidates.count) auto=\(candidate.sourceName)/\(candidate.language) file=\(candidate.fileName) chars=\(text.count) cue=true")
                }
                lastError = "invalid subtitle content"
            } catch {
                lastError = error.localizedDescription
            }
        }
        return Outcome(index: index, code: code, ok: false, detail: "extracted=\(extracted) candidates=\(candidates.count) chinese=\(chinese.count) unlabeled=\(unlabeled.count) triedAll=true lastError=\(lastError)")
    }
}
