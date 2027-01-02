import Foundation

// 夹具：复刻 PeachPipelineService 刮削工作池的 AsyncStream + 非结构化 worker 取消形态。
// 目标：父任务取消后 onCancel 只 finish 流，UI 侧在毫秒级返回，不等待慢 worker，不触碰 TaskGroup。
@main
struct CancelGuardFixture {
    static func main() async {
        let (stream, continuation) = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingNewest(4))
        let start = Date()
        let workers: [Task<Void, Never>] = (0..<4).map { index in
            Task.detached(priority: .utility) {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                continuation.yield(index)
            }
        }
        let parent = Task {
            await withTaskCancellationHandler(operation: {
                for await _ in stream {
                    if Task.isCancelled { break }
                }
            }, onCancel: {
                // 只结束流，不操作任何 TaskGroup（真实流水线同一写法）。
                continuation.finish()
            })
            workers.forEach { $0.cancel() }
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        parent.cancel()
        await parent.value
        let elapsedMs = Date().timeIntervalSince(start) * 1000
        let passed = elapsedMs < 500
        print(String(format: "[%@] 取消立即返回：%.1f ms（阈值 500 ms，慢 worker 3 s）", passed ? "PASS" : "FAIL", elapsedMs))
        exit(passed ? 0 : 1)
    }
}
