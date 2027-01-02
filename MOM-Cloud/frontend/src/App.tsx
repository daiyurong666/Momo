import { useEffect, useState, type FormEvent } from "react";
import { api, ApiError, type JavWorkInput, type LtxBulkInput, type LtxItemInput } from "./api";
import { useAppStore, type TabId } from "./store";
import LtxHighlightsPanel from "./LtxHighlightsPanel";
import {
  PROBE_RESULT_LABELS,
  SOURCE_STATUSES,
  SOURCE_STATUS_LABELS,
  type Announcement,
  type JavQueueItem,
  type JavQueueStats,
  type JavReview,
  type JavWork,
  type LtxItem,
  type LtxStats,
  type ProbeResult,
  type SourceHealth,
  type SourceStatus,
} from "./types";

const TABS: { id: TabId; label: string }[] = [
  { id: "overview", label: "概览" },
  { id: "announcements", label: "公告" },
  { id: "sources", label: "刮削源状态" },
  { id: "jav", label: "JAV 元数据" },
  { id: "ltx", label: "LTX 目录" },
  { id: "ltxHighlights", label: "LTX 高分推荐" },
  { id: "config", label: "云端配置" },
];

const CARD = "rounded-2xl border border-slate-200 bg-white shadow-sm dark:border-slate-800 dark:bg-slate-900";
const INPUT = "w-full rounded-xl border border-slate-300 bg-white px-3 py-2 text-sm text-slate-900 outline-none transition focus:border-blue-500 focus:ring-2 focus:ring-blue-500/20 dark:border-slate-700 dark:bg-slate-950 dark:text-slate-100";
const BTN_PRIMARY = "rounded-xl bg-blue-600 px-4 py-2 text-sm font-medium text-white transition hover:bg-blue-700 disabled:cursor-not-allowed disabled:opacity-50";
const BTN_GHOST = "rounded-xl border border-slate-300 px-3 py-1.5 text-sm text-slate-700 transition hover:bg-slate-100 disabled:cursor-not-allowed disabled:opacity-50 dark:border-slate-700 dark:text-slate-200 dark:hover:bg-slate-800";

const STATUS_STYLES: Record<SourceStatus, string> = {
  usable: "bg-emerald-100 text-emerald-700 dark:bg-emerald-950 dark:text-emerald-300",
  partial: "bg-amber-100 text-amber-700 dark:bg-amber-950 dark:text-amber-300",
  gate_passed: "bg-sky-100 text-sky-700 dark:bg-sky-950 dark:text-sky-300",
  restricted: "bg-orange-100 text-orange-700 dark:bg-orange-950 dark:text-orange-300",
  miss: "bg-slate-100 text-slate-600 dark:bg-slate-800 dark:text-slate-300",
  failed: "bg-rose-100 text-rose-700 dark:bg-rose-950 dark:text-rose-300",
  untested: "bg-violet-100 text-violet-700 dark:bg-violet-950 dark:text-violet-300",
};

const PROBE_STYLES: Record<ProbeResult, string> = {
  untested: "bg-slate-100 text-slate-600 dark:bg-slate-800 dark:text-slate-300",
  ok: "bg-emerald-100 text-emerald-700 dark:bg-emerald-950 dark:text-emerald-300",
  blocked: "bg-orange-100 text-orange-700 dark:bg-orange-950 dark:text-orange-300",
  error: "bg-rose-100 text-rose-700 dark:bg-rose-950 dark:text-rose-300",
  skipped: "bg-slate-100 text-slate-500 dark:bg-slate-800 dark:text-slate-400",
};

function errorText(error: unknown): string {
  const message = error instanceof ApiError || error instanceof Error ? error.message : "";
  if (message === "D1_DAILY_WRITE_LIMIT") return "Cloudflare D1 今日写入额度已用完，云端将在北京时间次日 08:00 自动恢复写入。";
  if (message === "LTX_BROWSER_RATE_LIMITED") return "浏览器过门启动过快，请等待约 20 秒后重试。";
  if (message === "LTX_BROWSER_DAILY_LIMIT") return "Cloudflare Browser Rendering 今日额度已用完，请明天再试或升级套餐。";
  return message || "请求失败";
}

function queueStatusLabel(status: string): string {
  if (status === "pending") return "待同步";
  if (status === "done") return "已完成";
  if (status === "failed") return "失败";
  return status;
}

function queueStatusClass(status: string): string {
  if (status === "done") return "text-emerald-600 dark:text-emerald-300";
  if (status === "failed") return "text-rose-600 dark:text-rose-300";
  return "text-blue-600 dark:text-blue-300";
}

function formatTime(ms: number | null | undefined): string {
  if (!ms) return "-";
  return new Date(ms).toLocaleString("zh-CN", { hour12: false });
}

type JavMagnetDisplay = {
  url: string;
  title: string;
  kind: "磁力" | "ed2k";
  tags: string[];
};

function decodeLinkText(raw: string): string {
  try {
    return decodeURIComponent(raw.replace(/\+/g, " "));
  } catch {
    return raw.replace(/\+/g, " ");
  }
}

function cleanJavMagnetTitle(raw: string): string {
  let text = raw.trim();
  if (text.toLowerCase().startsWith("[javranking.cc]")) {
    text = text.slice("[javranking.cc]".length).trim();
  }
  return text;
}

function parseJavMagnetEntries(payload: unknown): JavMagnetDisplay[] {
  if (!payload || typeof payload !== "object") return [];
  const record = payload as Record<string, unknown>;
  const rawMagnets = Array.isArray(record.magnets)
    ? record.magnets.filter((entry): entry is string => typeof entry === "string")
    : [];
  const rawTags = record.magnet_tags && typeof record.magnet_tags === "object"
    ? record.magnet_tags as Record<string, unknown>
    : {};
  const seen = new Set<string>();
  const result: JavMagnetDisplay[] = [];
  rawMagnets.forEach((raw, index) => {
    const url = raw.trim();
    if (!url || seen.has(url)) return;
    const lower = url.toLowerCase();
    let kind: "磁力" | "ed2k";
    let title = "";
    if (lower.startsWith("magnet:")) {
      kind = "磁力";
      const query = url.indexOf("?") >= 0 ? url.slice(url.indexOf("?") + 1).split("#")[0] : "";
      const dn = query.split("&").find((pair) => pair.toLowerCase().startsWith("dn="));
      if (dn) title = decodeLinkText(dn.slice(3));
    } else if (lower.startsWith("ed2k://")) {
      kind = "ed2k";
      const parts = url.split("|");
      if (parts.length > 2) title = decodeLinkText(parts[2]);
    } else {
      return;
    }
    seen.add(url);
    const tagValue = rawTags[url] ?? rawTags[raw];
    const tags = Array.isArray(tagValue)
      ? tagValue.filter((tag): tag is string => typeof tag === "string" && tag.trim().length > 0).map((tag) => tag.trim())
      : [];
    const resolvedTitle = cleanJavMagnetTitle(title) || `磁力资源 ${index + 1}`;
    result.push({ url, title: resolvedTitle, kind, tags });
  });
  return result;
}

function parseJsonText(text: string): unknown {
  try {
    return JSON.parse(text);
  } catch {
    throw new Error("JSON 格式不正确，请检查引号和逗号。");
  }
}

function StatusBadge({ status }: { status: SourceStatus }) {
  return (
    <span className={`inline-flex items-center rounded-full px-2.5 py-1 text-xs font-medium ${STATUS_STYLES[status] ?? STATUS_STYLES.untested}`}>
      {SOURCE_STATUS_LABELS[status] ?? status}
    </span>
  );
}

function AutoGateBadge({ enabled }: { enabled: boolean }) {
  if (!enabled) return null;
  return (
    <span className="inline-flex items-center rounded-full bg-sky-100 px-2.5 py-1 text-xs font-medium text-sky-700 dark:bg-sky-950 dark:text-sky-300">
      自动过门
    </span>
  );
}

function ProbeBadge({ result }: { result: ProbeResult }) {
  return (
    <span className={`inline-flex items-center rounded-full px-2.5 py-1 text-xs font-medium ${PROBE_STYLES[result] ?? PROBE_STYLES.untested}`}>
      {PROBE_RESULT_LABELS[result] ?? result}
    </span>
  );
}

function OverviewPanel({ onNavigate }: { onNavigate: (tab: TabId) => void }) {
  const { sources, announcements, configs, health, token, adminEmail, javCount, ltxCount } = useAppStore();
  const counts = SOURCE_STATUSES.map((status) => ({
    status,
    count: sources.filter((item) => item.status === status).length,
  }));
  const lastChecked = sources.reduce((max, item) => Math.max(max, item.checked_at, item.last_probed_at ?? 0), 0);

  const cards: { label: string; value: number; hint: string; tab: TabId }[] = [
    { label: "刮削源", value: sources.length, hint: `最近检查：${lastChecked ? formatTime(lastChecked) : "暂无"}`, tab: "sources" },
    { label: "JAV 已缓存作品", value: javCount, hint: "仅统计云端已缓存元数据；任意番号可实时抓取 JavRanking", tab: "jav" },
    { label: "LTX 条目", value: ltxCount, hint: "云端目录快照与检索", tab: "ltx" },
    { label: "公告", value: announcements.length, hint: "在 App 内展示的云端公告", tab: "announcements" },
    { label: "云端配置", value: configs.length, hint: "App 可读取的公共配置项", tab: "config" },
  ];

  return (
    <div className="space-y-6">
      <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-5">
        {cards.map((card) => (
          <button key={card.label} type="button" onClick={() => onNavigate(card.tab)} className={`${CARD} p-5 text-left transition hover:border-blue-400`}>
            <div className="text-sm text-slate-500 dark:text-slate-400">{card.label}</div>
            <div className="mt-2 text-3xl font-semibold text-slate-900 dark:text-white">{card.value}</div>
            <div className="mt-2 text-xs text-slate-500 dark:text-slate-400">{card.hint}</div>
          </button>
        ))}
      </div>

      <div className={`${CARD} p-5`}>
        <div className="flex items-center justify-between gap-3">
          <h2 className="text-base font-semibold text-slate-900 dark:text-white">刮削源状态分布</h2>
          <button type="button" onClick={() => onNavigate("sources")} className={BTN_GHOST}>管理刮削源</button>
        </div>
        {sources.length === 0 ? (
          <p className="mt-4 text-sm text-slate-500 dark:text-slate-400">还没有刮削源数据，进入“刮削源状态”添加。</p>
        ) : (
          <div className="mt-4 grid grid-cols-2 gap-3 sm:grid-cols-4 lg:grid-cols-7">
            {counts.map(({ status, count }) => (
              <div key={status} className="rounded-xl bg-slate-50 p-3 dark:bg-slate-950/60">
                <StatusBadge status={status} />
                <div className="mt-2 text-2xl font-semibold text-slate-900 dark:text-white">{count}</div>
              </div>
            ))}
          </div>
        )}
      </div>

      <div className={`${CARD} p-5`}>
        <h2 className="text-base font-semibold text-slate-900 dark:text-white">服务状态</h2>
        <dl className="mt-4 grid gap-3 text-sm sm:grid-cols-4">
          <div>
            <dt className="text-slate-500 dark:text-slate-400">服务名</dt>
            <dd className="mt-1 font-medium text-slate-900 dark:text-white">{health?.service ?? "未连接"}</dd>
          </div>
          <div>
            <dt className="text-slate-500 dark:text-slate-400">版本</dt>
            <dd className="mt-1 font-medium text-slate-900 dark:text-white">{health?.version ?? "-"}</dd>
          </div>
          <div>
            <dt className="text-slate-500 dark:text-slate-400">管理权限</dt>
            <dd className="mt-1 font-medium text-slate-900 dark:text-white">{token ? `已登录${adminEmail ? `：${adminEmail}` : ""}` : "未登录（只读）"}</dd>
          </div>
          <div>
            <dt className="text-slate-500 dark:text-slate-400">接口地址</dt>
            <dd className="mt-1 truncate font-mono text-xs text-slate-600 dark:text-slate-300">/api/health</dd>
          </div>
        </dl>
      </div>
    </div>
  );
}

function AnnouncementsPanel({ token, items, reload }: { token: string; items: Announcement[]; reload: () => void }) {
  const [editingId, setEditingId] = useState<number | null>(null);
  const [title, setTitle] = useState("");
  const [body, setBody] = useState("");
  const [published, setPublished] = useState(true);
  const [saving, setSaving] = useState(false);
  const [formError, setFormError] = useState("");

  const reset = () => {
    setEditingId(null);
    setTitle("");
    setBody("");
    setPublished(true);
    setFormError("");
  };

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    setFormError("");
    if (!token) {
      setFormError("请先在页面顶部登录管理后台。");
      return;
    }
    setSaving(true);
    try {
      await api.saveAnnouncement(token, { title, body, published }, editingId ?? undefined);
      reset();
      reload();
    } catch (error) {
      setFormError(errorText(error));
    } finally {
      setSaving(false);
    }
  };

  const remove = async (id: number) => {
    if (!token || !window.confirm("确定删除这条公告吗？")) return;
    try {
      await api.deleteAnnouncement(token, id);
      if (editingId === id) reset();
      reload();
    } catch (error) {
      setFormError(errorText(error));
    }
  };

  const edit = (item: Announcement) => {
    setEditingId(item.id);
    setTitle(item.title);
    setBody(item.body);
    setPublished(item.published === 1);
    setFormError("");
  };

  return (
    <div className="grid gap-6 lg:grid-cols-[1fr_380px]">
      <div className="space-y-3">
        {items.length === 0 ? (
          <div className={`${CARD} p-8 text-center text-sm text-slate-500 dark:text-slate-400`}>还没有公告。</div>
        ) : (
          items.map((item) => (
            <article key={item.id} className={`${CARD} p-4`}>
              <div className="flex items-start justify-between gap-3">
                <div className="min-w-0">
                  <div className="flex flex-wrap items-center gap-2">
                    <h3 className="font-medium text-slate-900 dark:text-white">{item.title}</h3>
                    <span className={`rounded-full px-2 py-0.5 text-xs ${item.published ? "bg-emerald-100 text-emerald-700 dark:bg-emerald-950 dark:text-emerald-300" : "bg-slate-100 text-slate-600 dark:bg-slate-800 dark:text-slate-300"}`}>
                      {item.published ? "已发布" : "草稿"}
                    </span>
                  </div>
                  <p className="mt-2 whitespace-pre-wrap text-sm leading-6 text-slate-600 dark:text-slate-300">{item.body}</p>
                  <p className="mt-3 text-xs text-slate-400">更新于 {formatTime(item.updated_at)}</p>
                </div>
                {token && (
                  <div className="flex shrink-0 gap-2">
                    <button type="button" className={BTN_GHOST} onClick={() => edit(item)}>编辑</button>
                    <button type="button" className={`${BTN_GHOST} text-rose-600`} onClick={() => remove(item.id)}>删除</button>
                  </div>
                )}
              </div>
            </article>
          ))
        )}
      </div>

      <form onSubmit={submit} className={`${CARD} h-fit space-y-4 p-5`}>
        <div className="flex items-center justify-between">
          <h2 className="text-base font-semibold text-slate-900 dark:text-white">{editingId ? "编辑公告" : "新建公告"}</h2>
          {editingId && <button type="button" className={BTN_GHOST} onClick={reset}>取消编辑</button>}
        </div>
        {!token && <p className="rounded-xl bg-amber-50 p-3 text-xs text-amber-700 dark:bg-amber-950/50 dark:text-amber-300">当前为只读模式，请先在顶部登录管理后台后可编辑。</p>}
        <label className="block text-sm">
          <span className="mb-1 block text-slate-600 dark:text-slate-300">标题</span>
          <input className={INPUT} value={title} onChange={(event) => setTitle(event.target.value)} maxLength={120} placeholder="例如：服务升级说明" required />
        </label>
        <label className="block text-sm">
          <span className="mb-1 block text-slate-600 dark:text-slate-300">内容</span>
          <textarea className={`${INPUT} min-h-32`} value={body} onChange={(event) => setBody(event.target.value)} maxLength={5000} placeholder="写一段给 MOM 用户看的公告内容" required />
        </label>
        <label className="flex items-center gap-2 text-sm text-slate-600 dark:text-slate-300">
          <input type="checkbox" checked={published} onChange={(event) => setPublished(event.target.checked)} />
          立即发布
        </label>
        {formError && <p className="rounded-xl bg-rose-50 p-3 text-xs text-rose-700 dark:bg-rose-950/50 dark:text-rose-300">{formError}</p>}
        <button type="submit" className={`${BTN_PRIMARY} w-full`} disabled={saving || !token}>{saving ? "保存中..." : editingId ? "保存修改" : "发布公告"}</button>
      </form>
    </div>
  );
}

function SourcesPanel({ token, items, reload }: { token: string; items: SourceHealth[]; reload: () => void }) {
  const [sourceId, setSourceId] = useState("");
  const [name, setName] = useState("");
  const [status, setStatus] = useState<SourceStatus>("untested");
  const [detail, setDetail] = useState("");
  const [latency, setLatency] = useState("");
  const [checkUrl, setCheckUrl] = useState("");
  const [enabled, setEnabled] = useState(true);
  const [category, setCategory] = useState("jav");
  const [kind, setKind] = useState("scraper");
  const [weight, setWeight] = useState("0");
  const [saving, setSaving] = useState(false);
  const [probingId, setProbingId] = useState("");
  const [probingAll, setProbingAll] = useState(false);
  const [seeding, setSeeding] = useState(false);
  const [formError, setFormError] = useState("");
  const [notice, setNotice] = useState("");

  const clearForm = () => {
    setSourceId("");
    setName("");
    setStatus("untested");
    setDetail("");
    setLatency("");
    setCheckUrl("");
    setEnabled(true);
    setCategory("jav");
    setKind("scraper");
    setWeight("0");
    setFormError("");
  };

  const edit = (item: SourceHealth) => {
    setSourceId(item.source_id);
    setName(item.name);
    setStatus(item.status);
    setDetail(item.detail);
    setLatency(item.latency_ms === null ? "" : String(item.latency_ms));
    setCheckUrl(item.check_url ?? "");
    setEnabled(item.enabled !== 0);
    setCategory(item.category || "jav");
    setKind(item.kind || "scraper");
    setWeight(String(item.weight ?? 0));
    setFormError("");
  };

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    if (!token) {
      setFormError("请先在页面顶部登录管理后台。");
      return;
    }
    const latencyValue = latency.trim() === "" ? null : Number(latency);
    if (latencyValue !== null && (!Number.isFinite(latencyValue) || latencyValue < 0)) {
      setFormError("耗时必须是大于等于 0 的数字（毫秒）。");
      return;
    }
    const weightValue = Number(weight);
    if (!Number.isFinite(weightValue) || !Number.isInteger(weightValue) || weightValue < 0 || weightValue > 10000) {
      setFormError("权重必须是 0 到 10000 的整数。");
      return;
    }
    setSaving(true);
    setFormError("");
    setNotice("");
    try {
      await api.saveSource(token, sourceId.trim(), {
        name,
        status,
        detail,
        latency_ms: latencyValue,
        check_url: checkUrl.trim(),
        enabled,
        category: category.trim(),
        kind: kind.trim() || "scraper",
        weight: weightValue,
      });
      clearForm();
      reload();
    } catch (error) {
      setFormError(errorText(error));
    } finally {
      setSaving(false);
    }
  };

  const remove = async (item: SourceHealth) => {
    if (!token || !window.confirm(`确定删除刮削源“${item.name}”吗？`)) return;
    try {
      await api.deleteSource(token, item.source_id);
      if (sourceId === item.source_id) clearForm();
      reload();
    } catch (error) {
      setFormError(errorText(error));
    }
  };

  const probeOne = async (item: SourceHealth) => {
    if (!token) return;
    setProbingId(item.source_id);
    setFormError("");
    setNotice("");
    try {
      const updated = await api.probeSource(token, item.source_id);
      setNotice(`${item.name}：${PROBE_RESULT_LABELS[updated.probe_result]}${updated.probe_result !== "ok" && updated.probe_http_status ? `（HTTP ${updated.probe_http_status}）` : ""}`);
      reload();
    } catch (error) {
      setFormError(errorText(error));
    } finally {
      setProbingId("");
    }
  };

  const probeAll = async () => {
    if (!token) return;
    setProbingAll(true);
    setFormError("");
    setNotice("");
    try {
      const result = await api.probeAllSources(token);
      setNotice(`已完成 ${result.probed} 个刮削源探测。`);
      reload();
    } catch (error) {
      setFormError(errorText(error));
    } finally {
      setProbingAll(false);
    }
  };

  const seedUrls = async () => {
    if (!token) return;
    setSeeding(true);
    setFormError("");
    setNotice("");
    try {
      const result = await api.seedSourceUrls(token, false);
      setNotice(result.updated > 0
        ? `已为 ${result.updated} 个刮削源回填真实探测地址，跳过 ${result.skipped} 个已有地址的源。`
        : `全部 ${result.total} 个源均已有探测地址，无需回填。`);
      reload();
    } catch (error) {
      setFormError(errorText(error));
    } finally {
      setSeeding(false);
    }
  };

  return (
    <div className="grid gap-6 lg:grid-cols-[1fr_380px]">
      <div className="space-y-3">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <p className="text-sm text-slate-500 dark:text-slate-400">定时任务每 30 分钟自动探测并过门；直连遇到挑战、451 或网络错误时会自动切换 Browser Rendering，全部启用源保持可用且自动过门状态。</p>
          {token && (
            <div className="flex flex-wrap gap-2">
              <button type="button" className={BTN_GHOST} onClick={seedUrls} disabled={seeding}>
                {seeding ? "回填中..." : "回填探测地址"}
              </button>
              <button type="button" className={BTN_GHOST} onClick={probeAll} disabled={probingAll}>
                {probingAll ? "探测中..." : "全部巡检"}
              </button>
            </div>
          )}
        </div>
        {notice && <p className="rounded-xl bg-blue-50 p-3 text-sm text-blue-700 dark:bg-blue-950/50 dark:text-blue-300">{notice}</p>}
        {items.length === 0 ? (
          <div className={`${CARD} p-8 text-center text-sm text-slate-500 dark:text-slate-400`}>还没有刮削源数据。</div>
        ) : (
          items.map((item) => {
            const probeResult = (item.probe_result ?? "untested") as ProbeResult;
            return (
              <div key={item.source_id} className={`${CARD} p-4`}>
                <div className="flex flex-wrap items-start justify-between gap-3">
                  <div className="min-w-0">
                    <div className="flex flex-wrap items-center gap-2">
                      <h3 className="font-medium text-slate-900 dark:text-white">{item.name}</h3>
                      <StatusBadge status={item.status} />
                      <AutoGateBadge enabled={item.enabled !== 0 && item.auto_gate !== false} />
                      <ProbeBadge result={probeResult} />
                      {item.enabled === 0 && <span className="rounded-full bg-slate-100 px-2 py-0.5 text-xs text-slate-500 dark:bg-slate-800 dark:text-slate-400">已停用</span>}
                    </div>
                    <p className="mt-1 font-mono text-xs text-slate-400">{item.source_id}</p>
                    <p className="mt-1 text-xs text-slate-500 dark:text-slate-400">
                      {item.category || "未分类"} · {item.kind || "scraper"} · 权重 {item.weight ?? 0}
                      {item.check_url ? " · 已配置探测地址" : " · 未配置探测地址"}
                    </p>
                    {item.detail && <p className="mt-2 text-sm text-slate-600 dark:text-slate-300">{item.detail}</p>}
                    {item.probe_result !== "untested" && (
                      <p className="mt-2 text-xs text-slate-500 dark:text-slate-400">
                        探测结果：{PROBE_RESULT_LABELS[probeResult] ?? probeResult}
                        {probeResult !== "ok" && item.probe_http_status ? `（HTTP ${item.probe_http_status}）` : ""}
                        {item.probe_error ? ` · ${item.probe_error}` : ""}
                        {" · "}最近探测：{formatTime(item.last_probed_at)}
                      </p>
                    )}
                    <p className="mt-2 text-xs text-slate-400">
                      {item.latency_ms === null ? "耗时未记录" : `耗时 ${item.latency_ms} ms`} · 状态检查于 {formatTime(item.checked_at)}
                    </p>
                  </div>
                  {token && (
                    <div className="flex shrink-0 flex-wrap gap-2">
                      <button type="button" className={BTN_GHOST} onClick={() => probeOne(item)} disabled={probingId === item.source_id}>
                        {probingId === item.source_id ? "探测中..." : "探测"}
                      </button>
                      <button type="button" className={BTN_GHOST} onClick={() => edit(item)}>编辑</button>
                      <button type="button" className={`${BTN_GHOST} text-rose-600`} onClick={() => remove(item)}>删除</button>
                    </div>
                  )}
                </div>
              </div>
            );
          })
        )}
      </div>

      <form onSubmit={submit} className={`${CARD} h-fit space-y-4 p-5`}>
        <div className="flex items-center justify-between">
          <h2 className="text-base font-semibold text-slate-900 dark:text-white">新增 / 更新刮削源</h2>
          <button type="button" className={BTN_GHOST} onClick={clearForm}>新建</button>
        </div>
        {!token && <p className="rounded-xl bg-amber-50 p-3 text-xs text-amber-700 dark:bg-amber-950/50 dark:text-amber-300">当前为只读模式，请先在顶部登录管理后台后可编辑。</p>}
        <label className="block text-sm">
          <span className="mb-1 block text-slate-600 dark:text-slate-300">源 ID</span>
          <input className={INPUT} value={sourceId} onChange={(event) => setSourceId(event.target.value)} placeholder="例如 javdb" required />
        </label>
        <label className="block text-sm">
          <span className="mb-1 block text-slate-600 dark:text-slate-300">名称</span>
          <input className={INPUT} value={name} onChange={(event) => setName(event.target.value)} placeholder="例如 JavDB" required />
        </label>
        <div className="grid grid-cols-2 gap-3">
          <label className="block text-sm">
            <span className="mb-1 block text-slate-600 dark:text-slate-300">状态</span>
            <select className={INPUT} value={status} onChange={(event) => setStatus(event.target.value as SourceStatus)}>
              {SOURCE_STATUSES.map((value) => (
                <option key={value} value={value}>{SOURCE_STATUS_LABELS[value]}</option>
              ))}
            </select>
          </label>
          <label className="block text-sm">
            <span className="mb-1 block text-slate-600 dark:text-slate-300">分类</span>
            <input className={INPUT} value={category} onChange={(event) => setCategory(event.target.value)} placeholder="jav / ltx" />
          </label>
        </div>
        <div className="grid grid-cols-2 gap-3">
          <label className="block text-sm">
            <span className="mb-1 block text-slate-600 dark:text-slate-300">类型</span>
            <select className={INPUT} value={kind} onChange={(event) => setKind(event.target.value)}>
              <option value="scraper">scraper</option>
              <option value="gate">gate</option>
              <option value="api">api</option>
              <option value="site">site</option>
            </select>
          </label>
          <label className="block text-sm">
            <span className="mb-1 block text-slate-600 dark:text-slate-300">权重</span>
            <input className={INPUT} type="number" min="0" max="10000" value={weight} onChange={(event) => setWeight(event.target.value)} />
          </label>
        </div>
        <label className="block text-sm">
          <span className="mb-1 block text-slate-600 dark:text-slate-300">探测地址（可选，http/https）</span>
          <input className={INPUT} value={checkUrl} onChange={(event) => setCheckUrl(event.target.value)} placeholder="https://example.com/health" />
        </label>
        <label className="flex items-center gap-2 text-sm text-slate-600 dark:text-slate-300">
          <input type="checkbox" checked={enabled} onChange={(event) => setEnabled(event.target.checked)} />
          启用定时探测
        </label>
        <label className="block text-sm">
          <span className="mb-1 block text-slate-600 dark:text-slate-300">说明</span>
          <textarea className={`${INPUT} min-h-20`} value={detail} onChange={(event) => setDetail(event.target.value)} maxLength={1000} placeholder="例如：过门成功，解析器待修" />
        </label>
        <label className="block text-sm">
          <span className="mb-1 block text-slate-600 dark:text-slate-300">耗时（毫秒，可选）</span>
          <input className={INPUT} type="number" min="0" value={latency} onChange={(event) => setLatency(event.target.value)} placeholder="例如 5750" />
        </label>
        {formError && <p className="rounded-xl bg-rose-50 p-3 text-xs text-rose-700 dark:bg-rose-950/50 dark:text-rose-300">{formError}</p>}
        <button type="submit" className={`${BTN_PRIMARY} w-full`} disabled={saving || !token}>{saving ? "保存中..." : "保存刮削源"}</button>
      </form>
    </div>
  );
}

type JavMagnetEntry = ReturnType<typeof parseJavMagnetEntries>[number];

function JavMagnetList({ magnets }: { magnets: JavMagnetEntry[] }) {
  const [expanded, setExpanded] = useState(false);
  const visible = expanded ? magnets : magnets.slice(0, 2);
  return (
    <div className="mt-2 rounded-xl border border-amber-200/70 bg-amber-50/60 p-2.5 dark:border-amber-900/60 dark:bg-amber-950/20">
      <p className="text-[11px] font-medium text-amber-700 dark:text-amber-300">磁力 / ed2k 链接（{magnets.length}）</p>
      <div className="mt-1.5 space-y-1.5">
        {visible.map((entry) => (
          <div key={entry.url} className="flex items-start justify-between gap-2 rounded-lg bg-white/70 px-2 py-1.5 dark:bg-slate-900/60">
            <div className="min-w-0 flex-1">
              <div className="flex flex-wrap items-center gap-1.5">
                <span className="shrink-0 rounded bg-slate-100 px-1.5 py-0.5 text-[10px] font-medium text-slate-600 dark:bg-slate-800 dark:text-slate-300">{entry.kind}</span>
                <span className="break-all font-mono text-[11px] text-slate-800 dark:text-slate-100">{entry.title}</span>
                {entry.tags.map((tag) => (
                  <span key={tag} className="shrink-0 rounded border border-amber-500/60 px-1.5 py-0.5 text-[10px] font-semibold text-amber-600 dark:text-amber-300">{tag}</span>
                ))}
              </div>
              <p className="mt-1 break-all font-mono text-[10px] text-slate-500 dark:text-slate-400">{entry.url}</p>
            </div>
            <button
              type="button"
              className="shrink-0 rounded-lg border border-slate-300 px-2 py-1 text-[10px] text-slate-600 hover:bg-slate-100 dark:border-slate-700 dark:text-slate-300 dark:hover:bg-slate-800"
              onClick={() => { void navigator.clipboard?.writeText(entry.url); }}
            >复制</button>
          </div>
        ))}
      </div>
      {magnets.length > 2 && (
        <button
          type="button"
          className="mt-2 w-full rounded-lg border border-amber-300/70 py-1 text-[11px] font-medium text-amber-700 hover:bg-amber-100/70 dark:border-amber-800 dark:text-amber-300 dark:hover:bg-amber-950/40"
          onClick={() => setExpanded((value) => !value)}
        >{expanded ? "收起" : `展开全部（共 ${magnets.length} 条）`}</button>
      )}
    </div>
  );
}

function JavReviewList({ reviews }: { reviews: JavReview[] }) {
  const [expanded, setExpanded] = useState(false);
  const visible = expanded ? reviews : reviews.slice(0, 3);
  return (
    <div className="mt-2 rounded-xl border border-slate-200 bg-slate-50/70 p-2.5 dark:border-slate-700 dark:bg-slate-950/40">
      <p className="text-[11px] font-medium text-slate-600 dark:text-slate-300">JavRanking 源站评论（{reviews.length}）</p>
      <div className="mt-1.5 space-y-2">
        {visible.map((review) => (
          <div key={review.id} className="rounded-lg border border-slate-200/70 bg-white/80 p-2 dark:border-slate-800 dark:bg-slate-900/60">
            <div className="flex flex-wrap items-center gap-x-2 gap-y-0.5 text-[11px] text-slate-500 dark:text-slate-400">
              <span className="font-medium text-slate-700 dark:text-slate-200">{review.author}</span>
              {review.rating !== null && <span className="text-amber-600 dark:text-amber-300">评分 {review.rating.toFixed(1)}</span>}
              {review.date && <span>{review.date}</span>}
              <span>赞 {review.likes}</span>
            </div>
            <p className="mt-1 whitespace-pre-wrap break-words text-xs leading-5 text-slate-700 dark:text-slate-200">{review.content}</p>
          </div>
        ))}
      </div>
      {reviews.length > 3 && (
        <button
          type="button"
          className="mt-2 w-full rounded-lg border border-slate-300 py-1 text-[11px] font-medium text-slate-600 hover:bg-slate-100 dark:border-slate-700 dark:text-slate-300 dark:hover:bg-slate-800"
          onClick={() => setExpanded((value) => !value)}
        >{expanded ? "收起评论" : `展开全部评论（共 ${reviews.length} 条）`}</button>
      )}
    </div>
  );
}

function JavStillList({ code, stills }: { code: string; stills: string[] }) {
  const [expanded, setExpanded] = useState(false);
  const visible = expanded ? stills : stills.slice(0, 4);
  return (
    <div className="mt-2">
      <p className="text-[11px] font-medium text-slate-500 dark:text-slate-400">
        JavRanking 剧照（{stills.length}）{stills.length > 4 ? " · 默认显示 4 张" : ""}
      </p>
      <div className="mt-1.5 grid grid-cols-2 gap-2 sm:grid-cols-4">
        {visible.map((url, index) => (
          <a
            key={`${code}-still-${index}`}
            href={url}
            target="_blank"
            rel="noreferrer"
            className="block h-24 w-full overflow-hidden rounded-lg border border-slate-200 bg-slate-100 dark:border-slate-700 dark:bg-slate-800"
            title={`查看第 ${index + 1} 张剧照`}
          >
            <img
              src={url}
              alt={`${code} 剧照 ${index + 1}`}
              className="h-full w-full object-cover"
              loading="lazy"
              referrerPolicy="no-referrer"
              onError={(event) => { event.currentTarget.style.display = "none"; }}
            />
          </a>
        ))}
      </div>
      {stills.length > 4 && (
        <button
          type="button"
          className="mt-2 w-full rounded-lg border border-slate-300 py-1 text-[11px] font-medium text-slate-600 hover:bg-slate-100 dark:border-slate-700 dark:text-slate-300 dark:hover:bg-slate-800"
          onClick={() => setExpanded((value) => !value)}
        >{expanded ? "收起" : `展开全部（共 ${stills.length} 张）`}</button>
      )}
    </div>
  );
}

function JavPanel({ token, reload }: { token: string; reload: () => void }) {
  const [queryDraft, setQueryDraft] = useState("");
  const [query, setQuery] = useState("");
  const [items, setItems] = useState<JavWork[]>([]);
  const [total, setTotal] = useState(0);
  const [loading, setLoading] = useState(false);
  const [listError, setListError] = useState("");
  const [fetchCodes, setFetchCodes] = useState("SSIS-001");
  const [fetchSource, setFetchSource] = useState("auto");
  const [fetching, setFetching] = useState(false);
  const [importText, setImportText] = useState("");
  const [saving, setSaving] = useState(false);
  const [formError, setFormError] = useState("");
  const [notice, setNotice] = useState("");
  const [refreshTick, setRefreshTick] = useState(0);
  const [queueCodes, setQueueCodes] = useState("");
  const [queueStats, setQueueStats] = useState<JavQueueStats | null>(null);
  const [queueItems, setQueueItems] = useState<JavQueueItem[]>([]);
  const [queueBusy, setQueueBusy] = useState(false);
  const [queueNotice, setQueueNotice] = useState("");

  useEffect(() => {
    let active = true;
    setLoading(true);
    setListError("");
    api.javWorks({ q: query, limit: 30 })
      .then((result) => {
        if (!active) return;
        setItems(result.items);
        setTotal(result.total);
      })
      .catch((error) => {
        if (active) setListError(errorText(error));
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => { active = false; };
  }, [query, refreshTick]);

  useEffect(() => {
    if (!token) {
      setQueueStats(null);
      setQueueItems([]);
      return;
    }
    let active = true;
    api.javQueue(token, 8)
      .then((result) => {
        if (!active) return;
        setQueueStats(result.stats);
        setQueueItems(result.items);
      })
      .catch(() => undefined);
    return () => { active = false; };
  }, [token, refreshTick]);

  const search = (event: FormEvent) => {
    event.preventDefault();
    setQuery(queryDraft.trim());
  };

  const fetchOnline = async (event: FormEvent) => {
    event.preventDefault();
    setFormError("");
    setNotice("");
    if (!token) {
      setFormError("请先在页面顶部登录管理后台。");
      return;
    }
    const codes = Array.from(new Set(
      fetchCodes.split(/[\s,，;；]+/).map((value) => value.trim()).filter(Boolean),
    ));
    if (codes.length === 0) {
      setFormError("请输入至少一个番号，例如 SSIS-001。");
      return;
    }
    if (codes.length > 10) {
      setFormError("单次最多抓取 10 个番号。");
      return;
    }
    const sources = fetchSource === "auto"
      ? undefined
      : fetchSource === "new3"
        ? ["javranking", "javplaypro", "123av"]
        : [fetchSource];
    setFetching(true);
    try {
      const result = await api.fetchJav(token, codes, sources);
      const failedText = result.failed.length
        ? `；失败 ${result.failed.length} 个：${result.failed.map((item) => `${item.code}（${item.error}）`).join("、")}`
        : "";
      const hitText = result.source_hits && result.source_hits !== result.fetched
        ? `；来源命中 ${result.source_hits} 条`
        : "";
      const sourceErrorText = result.source_errors && result.source_errors.length
        ? `；部分来源失败：${result.source_errors.map((item) => `${item.code}/${item.source_id}（${item.error}）`).join("、")}`
        : "";
      setNotice(`在线抓取完成：成功 ${result.fetched}/${result.requested} 条${hitText}${failedText}${sourceErrorText}`);
      setRefreshTick((value) => value + 1);
      reload();
    } catch (error) {
      setFormError(errorText(error));
    } finally {
      setFetching(false);
    }
  };

  const addQueue = async (event: FormEvent) => {
    event.preventDefault();
    setFormError("");
    setQueueNotice("");
    if (!token) {
      setFormError("请先在页面顶部登录管理后台。");
      return;
    }
    const codes = Array.from(new Set(
      queueCodes.split(/[\s,，;；]+/).map((value) => value.trim()).filter(Boolean),
    ));
    if (codes.length === 0) {
      setFormError("请输入要加入自动队列的番号，例如 SSIS-001。");
      return;
    }
    if (codes.length > 500) {
      setFormError("单次最多加入 500 个番号。");
      return;
    }
    setQueueBusy(true);
    try {
      const result = await api.enqueueJavQueue(token, { codes });
      setQueueNotice(`已加入自动队列 ${result.queued} 个番号；Cron 每 30 分钟自动抓取一批，也可点「立即同步队列」。`);
      setQueueCodes("");
      setRefreshTick((value) => value + 1);
    } catch (error) {
      setFormError(errorText(error));
    } finally {
      setQueueBusy(false);
    }
  };

  const importLtxQueue = async () => {
    setFormError("");
    setQueueNotice("");
    if (!token) {
      setFormError("请先在页面顶部登录管理后台。");
      return;
    }
    setQueueBusy(true);
    try {
      const result = await api.enqueueJavQueue(token, { from_ltx: true, limit: 100 });
      setQueueNotice(`已从 LTX 缓存导入 ${result.queued} 个番号到自动队列。`);
      setRefreshTick((value) => value + 1);
    } catch (error) {
      setFormError(errorText(error));
    } finally {
      setQueueBusy(false);
    }
  };

  const processQueueNow = async () => {
    setFormError("");
    setQueueNotice("");
    if (!token) {
      setFormError("请先在页面顶部登录管理后台。");
      return;
    }
    setQueueBusy(true);
    try {
      const result = await api.processJavQueue(token, 5);
      const failText = result.failed > 0
        ? `；失败：${result.items.filter((item) => !item.ok).map((item) => `${item.code}（${item.error}）`).join("、")}`
        : "";
      setQueueNotice(`立即同步完成：处理 ${result.processed} 个，成功 ${result.succeeded} 个，失败 ${result.failed} 个${failText}`);
      setRefreshTick((value) => value + 1);
      reload();
    } catch (error) {
      setFormError(errorText(error));
    } finally {
      setQueueBusy(false);
    }
  };

  const retryQueueFailed = async () => {
    setFormError("");
    setQueueNotice("");
    if (!token) {
      setFormError("请先在页面顶部登录管理后台。");
      return;
    }
    setQueueBusy(true);
    try {
      const result = await api.retryJavQueue(token);
      setQueueNotice(`已把 ${result.retried} 个失败项重置为待同步。`);
      setRefreshTick((value) => value + 1);
    } catch (error) {
      setFormError(errorText(error));
    } finally {
      setQueueBusy(false);
    }
  };

  const importWorks = async (event: FormEvent) => {
    event.preventDefault();
    setFormError("");
    setNotice("");
    if (!token) {
      setFormError("请先在页面顶部登录管理后台。");
      return;
    }
    let parsed: unknown;
    try {
      parsed = parseJsonText(importText);
    } catch (error) {
      setFormError(errorText(error));
      return;
    }
    const list = Array.isArray(parsed) ? parsed : [parsed];
    if (list.length === 0) {
      setFormError("请至少提供一条 JAV 元数据。");
      return;
    }
    setSaving(true);
    try {
      const result = await api.saveJavWorksBulk(token, list as JavWorkInput[]);
      setNotice(`已导入 ${result.saved} 条 JAV 元数据。`);
      setImportText("");
      setRefreshTick((value) => value + 1);
      reload();
    } catch (error) {
      setFormError(errorText(error));
    } finally {
      setSaving(false);
    }
  };

  const remove = async (code: string) => {
    if (!token || !window.confirm(`确定删除作品 ${code} 的元数据吗？`)) return;
    try {
      await api.deleteJavWork(token, code);
      setRefreshTick((value) => value + 1);
      reload();
    } catch (error) {
      setFormError(errorText(error));
    }
  };

  return (
    <div className="grid gap-6 lg:grid-cols-[1fr_380px]">
      <div className="space-y-3">
        <form onSubmit={search} className={`${CARD} flex flex-col gap-2 p-4 sm:flex-row`}>
          <input className={`${INPUT} flex-1`} value={queryDraft} onChange={(event) => setQueryDraft(event.target.value)} placeholder="按番号或标题搜索云端 JAV 元数据" />
          <button type="submit" className={BTN_PRIMARY}>搜索</button>
        </form>
        <div className="flex flex-wrap items-start justify-between gap-2 px-1 text-xs text-slate-500 dark:text-slate-400">
          <span className="shrink-0">已缓存 {total} 条 JAV 元数据作品（按番号可实时抓取 JavRanking 全站）；当前显示 {items.length} 条。</span>
          {notice && <span className="break-words text-blue-600 dark:text-blue-300">{notice}</span>}
        </div>
        {listError && <p className="rounded-xl bg-rose-50 p-3 text-xs text-rose-700 dark:bg-rose-950/50 dark:text-rose-300">{listError}</p>}
        {formError && <p className="rounded-xl bg-rose-50 p-3 text-xs text-rose-700 dark:bg-rose-950/50 dark:text-rose-300">{formError}</p>}
        {loading ? (
          <div className={`${CARD} p-8 text-center text-sm text-slate-500 dark:text-slate-400`}>正在加载 JAV 元数据...</div>
        ) : items.length === 0 ? (
          <div className={`${CARD} p-8 text-center text-sm text-slate-500 dark:text-slate-400`}>还没有匹配的 JAV 元数据，可在右侧在线抓取或粘贴 JSON 导入。</div>
        ) : (
          items.map((item) => {
            const magnets = parseJavMagnetEntries(item.payload);
            return (
            <article key={item.code} className={`${CARD} p-4`}>
              <div className="flex items-start gap-4">
                <div className="flex shrink-0 items-start justify-center self-start overflow-hidden rounded-xl border border-slate-200 bg-slate-100 dark:border-slate-700 dark:bg-slate-800">
                  {item.cover_url ? (
                    <img
                      src={item.cover_url}
                      alt={`${item.code} 封面`}
                      className="block h-auto w-auto max-h-60 max-w-[200px] object-contain"
                      loading="lazy"
                      referrerPolicy="no-referrer"
                      onError={(event) => { event.currentTarget.style.display = "none"; }}
                    />
                  ) : (
                    <span className="flex h-36 w-24 items-center justify-center px-1 text-center text-[11px] text-slate-400">暂无封面</span>
                  )}
                </div>
                <div className="min-w-0 flex-1">
                  <div className="flex items-start justify-between gap-3">
                    <div className="min-w-0">
                      <div className="flex flex-wrap items-center gap-2">
                        <h3 className="font-mono text-sm font-semibold text-blue-700 dark:text-blue-300">{item.code}</h3>
                        <span className="rounded-full bg-blue-50 px-2 py-0.5 text-[11px] text-blue-700 dark:bg-blue-950/50 dark:text-blue-300">来源 {item.source_id}</span>
                        {item.release_date && <span className="text-xs text-slate-400">{item.release_date}</span>}
                      </div>
                      <p className="mt-1 text-sm font-medium text-slate-900 dark:text-white">{item.title || "未填写标题"}</p>
                      {magnets.length > 0 && <JavMagnetList magnets={magnets} />}
                      {item.playback && item.playback.length > 0 && (
                        <p className="mt-1 break-all text-[11px] text-emerald-600 dark:text-emerald-400">
                          播放地址：{item.playback.map((entry) => `${entry.source_id}${entry.quality ? `（${entry.quality}）` : ""}`).join("、")}
                        </p>
                      )}
                      {Array.isArray(item.stills) && item.stills.length > 0 && (
                        <JavStillList code={item.code} stills={item.stills} />
                      )}
                      {Array.isArray(item.reviews) && item.reviews.length > 0 && (
                        <JavReviewList reviews={item.reviews} />
                      )}
                      <div className="mt-2 flex flex-wrap gap-1.5">
                        {item.actresses.map((actress) => (
                          <span key={actress} className="rounded-full bg-pink-50 px-2 py-0.5 text-xs text-pink-700 dark:bg-pink-950/50 dark:text-pink-300">{actress}</span>
                        ))}
                        {item.genres.map((genre) => (
                          <span key={genre} className="rounded-full bg-slate-100 px-2 py-0.5 text-xs text-slate-600 dark:bg-slate-800 dark:text-slate-300">{genre}</span>
                        ))}
                      </div>
                      <p className="mt-2 text-xs text-slate-500 dark:text-slate-400">
                        {item.studio || "未知片商"} · 更新于 {formatTime(item.updated_at)}
                        {item.expires_at ? ` · 缓存至 ${formatTime(item.expires_at)}` : ""}
                      </p>
                    </div>
                    {token && (
                      <button type="button" className={`${BTN_GHOST} shrink-0 text-rose-600`} onClick={() => remove(item.code)}>删除</button>
                    )}
                  </div>
                  {item.sources && item.sources.length > 1 && (
                    <div className="mt-3 border-t border-slate-200 pt-3 dark:border-slate-800">
                      <p className="text-[11px] font-medium text-slate-500 dark:text-slate-400">多来源记录（{item.sources.length}）</p>
                      <div className="mt-2 flex flex-wrap gap-2">
                        {item.sources.map((source) => (
                          <div key={`${item.code}-${source.source_id}`} className="flex items-center gap-2 rounded-xl border border-slate-200 bg-slate-50 p-1.5 pr-2 dark:border-slate-700 dark:bg-slate-800/60">
                            <div className="flex h-12 w-9 shrink-0 items-center justify-center overflow-hidden rounded-md bg-slate-200 dark:bg-slate-700">
                              {source.cover_url ? (
                                <img
                                  src={source.cover_url}
                                  alt={`${source.source_id} 封面`}
                                  className="h-full w-full object-cover"
                                  loading="lazy"
                                  referrerPolicy="no-referrer"
                                  onError={(event) => { event.currentTarget.style.display = "none"; }}
                                />
                              ) : null}
                            </div>
                            <div className="min-w-0">
                              <p className="text-xs font-medium text-slate-800 dark:text-slate-100">{source.source_id}</p>
                              <p className="max-w-[140px] truncate text-[11px] text-slate-500 dark:text-slate-400">
                                {source.play_url ? `播放地址 · ${source.source_id}` : (source.release_date || "封面已缓存")}
                              </p>
                            </div>
                          </div>
                        ))}
                      </div>
                    </div>
                  )}
                </div>
              </div>
            </article>
            );
          })
        )}
      </div>

      <div className="space-y-6">
        <form onSubmit={addQueue} className={`${CARD} space-y-4 p-5`}>
          <div className="flex items-start justify-between gap-2">
            <h2 className="text-base font-semibold text-slate-900 dark:text-white">自动同步队列</h2>
            <span className="shrink-0 rounded-full bg-blue-50 px-2 py-0.5 text-[11px] text-blue-700 dark:bg-blue-950/50 dark:text-blue-300">Cron 每 30 分钟</span>
          </div>
          {!token && <p className="rounded-xl bg-amber-50 p-3 text-xs text-amber-700 dark:bg-amber-950/50 dark:text-amber-300">当前为只读模式，请先在顶部登录管理后台后可管理自动队列。</p>}
          <p className="text-xs leading-5 text-slate-500 dark:text-slate-400">
            JAV 元数据全部来自 JavRanking 一个站。把番号加入队列后，云端 Cron 每 30 分钟自动抓取 5 个番号的 JavRanking 展示信息、分类、封面与剧照，无需守着页面；JavRanking 未收录的番号会记为失败并自动再试一次，不会回退其他站。播放线路与元数据独立，仍在打开详情时按需解析。也可一键从 LTX 缓存导入番号。
          </p>
          {queueStats && (
            <div className="grid grid-cols-4 gap-2 text-center text-[11px]">
              <div className="rounded-lg bg-blue-50 px-1 py-2 text-blue-700 dark:bg-blue-950/40 dark:text-blue-300"><div className="text-base font-semibold">{queueStats.pending}</div>待同步</div>
              <div className="rounded-lg bg-emerald-50 px-1 py-2 text-emerald-700 dark:bg-emerald-950/40 dark:text-emerald-300"><div className="text-base font-semibold">{queueStats.done}</div>已完成</div>
              <div className="rounded-lg bg-rose-50 px-1 py-2 text-rose-700 dark:bg-rose-950/40 dark:text-rose-300"><div className="text-base font-semibold">{queueStats.failed}</div>失败</div>
              <div className="rounded-lg bg-slate-100 px-1 py-2 text-slate-700 dark:bg-slate-800 dark:text-slate-300"><div className="text-base font-semibold">{queueStats.total}</div>总数</div>
            </div>
          )}
          <textarea
            className={`${INPUT} min-h-20 font-mono text-xs`}
            value={queueCodes}
            onChange={(event) => setQueueCodes(event.target.value)}
            placeholder="SSIS-001, PPPD-695, ...（逗号或空格分隔，最多 500 个）"
          />
          <div className="grid grid-cols-2 gap-2">
            <button type="submit" className={`${BTN_PRIMARY} w-full`} disabled={queueBusy || !token || !queueCodes.trim()}>{queueBusy ? "处理中..." : "加入自动队列"}</button>
            <button type="button" className={`${BTN_GHOST} w-full`} disabled={queueBusy || !token} onClick={importLtxQueue}>从 LTX 缓存导入</button>
            <button type="button" className={`${BTN_GHOST} w-full`} disabled={queueBusy || !token} onClick={processQueueNow}>立即同步队列</button>
            <button type="button" className={`${BTN_GHOST} w-full`} disabled={queueBusy || !token} onClick={retryQueueFailed}>重试失败项</button>
          </div>
          {queueNotice && <p className="break-words text-xs text-blue-600 dark:text-blue-300">{queueNotice}</p>}
          {queueItems.length > 0 && (
            <div className="space-y-1.5">
              <p className="text-[11px] font-medium text-slate-500 dark:text-slate-400">最近队列</p>
              {queueItems.slice(0, 8).map((item) => (
                <div key={item.code} className="flex items-center justify-between gap-2 rounded-lg bg-slate-50 px-2.5 py-1.5 text-[11px] dark:bg-slate-800/60" title={item.last_error || undefined}>
                  <span className="font-mono font-medium text-slate-800 dark:text-slate-100">{item.code}</span>
                  <span className={`text-right ${queueStatusClass(item.status)}`}>
                    {queueStatusLabel(item.status)}{item.source_id ? ` · ${item.source_id}` : ""}{item.status === "failed" ? ` · 第 ${item.attempts} 次` : ""}
                  </span>
                </div>
              ))}
            </div>
          )}
        </form>

        <form onSubmit={fetchOnline} className={`${CARD} space-y-4 p-5`}>
          <h2 className="text-base font-semibold text-slate-900 dark:text-white">立即抓取（指定番号）</h2>
          {!token && <p className="rounded-xl bg-amber-50 p-3 text-xs text-amber-700 dark:bg-amber-950/50 dark:text-amber-300">当前为只读模式，请先在顶部登录管理后台后可抓取。</p>}
          <p className="text-xs leading-5 text-slate-500 dark:text-slate-400">
            这里是手动立即抓取，适合临时抓一两个番号；想让后台自动拉取，请用上方「自动同步队列」。JavRanking 是唯一元数据来源（展示信息、分类、封面、剧照、磁力等）；JavPlayPro、123AV、JavDay、Jable 只作为独立播放源，不参与主元数据。自动模式会抓取 JavRanking 元数据，并并行尝试 JavPlayPro、123AV、JavDay、Jable 播放源；123AV 与 Jable 走 Cloudflare Browser Rendering 过门，连续批量抓取可能触发渲染限流。
          </p>
          <label className="block text-xs font-medium text-slate-600 dark:text-slate-300">
            抓取来源
            <select className={`${INPUT} mt-1.5`} value={fetchSource} onChange={(event) => setFetchSource(event.target.value)}>
              <option value="auto">自动（JavRanking 唯一元数据 + 四个独立播放源）</option>
              <option value="new3">新增三源全部抓取（JavRanking + JavPlayPro + 123AV）</option>
              <option value="javranking">JavRanking（唯一元数据：展示信息/分类/封面/剧照/磁力）</option>
              <option value="javplaypro">JavPlayPro（仅播放源）</option>
              <option value="123av">123AV（仅播放源，Browser Rendering 过门）</option>
              <option value="javday">JavDay（仅播放源）</option>
              <option value="jable">Jable（仅播放源，Browser Rendering 过门）</option>
            </select>
          </label>
          <textarea
            className={`${INPUT} min-h-24 font-mono text-xs`}
            value={fetchCodes}
            onChange={(event) => setFetchCodes(event.target.value)}
            placeholder="SSIS-001, PPPD-695, 300MIUM-001"
          />
          <button type="submit" className={`${BTN_PRIMARY} w-full`} disabled={fetching || !token || !fetchCodes.trim()}>
            {fetching ? "抓取中..." : "抓取并入库"}
          </button>
        </form>

        <form onSubmit={importWorks} className={`${CARD} space-y-4 p-5`}>
          <h2 className="text-base font-semibold text-slate-900 dark:text-white">导入 JAV 元数据</h2>
          {!token && <p className="rounded-xl bg-amber-50 p-3 text-xs text-amber-700 dark:bg-amber-950/50 dark:text-amber-300">当前为只读模式，请先在顶部登录管理后台后可导入。</p>}
          <p className="text-xs leading-5 text-slate-500 dark:text-slate-400">
            支持单个对象或数组，单次最多 200 条。可按番号、标题、演员、分类检索。
          </p>
          <textarea
            className={`${INPUT} min-h-48 font-mono text-xs`}
            value={importText}
            onChange={(event) => setImportText(event.target.value)}
            placeholder={'[{"code":"ABC-123","title":"示例标题","actresses":["演员A"],"genres":["剧情"],"studio":"片商","release_date":"2026-01-01","cover_url":"https://example.com/cover.jpg","stills":[],"source_id":"manual","payload":{}}]'}
          />
          <button type="submit" className={`${BTN_PRIMARY} w-full`} disabled={saving || !token || !importText.trim()}>{saving ? "导入中..." : "导入 JAV 元数据"}</button>
        </form>
      </div>
    </div>
  );
}

function LtxPanel({ token, reload }: { token: string; reload: () => void }) {
  const [queryDraft, setQueryDraft] = useState("");
  const [query, setQuery] = useState("");
  const [category, setCategory] = useState("");
  const [items, setItems] = useState<LtxItem[]>([]);
  const [total, setTotal] = useState(0);
  const [stats, setStats] = useState<LtxStats | null>(null);
  const [loading, setLoading] = useState(false);
  const [listError, setListError] = useState("");
  const [codeDraft, setCodeDraft] = useState("");
  const [loadingCode, setLoadingCode] = useState(false);
  const [syncingPublic, setSyncingPublic] = useState(false);
  const [syncingGated, setSyncingGated] = useState(false);
  const [refreshingHead, setRefreshingHead] = useState(false);
  const [importText, setImportText] = useState("");
  const [replace, setReplace] = useState(false);
  const [message, setMessage] = useState("manual import");
  const [saving, setSaving] = useState(false);
  const [formError, setFormError] = useState("");
  const [notice, setNotice] = useState("");
  const [refreshTick, setRefreshTick] = useState(0);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setListError("");
    Promise.allSettled([api.ltxItems({ q: query, category, limit: 30 }), api.ltxStats()])
      .then(([result, statResult]) => {
        if (!active) return;
        if (result.status === "fulfilled") {
          setItems(result.value.items);
          setTotal(result.value.total);
        }
        if (statResult.status === "fulfilled") setStats(statResult.value);
        const failed = [result, statResult].find((entry): entry is PromiseRejectedResult => entry.status === "rejected");
        if (failed) setListError(errorText(failed.reason));
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => { active = false; };
  }, [query, category, refreshTick]);

  const search = (event: FormEvent) => {
    event.preventDefault();
    setQuery(queryDraft.trim());
  };

  const syncPublic = async () => {
    if (!token) return;
    setSyncingPublic(true);
    setFormError("");
    setNotice("");
    try {
      const result = await api.syncLtxPublic(token, { fetch_details: true, max_details: 5 });
      setNotice(`云端同步完成：首页 ${result.homepage_items} 条，全量番号 ${result.sitemap_codes} 个，补充详情 ${result.details_fetched} 条，当前已缓存 ${result.active_items} 条。`);
      setRefreshTick((value) => value + 1);
      reload();
    } catch (error) {
      setFormError(errorText(error));
    } finally {
      setSyncingPublic(false);
    }
  };

  const refreshHead = async () => {
    if (!token) return;
    setRefreshingHead(true);
    setFormError("");
    setNotice("");
    try {
      const result = await api.refreshLtxHead(token);
      setNotice(`最新目录已刷新：抓取 ${result.fetched_items} 条，站点总数 ${result.total}，更新 ${result.upserted} 条。`);
      setRefreshTick((value) => value + 1);
      reload();
    } catch (error) {
      setFormError(errorText(error));
    } finally {
      setRefreshingHead(false);
    }
  };

  const syncGated = async () => {
    if (!token) return;
    setSyncingGated(true);
    setFormError("");
    setNotice("");
    try {
      const result = await api.syncLtxGated(token, { max_pages: 20 });
      setNotice(
        result.complete
          ? `全量对账完成：共 ${result.total} 条，上架 ${result.active_items} 条，本次更新 ${result.upserted} 条。`
          : `全量对账进行中：${result.offset}/${result.total}，本次更新 ${result.upserted} 条，可再次点击继续。`,
      );
      setRefreshTick((value) => value + 1);
      reload();
    } catch (error) {
      setFormError(errorText(error));
    } finally {
      setSyncingGated(false);
    }
  };

  const loadLtxCode = async (event: FormEvent) => {
    event.preventDefault();
    setFormError("");
    setNotice("");
    const code = codeDraft.trim();
    if (!code) {
      setFormError("请输入 LTX 番号，例如 SSNI-644。");
      return;
    }
    setLoadingCode(true);
    try {
      const result = await api.ltxItem(code, true);
      setNotice(result.fetched
        ? `已从 LTX 官网抓取并缓存 ${result.item.code}。`
        : `已读取云端缓存 ${result.item.code}${result.stale ? "（官网刷新失败，返回旧缓存）" : ""}。`);
      setRefreshTick((value) => value + 1);
      reload();
    } catch (error) {
      setFormError(errorText(error));
    } finally {
      setLoadingCode(false);
    }
  };

  const importItems = async (event: FormEvent) => {
    event.preventDefault();
    setFormError("");
    setNotice("");
    if (!token) {
      setFormError("请先在页面顶部登录管理后台。");
      return;
    }
    let parsed: unknown;
    try {
      parsed = parseJsonText(importText);
    } catch (error) {
      setFormError(errorText(error));
      return;
    }
    let input: LtxBulkInput;
    if (Array.isArray(parsed)) {
      input = { items: parsed as LtxItemInput[], replace, message };
    } else if (parsed && typeof parsed === "object" && Array.isArray((parsed as { items?: unknown }).items)) {
      const object = parsed as { items: LtxItemInput[]; replace?: boolean; message?: string };
      input = {
        items: object.items,
        replace: replace || object.replace === true,
        message: message || object.message || "manual import",
      };
    } else if (parsed && typeof parsed === "object" && "item_id" in parsed) {
      input = { items: [parsed as LtxItemInput], replace, message };
    } else {
      setFormError("请提供 LTX 条目对象、数组，或包含 items 数组的快照对象。");
      return;
    }
    if (input.items.length === 0) {
      setFormError("请至少提供一条 LTX 数据。");
      return;
    }
    if (input.replace && input.items.length > 200) {
      setFormError("全量快照单次最多 200 条。");
      return;
    }
    setSaving(true);
    try {
      const result = await api.saveLtxItems(token, input);
      setNotice(`已导入 ${result.saved} 条 LTX 数据${result.deactivated ? `，下架 ${result.deactivated} 条` : ""}。`);
      setImportText("");
      setRefreshTick((value) => value + 1);
      reload();
    } catch (error) {
      setFormError(errorText(error));
    } finally {
      setSaving(false);
    }
  };

  const remove = async (itemId: string) => {
    if (!token || !window.confirm(`确定删除 LTX 条目 ${itemId} 吗？`)) return;
    try {
      await api.deleteLtxItem(token, itemId);
      setRefreshTick((value) => value + 1);
      reload();
    } catch (error) {
      setFormError(errorText(error));
    }
  };

  const categories = stats?.categories ?? [];

  return (
    <div className="grid gap-6 lg:grid-cols-[1fr_380px]">
      <div className="space-y-3">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <p className="text-sm text-slate-500 dark:text-slate-400">云端自动刷新站点最新条目与总数；打开详情时按需领取磁力 / ed2k，封面统一走云端缓存代理。</p>
          {token && (
            <div className="flex flex-wrap gap-2">
              <button type="button" className={BTN_GHOST} onClick={refreshHead} disabled={refreshingHead}>
                {refreshingHead ? "刷新中..." : "刷新最新目录"}
              </button>
              <button type="button" className={BTN_GHOST} onClick={syncGated} disabled={syncingGated}>
                {syncingGated ? "对账中..." : "全量对账"}
              </button>
              <button type="button" className={BTN_GHOST} onClick={syncPublic} disabled={syncingPublic}>
                {syncingPublic ? "同步中..." : "公开目录兜底"}
              </button>
            </div>
          )}
        </div>
        <div className="grid gap-3 sm:grid-cols-4">
          <div className={`${CARD} p-4`}>
            <div className="text-xs text-slate-500 dark:text-slate-400">已缓存条目</div>
            <div className="mt-1 text-2xl font-semibold text-slate-900 dark:text-white">{stats?.items ?? 0}</div>
          </div>
          <div className={`${CARD} p-4`}>
            <div className="text-xs text-slate-500 dark:text-slate-400">当前上架</div>
            <div className="mt-1 text-2xl font-semibold text-slate-900 dark:text-white">{stats?.active_items ?? 0}</div>
          </div>
          <div className={`${CARD} p-4`}>
            <div className="text-xs text-slate-500 dark:text-slate-400">全量番号</div>
            <div className="mt-1 text-2xl font-semibold text-slate-900 dark:text-white">{stats?.catalog_codes ?? 0}</div>
            <div className="mt-1 text-xs text-slate-400">{formatTime(stats?.catalog_synced_at)}</div>
          </div>
          <div className={`${CARD} p-4`}>
            <div className="text-xs text-slate-500 dark:text-slate-400">链接已就绪 / 领取配额</div>
            <div className="mt-1 text-2xl font-semibold text-slate-900 dark:text-white">{stats?.links_ready_items ?? 0}</div>
            <div className="mt-1 text-xs text-slate-400">
              {stats?.link_quota
                ? stats.link_quota.pool
                  ? `账号池 ${stats.link_quota.accounts_usable ?? 0}/${stats.link_quota.accounts_total ?? 0} 可用，剩余 ${stats.link_quota.remaining ?? 0}/${stats.link_quota.limit ?? 0}`
                  : `今日 ${stats.link_quota.used ?? 0}/${stats.link_quota.limit ?? 0}，剩余 ${stats.link_quota.remaining ?? 0}`
                : "尚未领取链接"}
            </div>
          </div>
        </div>

        {notice && <p className="rounded-xl bg-blue-50 p-3 text-sm text-blue-700 dark:bg-blue-950/50 dark:text-blue-300">{notice}</p>}
        {listError && <p className="rounded-xl bg-rose-50 p-3 text-xs text-rose-700 dark:bg-rose-950/50 dark:text-rose-300">{listError}</p>}
        {formError && <p className="rounded-xl bg-rose-50 p-3 text-xs text-rose-700 dark:bg-rose-950/50 dark:text-rose-300">{formError}</p>}

        <form onSubmit={loadLtxCode} className={`${CARD} flex flex-col gap-2 p-4 sm:flex-row`}>
          <input
            className={`${INPUT} flex-1 font-mono`}
            value={codeDraft}
            onChange={(event) => setCodeDraft(event.target.value)}
            placeholder="输入 LTX 番号，从官网读取或刷新详情缓存（如 SSNI-644）"
          />
          <button type="submit" className={BTN_GHOST} disabled={loadingCode || !codeDraft.trim()}>
            {loadingCode ? "读取中..." : "读取 / 刷新详情"}
          </button>
        </form>

        <form onSubmit={search} className={`${CARD} flex flex-col gap-2 p-4 sm:flex-row`}>
          <input className={`${INPUT} flex-1`} value={queryDraft} onChange={(event) => setQueryDraft(event.target.value)} placeholder="按标题、番号或条目 ID 搜索 LTX 目录" />
          <select className={`${INPUT} sm:w-40`} value={category} onChange={(event) => setCategory(event.target.value)}>
            <option value="">全部分类</option>
            {categories.map((item) => (
              <option key={item.category || "__empty"} value={item.category}>{item.category || "未分类"}（{item.count}）</option>
            ))}
          </select>
          <button type="submit" className={BTN_PRIMARY}>搜索</button>
        </form>
        <div className="flex flex-wrap items-center justify-between gap-2 px-1 text-xs text-slate-500 dark:text-slate-400">
          <span>共 {total} 条上架中的 LTX 缓存；当前显示 {items.length} 条。</span>
        </div>
        {loading ? (
          <div className={`${CARD} p-8 text-center text-sm text-slate-500 dark:text-slate-400`}>正在加载 LTX 目录...</div>
        ) : items.length === 0 ? (
          <div className={`${CARD} p-8 text-center text-sm text-slate-500 dark:text-slate-400`}>还没有匹配的 LTX 条目，可点击“云端同步 LTX”或按番号读取详情。</div>
        ) : (
          items.map((item) => (
            <article key={item.item_id} className={`${CARD} p-4`}>
              <div className="flex items-start justify-between gap-3">
                {item.cover_url && (
                  <img
                    src={item.cover_url}
                    alt={item.title}
                    loading="lazy"
                    className="h-28 w-20 shrink-0 rounded-lg object-cover"
                  />
                )}
                <div className="min-w-0 flex-1">
                  <div className="flex flex-wrap items-center gap-2">
                    <h3 className="text-sm font-medium text-slate-900 dark:text-white">{item.title}</h3>
                    {item.category && <span className="rounded-full bg-indigo-50 px-2 py-0.5 text-xs text-indigo-700 dark:bg-indigo-950/50 dark:text-indigo-300">{item.category}</span>}
                    {item.code && <span className="font-mono text-xs text-blue-700 dark:text-blue-300">{item.code}</span>}
                  </div>
                  <p className="mt-1 font-mono text-xs text-slate-400">{item.item_id}</p>
                  <div className="mt-2 flex flex-wrap gap-1.5">
                    {item.actresses.map((actress) => (
                      <span key={actress} className="rounded-full bg-pink-50 px-2 py-0.5 text-xs text-pink-700 dark:bg-pink-950/50 dark:text-pink-300">{actress}</span>
                    ))}
                    {item.tags.map((tag) => (
                      <span key={tag} className="rounded-full bg-slate-100 px-2 py-0.5 text-xs text-slate-600 dark:bg-slate-800 dark:text-slate-300">{tag}</span>
                    ))}
                  </div>
                  <p className="mt-2 text-xs text-slate-500 dark:text-slate-400">
                    {[item.magnet ? "磁力" : "", item.ed2k ? "ed2k" : "", item.detail_url ? "详情链接" : "", item.cover_url ? "封面" : ""].filter(Boolean).join(" · ") || "无外链"}
                    {" · "}更新于 {formatTime(item.updated_at)}
                    {item.published_at ? ` · 发布 ${formatTime(item.published_at)}` : ""}
                  </p>
                </div>
                {token && (
                  <button type="button" className={`${BTN_GHOST} shrink-0 text-rose-600`} onClick={() => remove(item.item_id)}>删除</button>
                )}
              </div>
            </article>
          ))
        )}
      </div>

      <form onSubmit={importItems} className={`${CARD} h-fit space-y-4 p-5`}>
        <h2 className="text-base font-semibold text-slate-900 dark:text-white">导入 LTX 目录</h2>
        {!token && <p className="rounded-xl bg-amber-50 p-3 text-xs text-amber-700 dark:bg-amber-950/50 dark:text-amber-300">当前为只读模式，请先在顶部登录管理后台后可导入。</p>}
        <p className="text-xs leading-5 text-slate-500 dark:text-slate-400">
          支持条目对象、数组，或 {"{ items, replace, message }"} 快照对象，单次最多 200 条。勾选全量快照时，本次未包含的旧条目会自动下架。
        </p>
        <textarea
          className={`${INPUT} min-h-64 font-mono text-xs`}
          value={importText}
          onChange={(event) => setImportText(event.target.value)}
          placeholder={'{"items":[{"item_id":"ltx-001","code":"ABC-123","title":"示例条目","category":"分类","actresses":["演员A"],"tags":["标签"],"cover_url":"https://example.com/cover.jpg","detail_url":"https://example.com/item","magnet":"magnet:?xt=...","ed2k":"ed2k://...","published_at":1798430253000,"payload":{}}],"replace":true,"message":"LTX 全量同步"}'}
        />
        <div className="grid gap-3 sm:grid-cols-[1fr_auto] sm:items-end">
          <label className="block text-sm">
            <span className="mb-1 block text-slate-600 dark:text-slate-300">同步说明</span>
            <input className={INPUT} value={message} onChange={(event) => setMessage(event.target.value)} maxLength={500} />
          </label>
          <label className="flex items-center gap-2 pb-2 text-sm text-slate-600 dark:text-slate-300">
            <input type="checkbox" checked={replace} onChange={(event) => setReplace(event.target.checked)} />
            全量快照
          </label>
        </div>
        <button type="submit" className={`${BTN_PRIMARY} w-full`} disabled={saving || !token || !importText.trim()}>{saving ? "导入中..." : "导入 LTX 目录"}</button>
      </form>
    </div>
  );
}

function ConfigPanel({ token, entries, reload }: { token: string; entries: { key: string; value: string; updated_at: number }[]; reload: () => void }) {
  const [key, setKey] = useState("");
  const [value, setValue] = useState("");
  const [saving, setSaving] = useState(false);
  const [formError, setFormError] = useState("");

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    if (!token) {
      setFormError("请先在页面顶部登录管理后台。");
      return;
    }
    setSaving(true);
    setFormError("");
    try {
      await api.saveConfig(token, key.trim(), value);
      setKey("");
      setValue("");
      reload();
    } catch (error) {
      setFormError(errorText(error));
    } finally {
      setSaving(false);
    }
  };

  const remove = async (configKey: string) => {
    if (!token || !window.confirm(`确定删除配置“${configKey}”吗？`)) return;
    try {
      await api.deleteConfig(token, configKey);
      reload();
    } catch (error) {
      setFormError(errorText(error));
    }
  };

  return (
    <div className="grid gap-6 lg:grid-cols-[1fr_360px]">
      <div className="space-y-3">
        {entries.length === 0 ? (
          <div className={`${CARD} p-8 text-center text-sm text-slate-500 dark:text-slate-400`}>还没有云端配置。</div>
        ) : (
          entries.map((entry) => (
            <div key={entry.key} className={`${CARD} p-4`}>
              <div className="flex items-start justify-between gap-3">
                <div className="min-w-0">
                  <h3 className="font-mono text-sm font-medium text-slate-900 dark:text-white">{entry.key}</h3>
                  <p className="mt-2 break-all whitespace-pre-wrap text-sm text-slate-600 dark:text-slate-300">{entry.value}</p>
                </div>
                {token && (
                  <div className="flex shrink-0 gap-2">
                    <button type="button" className={BTN_GHOST} onClick={() => { setKey(entry.key); setValue(entry.value); }}>编辑</button>
                    <button type="button" className={`${BTN_GHOST} text-rose-600`} onClick={() => remove(entry.key)}>删除</button>
                  </div>
                )}
              </div>
            </div>
          ))
        )}
      </div>
      <form onSubmit={submit} className={`${CARD} h-fit space-y-4 p-5`}>
        <h2 className="text-base font-semibold text-slate-900 dark:text-white">新增 / 更新配置</h2>
        {!token && <p className="rounded-xl bg-amber-50 p-3 text-xs text-amber-700 dark:bg-amber-950/50 dark:text-amber-300">当前为只读模式，请先在顶部登录管理后台后可编辑。</p>}
        <label className="block text-sm">
          <span className="mb-1 block text-slate-600 dark:text-slate-300">配置名</span>
          <input className={INPUT} value={key} onChange={(event) => setKey(event.target.value)} placeholder="例如 scan.max_concurrency" required />
        </label>
        <label className="block text-sm">
          <span className="mb-1 block text-slate-600 dark:text-slate-300">配置值</span>
          <textarea className={`${INPUT} min-h-24`} value={value} onChange={(event) => setValue(event.target.value)} placeholder="例如 8" required />
        </label>
        {formError && <p className="rounded-xl bg-rose-50 p-3 text-xs text-rose-700 dark:bg-rose-950/50 dark:text-rose-300">{formError}</p>}
        <button type="submit" className={`${BTN_PRIMARY} w-full`} disabled={saving || !token}>{saving ? "保存中..." : "保存配置"}</button>
      </form>
    </div>
  );
}

export default function App() {
  const {
    tab, setTab, token, setToken, adminEmail, setAdminEmail, health, setHealth, announcements, setAnnouncements,
    sources, setSources, configs, setConfigs, javCount, setJavCount, ltxCount, setLtxCount,
    loading, setLoading, error, setError,
  } = useAppStore();
  const [emailDraft, setEmailDraft] = useState("1802230779@qq.com");
  const [passwordDraft, setPasswordDraft] = useState("");
  const [authBusy, setAuthBusy] = useState(false);
  const [authNotice, setAuthNotice] = useState("");
  const [reloadTick, setReloadTick] = useState(0);
  const reload = () => setReloadTick((value) => value + 1);

  useEffect(() => {
    let active = true;
    async function load() {
      setLoading(true);
      setError("");
      try {
        // 健康检查与数据接口解耦：D1 配额/统计接口偶发 500 时仍显示"云端已连接"，
        // 不再因为 Promise.all 一处失败就把整个后台误判为未连接。
        const healthData = await api.health();
        if (!active) return;
        setHealth(healthData);
        const settled = await Promise.allSettled([api.sources(), api.config(), api.javStats(), api.ltxStats()]);
        if (!active) return;
        const firstRejected = settled.find((item): item is PromiseRejectedResult => item.status === "rejected");
        if (firstRejected) setError(errorText(firstRejected.reason));
        const publicSources = settled[0].status === "fulfilled" ? settled[0].value : null;
        if (settled[1].status === "fulfilled") setConfigs(settled[1].value);
        if (settled[2].status === "fulfilled") setJavCount(settled[2].value.works);
        if (settled[3].status === "fulfilled") setLtxCount(settled[3].value.items);

        const activeToken = token.trim();
        let sourceItems: SourceHealth[] | null = publicSources;
        let announcementItems: Announcement[];
        if (activeToken) {
          try {
            const [adminSourceItems, adminAnnouncementItems] = await Promise.all([
              api.adminSources(activeToken),
              api.adminAnnouncements(activeToken),
            ]);
            if (!active) return;
            sourceItems = adminSourceItems;
            announcementItems = adminAnnouncementItems;
          } catch (tokenError) {
            if (!active) return;
            if (tokenError instanceof ApiError && tokenError.status === 401) {
              setToken("");
              setAdminEmail("");
              setAuthNotice("登录已过期，请重新登录。");
            } else {
              setError(errorText(tokenError));
            }
            announcementItems = await api.announcements();
          }
        } else {
          announcementItems = await api.announcements();
        }
        if (!active) return;
        if (sourceItems) setSources(sourceItems);
        setAnnouncements(announcementItems);
      } catch (loadError) {
        if (active) setError(errorText(loadError));
      } finally {
        if (active) setLoading(false);
      }
    }
    void load();
    return () => { active = false; };
  }, [token, reloadTick, setAdminEmail, setAnnouncements, setConfigs, setError, setHealth, setJavCount, setLtxCount, setLoading, setSources, setToken]);

  const handleLogin = async (event: FormEvent) => {
    event.preventDefault();
    if (authBusy) return;
    setAuthBusy(true);
    setAuthNotice("");
    setError("");
    try {
      const session = await api.login(emailDraft.trim(), passwordDraft);
      setToken(session.token);
      setAdminEmail(session.email);
      setPasswordDraft("");
    } catch (loginError) {
      if (loginError instanceof ApiError && loginError.status === 401) {
        setAuthNotice("邮箱或密码不正确，请重新输入。");
      } else {
        setAuthNotice(errorText(loginError));
      }
    } finally {
      setAuthBusy(false);
    }
  };

  const handleLogout = () => {
    setToken("");
    setAdminEmail("");
    setPasswordDraft("");
    setAuthNotice("");
  };

  return (
    <div className="min-h-screen bg-slate-50 text-slate-900 dark:bg-slate-950 dark:text-slate-100">
      <header className="border-b border-slate-200 bg-white/90 backdrop-blur dark:border-slate-800 dark:bg-slate-900/90">
        <div className="mx-auto flex max-w-6xl flex-col gap-4 px-4 py-5 sm:px-6 lg:flex-row lg:items-center lg:justify-between">
          <div>
            <h1 className="text-xl font-semibold tracking-tight">MOM 云后台</h1>
            <p className="mt-1 text-sm text-slate-500 dark:text-slate-400">公告、配置、源状态、JAV 元数据与 LTX 目录，一处管理；MOM 原生 App 继续本地优先。</p>
          </div>
          <div className="flex flex-wrap items-center gap-2">
            <span className={`inline-flex items-center gap-1.5 rounded-full px-3 py-1 text-xs font-medium ${health ? "bg-emerald-100 text-emerald-700 dark:bg-emerald-950 dark:text-emerald-300" : "bg-rose-100 text-rose-700 dark:bg-rose-950 dark:text-rose-300"}`}>
              <span className={`h-2 w-2 rounded-full ${health ? "bg-emerald-500" : "bg-rose-500"}`} />
              {health ? "云端已连接" : "云端未连接"}
            </span>
            <span className="text-xs text-slate-400">v{health?.version ?? "0.11.12"}</span>
          </div>
        </div>
      </header>

      <main className="mx-auto max-w-6xl space-y-5 px-4 py-5 sm:px-6">
        <div className={`${CARD} p-4`}>
          {token ? (
            <div className="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
              <div className="flex items-center gap-2 text-sm text-slate-700 dark:text-slate-200">
                <span className="h-2 w-2 rounded-full bg-emerald-500" />
                已登录管理后台{adminEmail ? `：${adminEmail}` : ""}
              </div>
              <button type="button" className={BTN_GHOST} onClick={handleLogout}>退出登录</button>
            </div>
          ) : (
            <form className="flex flex-col gap-3 lg:flex-row lg:items-center" onSubmit={handleLogin}>
              <div className="shrink-0 text-sm font-medium text-slate-700 dark:text-slate-200">管理员登录</div>
              <input
                className={`${INPUT} flex-1`}
                type="email"
                autoComplete="username"
                value={emailDraft}
                onChange={(event) => setEmailDraft(event.target.value)}
                placeholder="管理员邮箱"
              />
              <input
                className={`${INPUT} flex-1`}
                type="password"
                autoComplete="current-password"
                value={passwordDraft}
                onChange={(event) => setPasswordDraft(event.target.value)}
                placeholder="密码"
              />
              <button type="submit" className={BTN_PRIMARY} disabled={authBusy || !emailDraft.trim() || !passwordDraft}>
                {authBusy ? "登录中..." : "登录"}
              </button>
            </form>
          )}
          {authNotice && <p className="mt-2 text-xs text-rose-600 dark:text-rose-400">{authNotice}</p>}
        </div>

        <nav className="flex gap-1 overflow-x-auto rounded-2xl bg-slate-200/60 p-1 dark:bg-slate-900">
          {TABS.map((item) => (
            <button
              key={item.id}
              type="button"
              onClick={() => setTab(item.id)}
              className={`whitespace-nowrap rounded-xl px-4 py-2 text-sm font-medium transition ${tab === item.id ? "bg-white text-slate-900 shadow-sm dark:bg-slate-800 dark:text-white" : "text-slate-600 hover:text-slate-900 dark:text-slate-300 dark:hover:text-white"}`}
            >
              {item.label}
            </button>
          ))}
        </nav>

        {loading && <div className="rounded-xl bg-blue-50 px-4 py-3 text-sm text-blue-700 dark:bg-blue-950/50 dark:text-blue-300">正在加载云端数据...</div>}
        {error && (
          <div className="flex items-start justify-between gap-3 rounded-xl bg-rose-50 px-4 py-3 text-sm text-rose-700 dark:bg-rose-950/50 dark:text-rose-300">
            <span>{error}</span>
            <button type="button" className="shrink-0 font-medium underline" onClick={reload}>重试</button>
          </div>
        )}

        {tab === "overview" && <OverviewPanel onNavigate={setTab} />}
        {tab === "announcements" && <AnnouncementsPanel token={token} items={announcements} reload={reload} />}
        {tab === "sources" && <SourcesPanel token={token} items={sources} reload={reload} />}
        {tab === "jav" && <JavPanel token={token} reload={reload} />}
        {tab === "ltx" && <LtxPanel token={token} reload={reload} />}
        {tab === "ltxHighlights" && <LtxHighlightsPanel token={token} />}
        {tab === "config" && <ConfigPanel token={token} entries={configs} reload={reload} />}

        <footer className="pt-2 text-center text-xs text-slate-400">
          MOM-Cloud 管理公告、配置、源状态、JAV 元数据与 LTX 目录；115 扫描、云播、下载和本地播放仍在设备端完成。
        </footer>
      </main>
    </div>
  );
}