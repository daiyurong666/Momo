import Foundation
import MOMPlayer

/// 首帧验证通过、即将原样交给播放器的线路。
/// `url` 已经是播放器可直接使用的地址（HLS 时为本地回环 lease），
/// 播放器不能再按另一套候选顺序重新挑源，否则会出现“详情页验证的是 A、播放器打开的是 B”。
struct OnePreparedPlayback: Equatable {
    let url: URL
    let isHLS: Bool
}

/// One 的首帧前进门：按播放器实际优先顺序准备候选地址，
/// 只有真正解出画面后才允许弹出全屏播放器。
enum OnePlaybackPreflight {
    static func firstPlayable(plan: OnePlaybackPlan, preferHLS: Bool) async -> OnePreparedPlayback? {
        let hlsEnabled = OnePlaybackSettings.hlsEnabled
        var candidates: [(url: URL, isHLS: Bool)] = []

        if preferHLS, hlsEnabled, let remote = plan.preferredHLS,
           let leased = await lease(remote, plan: plan) {
            candidates.append((leased, true))
        }
        // 不再只验证前两条 MP4。One 的直链经常 1、2 条失效而第 3 条可用，
        // 旧实现会在详情页直接提示“线路暂未出画面”，用户以为整条内容不能播。
        candidates.append(contentsOf: plan.mp4URLs.map { ($0, false) })
        if hlsEnabled, !preferHLS, let remote = plan.preferredHLS,
           let leased = await lease(remote, plan: plan) {
            candidates.append((leased, true))
        }
        if candidates.isEmpty, let fallback = plan.preferredMP4 ?? plan.preferredHLS {
            candidates.append((fallback, false))
        }

        var seen = Set<String>()
        candidates = candidates.filter { seen.insert($0.url.absoluteString).inserted }

        // 4 路并发探测，先出画面的候选直接胜出；全部失败才回详情页提示。
        var cursor = 0
        while cursor < candidates.count {
            if Task.isCancelled { return nil }
            let batch = Array(candidates[cursor..<min(cursor + 4, candidates.count)])
            let winner: Int? = await withTaskGroup(of: (Int, Bool).self) { group in
                for (offset, candidate) in batch.enumerated() {
                    group.addTask {
                        (offset, await MOMPlaybackPreflight.firstFrame(url: candidate.url, timeout: 6))
                    }
                }
                for await (offset, ok) in group {
                    if ok {
                        group.cancelAll()
                        return offset
                    }
                }
                return nil
            }
            if let winner {
                let candidate = batch[winner]
                return OnePreparedPlayback(url: candidate.url, isHLS: candidate.isHLS)
            }
            cursor += batch.count
        }
        return nil
    }

    private static func lease(_ remote: URL, plan: OnePlaybackPlan) async -> URL? {
        let lease = await Task.detached(priority: .userInitiated) {
            OneHLSProxy.shared.lease(
                for: remote,
                hlsKey: plan.hlsKey,
                bases: plan.hlsURLs,
                variant: remote.lastPathComponent
            )
        }.value
        return lease?.url
    }
}