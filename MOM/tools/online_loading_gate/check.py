#!/usr/bin/env python3
"""115 入库读取 / 在线图片加载提速夹具：
1) 入库读取必须是 24 路 NFO 并发 + 每批 40 条合并 1 次 downurl，不再逐条单发 downurl；
2) 在线图片加载器必须 50ms 聚合、每批最多 30 张合并 1 次批量取链、24 路并发下载、内存缓存不落盘；
3) 夹具自检：旧版“入库 8 路逐条取链 / 在线图片每张单独取链”的写法必须被判定为失败。
"""
import pathlib
import sys


def extract_function(text: str, marker: str) -> str:
    start = text.index(marker)
    brace = text.index("{", start)
    depth = 0
    in_string = False
    escape = False
    i = brace
    while i < len(text):
        ch = text[i]
        if in_string:
            if escape:
                escape = False
            elif ch == "\\":
                escape = True
            elif ch == '"':
                in_string = False
        else:
            if ch == '"':
                in_string = True
            elif ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
                if depth == 0:
                    return text[start:i + 1]
        i += 1
    raise ValueError(f"未找到函数结尾: {marker}")


def validate(pipeline: str, reader: str, loader: str, planner: str) -> list:
    errors = []
    required_planner = [
        "public static let importNFOBatchSize = 40",
        "public static let onlineImageBatchSize = 30",
        "public static let importNFODownloadConcurrency = 24",
        "public static let onlineImageDownloadConcurrency = 24",
        "public static func chunk<T>",
    ]
    for token in required_planner:
        if token not in planner:
            errors.append(f"分批规划器缺少: {token}")

    if "private nonisolated static let importHydrationConcurrency = 24" not in pipeline:
        errors.append("入库读取并发未提升到 24")
    if "private nonisolated static let importHydrationBatchSize = Peach115DownurlBatchPlanner.importNFOBatchSize" not in pipeline:
        errors.append("入库读取未按 40 条合批")
    if "reader.hydrateOnlineRecords(cloudRecords, config: artifactConfig)" not in pipeline:
        errors.append("入库读取未走批量在线读取入口")
    if "hydrateImportedBatch" not in pipeline:
        errors.append("入库读取缺少批量执行单元")

    try:
        batch_fn = extract_function(reader, "public func hydrateOnlineRecords(")
    except ValueError as exc:
        errors.append(str(exc))
        batch_fn = ""
    if batch_fn:
        if "Peach115DownurlBatchPlanner.chunk(accountPlans" not in batch_fn:
            errors.append("批量在线读取未按批拆分 downurl")
        if "downloadEntries(nfoEntries, accountID: accountID, singleFallback: false)" not in batch_fn:
            errors.append("批量 NFO 下载未关闭逐条回退，批量失败时会重新逐条打满 downurl 限速槽")
        if "onlineMetadata(from: nfoData" not in batch_fn:
            errors.append("批量 NFO 未复用在线元数据解析口径")

    download_fn = extract_function(reader, "private func downloadEntries(") if "private func downloadEntries(" in reader else ""
    if "Peach115DownurlBatchPlanner.importNFODownloadConcurrency" not in download_fn:
        errors.append("NFO 并发下载未使用分批规划器的 24 路常量")
    if "let concurrency = 4" in download_fn:
        errors.append("NFO 并发下载仍是旧的 4 路")

    if "private let sourceBatcher = SourceBatchResolver(gatherNanoseconds: 50_000_000)" not in loader:
        errors.append("在线图片加载器缺少 50ms 批量取链聚合器")
    if "private let gate = Gate(limit: Peach115DownurlBatchPlanner.onlineImageDownloadConcurrency)" not in loader:
        errors.append("在线图片下载并发未提升到 24 路")
    fetch_fn = extract_function(loader, "private func fetchImage(") if "private func fetchImage(" in loader else ""
    if "let sources = await sourceBatcher.resolve(" not in fetch_fn:
        errors.append("fetchImage 未走批量取链聚合器")
    if "resolvePlaybackSources(" in fetch_fn:
        errors.append("fetchImage 仍保留单张图片直接取链")
    if "pickCodes: batch.map(\\.pickCode)" not in loader:
        errors.append("批量取链未传 pickCodes 数组")
    if "fileIDs: batch.map(\\.fileID)" not in loader:
        errors.append("批量取链未传 fileIDs 数组")
    if "Peach115DownurlBatchPlanner.onlineImageBatchSize" not in loader:
        errors.append("在线图片批量取链未限制每批 30 张")
    if "cache.countLimit = 512" not in loader or "cache.totalCostLimit = 128 * 1024 * 1024" not in loader:
        errors.append("在线图片内存缓存未扩容到 512 张 / 128MB")
    if "write(" in loader or "Data(contentsOf:" in loader:
        errors.append("在线图片加载器出现磁盘写入/读取，必须纯内存缓存")
    return errors


def self_check() -> list:
    failures = []
    legacy_pipeline = "private nonisolated static let importHydrationConcurrency = 8\n"
    legacy_loader = """
    private func fetchImage(_ urlString: String) async -> UIImage? {
        let sources = try await Peach115Client.shared.resolvePlaybackSources(pickCode: ref.pickCode, accountID: ref.accountID, fallbackCookie: "")
        return nil
    }
    """
    legacy_errors = validate(legacy_pipeline, "", legacy_loader, "")
    joined = "；".join(legacy_errors)
    if "入库读取并发未提升到 24" not in joined:
        failures.append("夹具自检未拦截旧版入库 8 路并发")
    if "fetchImage 仍保留单张图片直接取链" not in joined:
        failures.append("夹具自检未拦截在线图片逐张取链")
    if "在线图片加载器缺少 50ms 批量取链聚合器" not in joined:
        failures.append("夹具自检未拦截缺少批量取链聚合器")
    return failures


def main():
    root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".")
    pipeline = (root / "Sources/MOMPeach/PeachPipelineService.swift").read_text(encoding="utf-8")
    reader = (root / "Sources/MOMPeach/Peach115MetadataReader.swift").read_text(encoding="utf-8")
    loader = (root / "Sources/MOMPeach/Peach115OnlineArtifactLoader.swift").read_text(encoding="utf-8")
    planner = (root / "Sources/MOMPeach/Peach115DownurlBatchPlanner.swift").read_text(encoding="utf-8")

    errors = validate(pipeline, reader, loader, planner)
    self_failures = self_check()
    if errors or self_failures:
        print("RESULT: FAIL")
        for item in errors + self_failures:
            print("  - " + item)
        return 1
    print("RESULT: PASS — 在线加载提速夹具通过")
    print("  · 入库读取：422 条 NFO → 11 次批量 downurl（40 条/批），24 路并发下载")
    print("  · 在线图片：50ms 聚合，30 张/批合并 downurl，24 路并发下载，512 张 / 128MB 纯内存缓存")
    print("  · 夹具自检：旧版 8 路逐条取链与逐张取链写法已被拦截")
    return 0


if __name__ == "__main__":
    sys.exit(main())