#!/usr/bin/env python3
"""MOM-Cloud 接入门禁夹具：检查开关默认关闭、云/本机路径隔离与关键接口接线。"""
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[2]
ERRORS = []

def read(rel):
    p = ROOT / rel
    if not p.exists():
        ERRORS.append(f"缺少文件 {rel}")
        return ""
    return p.read_text(encoding="utf-8")

def require(rel, patterns, label):
    text = read(rel)
    for pat in patterns:
        if not re.search(pat, text, re.S):
            ERRORS.append(f"{label}: {rel} 缺少 /{pat}/")

def forbid(rel, patterns, label):
    text = read(rel)
    for pat in patterns:
        if re.search(pat, text, re.S):
            ERRORS.append(f"{label}: {rel} 不应出现 /{pat}/")

# 1. 配置：域名与默认开启开关
require("Sources/MOMCloud/MOMCloudConfig.swift", [
    r'MOMSecureConfig\.cloudBaseURLString\(\)',
    r'MOMSecureConfig\.cloudFallbackURLString\(\)',
    r'enabledDefaultsKey\s*=\s*"mom\.cloud\.enabled"',
    r'defaults\.object\(forKey:\s*enabledDefaultsKey\) == nil',
    r'return defaults\.bool\(forKey:\s*enabledDefaultsKey\)',
], "MOMCloudConfig")
forbid("Sources/MOMCloud/MOMCloudConfig.swift", [r'return false\s*//\s*未写入默认关闭'], "默认开启")
forbid("Sources/MOMCloud/MOMCloudConfig.swift", [r'huzhongsha\.ccwu\.cc', r'hub\.zxsos\.codes', r'hgak_[A-Za-z0-9]{16,}'], "配置明文")

# 2. 网络客户端：统一走 /api 路径并解析错误；TLS/证书失败时同域 HTTP 回退一次
require("Sources/MOMCloud/MOMCloudClient.swift", [
    r'reloadIgnoringLocalCacheData',
    r'(?:URLSession\.shared|session)\.data\(for:\s*request\)',
    r'case "JAV_NOT_FOUND"',
    r'case "LTX_HTTP_403"',
    r'func isTLSFailure\(_ error: Error\) -> Bool',
    r'case \.secureConnectionFailed',
    r'delegate:\s*MOMTrustedSessionDelegate\.shared',
], "MOMCloudClient")
forbid("Sources/MOMCloud/MOMCloudClient.swift", [r'perform\(fallbackRequest\)', r'X-MOM-Cloud-Transport', r'MOMAppAttest'], "MOMCloudClient 明文回退/App Attest")
if (ROOT / "Sources/MOMCloud/MOMAppAttest.swift").exists():
    ERRORS.append("App Attest 客户端文件应已删除")

# 3. JAV：云端中转优先于 GateFetcher，缓存按 cloud/local 隔离
require("Sources/MOMJav/JavRankingSiteService.swift", [
    r'if MOMCloudConfig\.isEnabled\s*\{[^}]*JavCloudService\.shared\.relayData',
    r'func resetCaches\(\)',
    r'MOMCloudConfig\.isEnabled \? "cloud-" : "local-"',
    r'if MOMCloudConfig\.isEnabled\s*\{\s*throw JavError\.parse\("MOM-Cloud 返回的 JavRanking 首页未解析到栏目"\)',
], "JavRankingSiteService")
# 确保 relay 分支在 GateFetcher 调用之前返回
site = read("Sources/MOMJav/JavRankingSiteService.swift")
relay_pos = site.find("JavCloudService.shared.relayData")
gate_pos = site.find("JavRankingGateFetcher.fetchJSONData")
if relay_pos < 0 or gate_pos < 0 or relay_pos > gate_pos:
    ERRORS.append("JavRankingSiteService: 云模式 relay 必须位于本机 GateFetcher 之前")
cloud_throw = site.find("MOM-Cloud 返回的 JavRanking 首页未解析到栏目")
ensure_pos = site.find("JavRankingGateFetcher.ensureSitePass()")
if cloud_throw < 0 or ensure_pos < 0 or cloud_throw > ensure_pos:
    ERRORS.append("JavRankingSiteService: 云模式首页解析失败必须直接抛错，不能进入 ensureSitePass 过门")

require("Sources/MOMJav/JavRankingSearchStore.swift", [
    r'JavCloudService\.shared\.fetchSearchIndexData\(\)',
    r'cloud-javranking-search-index\.json',
    r'if cloudEnabled\s*\{',
], "JavRankingSearchStore")

require("Sources/MOMJav/JavCloudService.swift", [
    r'path:\s*"/api/jav/relay"',
    r'path:\s*"/api/jav/resolve/\\\(encodedCode\)"',
    r'URLQueryItem\(name:\s*"refresh",\s*value:\s*"1"\)',
    r'case \.javPlayPro:\s*targetID\s*=\s*"javplaypro"',
    r'case \.av123:\s*targetID\s*=\s*"123av"',
    r'case \.javDay:\s*targetID\s*=\s*"javday"',
    r'case \.jable:\s*targetID\s*=\s*"jable"',
    r'inFlight\[key\]',
    r'cacheTTL:\s*TimeInterval\s*=\s*90',
    r'let variants = entry\.streams \?\? \[\]',
    r'if !variants\.isEmpty',
], "JavCloudService")

require("Sources/MOMJav/JavService.swift", [
    r'if MOMCloudConfig\.isEnabled\s*\{\s*return try await loadJavRankingListViaCloud',
    r'private func loadJavRankingListViaCloud',
    r'if MOMCloudConfig\.isEnabled(?:\s*&&\s*!item\.prefersLocalJavPlayback)?\s*\{\s*switch source\s*\{\s*case \.javPlayPro, \.av123, \.javDay, \.jable:\s*return try await JavCloudService\.shared\.playbackStreams',
    r'private var isCloudMode|MOMCloudConfig\.isEnabled',
], "JavService")

require("Sources/MOMJav/JavDetailView.swift", [
    r'forceRefresh:\s*force',
    r'\(!MOMCloudConfig\.isEnabled \|\| item\.prefersLocalJavPlayback\),\s*source != \.cloud115,\s*let first = streams\.first',
    r'JavReviewTextParser\.segments\(from:\s*content\)',
    r'part\.foregroundColor\s*=\s*Color\.blue',
    r'part\.underlineStyle\s*=\s*\.single',
    r'OpenURLAction\s*\{\s*url in',
    r'onLongPressGesture\(minimumDuration:\s*0\.45',
    r'UIPasteboard\.general\.string\s*=\s*text',
], "JavDetailView")
forbid("Sources/MOMJav/JavDetailView.swift", [r'TimelineView\(\.periodic\(from: \.now, by: 0\.001\)'], "JavDetailView 1000Hz 计时器")

# 3b. FC2 独立入口与相关代码已按用户要求移除（目录分类 taxonomy 可保留）
if (ROOT / "Sources/MOMJav/Jav123AVFC2View.swift").exists() or (ROOT / "Sources/MOMJav/Jav123AVFC2Service.swift").exists():
    ERRORS.append("FC2 独立视图/服务文件应已删除")
for fname in ["Sources/MOMJav/JavModels.swift", "Sources/MOMJav/JavDetailView.swift", "Sources/MOMJav/JavRankingModels.swift", "Sources/MOMJav/JavRankingHomeView.swift"]:
    fp = ROOT / fname
    if fp.exists() and "av123FC2" in fp.read_text(encoding="utf-8"):
        ERRORS.append(f"{fp.name} 仍残留 av123FC2 分支")

require("Sources/MOMJav/JavReviewTextParser.swift", [
    r'magnet:',
    r'ed2k://',
    r'public static func isResourceLink',
    r'public static func isED2KLink',
    r'public static func segments',
], "JavReviewTextParser")

require("Sources/MOMJav/JavSection.swift", [
    r'@AppStorage\(MOMCloudConfig\.enabledDefaultsKey\)',
    r'\.onChange\(of:\s*momCloudEnabled\)',
    r'JavRankingSiteService\.shared\.resetCaches\(\)',
    r'JavCloudService\.shared\.clearCache\(\)',
], "JavSection")

# 4. LTX：云模式走目录/搜索/详情云服务，不同步本地目录、不自动过门、不显示过门按钮
require("Sources/MOMLTX/LTXCloudService.swift", [
    r'path:\s*"/api/ltx/items"',
    r'URLQueryItem\(name:\s*"q",\s*value:\s*keyword\)',
    r'path:\s*"/api/ltx/items/\\\(encoded\)"',
    r'URLQueryItem\(name:\s*"fast",\s*value:\s*"1"\)',
    r'URLQueryItem\(name:\s*"refresh",\s*value:\s*"1"\)',
    r'link_pending',
    r'static func mapItem',
    r'let searchCap = 200',
    r'link_claim_error',
    r'link_error',
], "LTXCloudService")

require("Sources/MOMLTX/LTXSection.swift", [
    r'if MOMCloudConfig\.isEnabled\s*\{\s*await load\(reset:\s*true\)\s*return',
    r'guard monitorTask == nil, !MOMCloudConfig\.isEnabled',
    r'if cloudEnabled\s*\{\s*page = try await LTXCloudService\.shared\.catalog',
    r'func performSearch\(query:',
    r'LTXCloudService\.shared\.search\(keyword,\s*limit:\s*200\)',
    r'\.task\(id:\s*trimmedSearch\)',
    r'\.onChange\(of:\s*momCloudEnabled\)',
    r'if !momCloudEnabled\s*\{[^}]*showManualGate = true',
    r'if !momCloudEnabled\s*\{[^}]*showExportConfirm = true',
    r'gateVerified:\s*momCloudEnabled \|\| gateSession\.isVerified',
], "LTXSection")

require("Sources/MOMLTX/LTXDetailView.swift", [
    r'private var hasPass: Bool \{ cloudEnabled \|\| gateSession\.isVerified \}',
    r'private func refreshCloudLink\(force: Bool = true\)',
    r'LTXCloudService\.shared\.item\(code:\s*item\.code,\s*refresh:\s*force\)',
    r'if hasPass && !cloudEnabled\s*\{',
    r'await refreshCloudLink\(force: false\)',
    r'云端今日链接领取配额已用完',
    r'LTX_NO_RESOURCES',
], "LTXDetailView")
forbid("Sources/MOMLTX/LTXDetailView.swift", [r'可关闭 MOM-Cloud 开关，使用本机过门获取'], "LTXDetailView 云模式提示")

# 5. 设置页开关：默认开启 + 状态文案 + 配置卡片
require("Sources/MOM/Features/Settings/SettingsSection.swift", [
    r'@AppStorage\(MOMCloudConfig\.enabledDefaultsKey\) private var momCloudEnabled = true',
    r'Text\("MOM-Cloud"\)',
    r'已开启 · ', 
    r'remoteConfig\.snapshot\?\.ui\?\.cloud_toggle_subtitle',
    r'已关闭 · 使用本机代码与过门能力',
    r'Toggle\("", isOn: \$momCloudEnabled\)',
], "SettingsSection")

# 6. 行为断言：关闭开关时不改变原有 MOMCloudConfig 读取后的本机分支
config = read("Sources/MOMCloud/MOMCloudConfig.swift")
if "defaults.object(forKey: enabledDefaultsKey) == nil" not in config or "return true" not in config:
    ERRORS.append("MOMCloudConfig: 默认开启语义必须来自 object(forKey:) == nil 时返回 true，用户写入 false 后保持关闭")
if "return defaults.bool(forKey: enabledDefaultsKey)" not in config:
    ERRORS.append("MOMCloudConfig: 必须保留用户明确关闭后的布尔值读取")

# 4b. MOM-Cloud v0.8.0 后端：实时目录 / 浏览器过门 / 详情领取 / 封面代理
backend_path = ROOT.parent / "MOM-Cloud" / "backend" / "src" / "index.ts"
if not backend_path.exists():
    ERRORS.append("缺少 MOM-Cloud 后端 src/index.ts")
else:
    backend = backend_path.read_text(encoding="utf-8")
    for pat in [
        r'VERSION\s*=\s*"0\.(?:[89]|[1-9]\d)\.\d+"',
        r'mode:\s*"items"',
        r'pageLimit:\s*100',
        r'data\.done|result\.done',
        r'pageItems\.length\s*<\s*arg\.pageLimit',
        r'refreshLtxHeadFromBrowser',
        r'api/admin/ltx/refresh-head',
        r'applyLtxClaimData',
        r'mode:\s*"detail"',
        r'LTX_DAILY_QUOTA_EXCEEDED',
        r'api/cover',
        r'serveCoverProxy',
        r'x-mom-cover-cache',
        r'WHERE ltx_items\.code IS NOT excluded\.code',
        r'ltxWritePaused',
        r'ltxSyncActive',
        r'getLtxSeenState',
        r'7 \* 24 \* 60 \* 60 \* 1000',
        r'D1_DAILY_WRITE_LIMIT',
        r'LTX_D1_PAUSE_UNTIL',
        r'hlsGetCachedPlaylist',
        r'hlsStoreCachedPlaylist',
        r'hlsInflightSegments',
        r'x-mom-hls-cache',
        r'cloud_direct:\s*true',
        r'"javday"',
        r'"jable"',
        r'parse123avFc2List',
        r'api/jav/av123/fc2',
        r'api/jav/av123/resolve/',
        r'browserRenderHtmlShared',
    ]:
        if pat == r'pageItems\.length\s*<\s*arg\.pageLimit':
            if re.search(pat, backend):
                ERRORS.append("MOM-Cloud 后端: 分页不应按短页提前判完成（API 每页上限100）")
            continue
        if not re.search(pat, backend, re.S):
            ERRORS.append(f"MOM-Cloud 后端缺少 /{pat}/")
    wrangler_path = ROOT.parent / "MOM-Cloud" / "backend" / "wrangler.toml"
    if not wrangler_path.exists() or "binding = \"BROWSER\"" not in wrangler_path.read_text(encoding="utf-8"):
        ERRORS.append("MOM-Cloud wrangler.toml 缺少 [browser] binding = \"BROWSER\"")
    for probe in ["browser-protocol-probe", "browser-probe", "gate-debug"]:
        if probe in backend:
            ERRORS.append(f"MOM-Cloud 后端仍残留临时探针路由 {probe}")

if ERRORS:
    print("MOM-CLOUD GATE FAIL")
    for e in ERRORS:
        print(" -", e)
    sys.exit(1)
print("MOM-CLOUD GATE PASS: 云模式接线 / 默认开启 / 云本机隔离 全部通过")
