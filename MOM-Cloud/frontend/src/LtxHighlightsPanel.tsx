import { useEffect, useRef, useState, type ReactNode } from "react";
import { api, ApiError } from "./api";
import type { LtxHighlightItem, LtxHighlightListResponse, LtxHighlightResource } from "./types";

const CARD = "rounded-2xl border border-slate-200 bg-white shadow-sm dark:border-slate-800 dark:bg-slate-900";
const BTN_PRIMARY = "rounded-xl bg-blue-600 px-4 py-2 text-sm font-medium text-white transition hover:bg-blue-700 disabled:cursor-not-allowed disabled:opacity-50";
const BTN_GHOST = "rounded-xl border border-slate-300 px-3 py-1.5 text-sm text-slate-700 transition hover:bg-slate-100 disabled:cursor-not-allowed disabled:opacity-50 dark:border-slate-700 dark:text-slate-200 dark:hover:bg-slate-800";

function errorText(error: unknown): string {
  const message = error instanceof ApiError || error instanceof Error ? error.message : "";
  if (message === "D1_DAILY_WRITE_LIMIT") return "Cloudflare D1 今日写入额度已用完，云端将在北京时间次日 08:00 自动恢复写入。";
  if (message === "JAVCOSMOS_COOKIE_NOT_CONFIGURED") return "云端尚未配置 javcosmos 登录 Cookie，暂时只能同步封面 / 剧照，磁力与 ed2k 为空。";
  if (message === "JAVCOSMOS_AUTH_REFRESH_FAILED" || message === "JAVCOSMOS_LOGIN_REQUIRED") return "javcosmos 登录态已失效，请更新云端 JAVCOSMOS_COOKIE 后重试。";
  return message || "请求失败";
}

function formatTime(ms: number | null | undefined): string {
  if (!ms) return "尚未同步";
  return new Date(ms).toLocaleString("zh-CN", { hour12: false });
}

function typeLabel(type: string): string {
  if (type === "magnet") return "磁力";
  if (type === "ed2k") return "ed2k";
  return type || "链接";
}

function Tag({ children, tone = "slate" }: { children: ReactNode; tone?: "slate" | "blue" | "amber" | "emerald" }) {
  const styles: Record<string, string> = {
    slate: "bg-slate-100 text-slate-600 dark:bg-slate-800 dark:text-slate-300",
    blue: "bg-blue-100 text-blue-700 dark:bg-blue-950 dark:text-blue-300",
    amber: "bg-amber-100 text-amber-700 dark:bg-amber-950 dark:text-amber-300",
    emerald: "bg-emerald-100 text-emerald-700 dark:bg-emerald-950 dark:text-emerald-300",
  };
  return <span className={`inline-flex items-center rounded-full px-2 py-0.5 text-[11px] font-medium ${styles[tone]}`}>{children}</span>;
}

function ResourceRow({ resource }: { resource: LtxHighlightResource }) {
  const [copied, setCopied] = useState(false);
  async function copy() {
    try {
      await navigator.clipboard.writeText(resource.link);
      setCopied(true);
      window.setTimeout(() => setCopied(false), 1500);
    } catch {
      setCopied(false);
    }
  }
  return (
    <div className="rounded-xl border border-slate-200 bg-slate-50 px-3 py-2 text-xs dark:border-slate-800 dark:bg-slate-950/60">
      <div className="flex flex-wrap items-center gap-1.5">
        <span className={`rounded-md px-1.5 py-0.5 font-semibold ${resource.type === "magnet" ? "bg-blue-600 text-white" : "bg-emerald-600 text-white"}`}>
          {typeLabel(resource.type)}
        </span>
        {resource.is_ltx && <Tag tone="amber">LTX 第一顺位</Tag>}
        {resource.owner && <span className="font-medium text-slate-700 dark:text-slate-200">{resource.owner}</span>}
        {resource.size_text && <span className="text-slate-500 dark:text-slate-400">{resource.size_text}</span>}
        {resource.tags.filter((tag) => tag !== "ltx").map((tag) => <Tag key={tag}>{tag}</Tag>)}
        <span className="ml-auto flex items-center gap-2">
          <button type="button" onClick={() => void copy()} className="rounded-lg border border-slate-300 px-2 py-0.5 text-[11px] font-medium text-slate-600 hover:bg-white dark:border-slate-700 dark:text-slate-300 dark:hover:bg-slate-800">
            {copied ? "已复制" : "复制链接"}
          </button>
        </span>
      </div>
      <p className="mt-1.5 break-all font-mono text-[11px] leading-relaxed text-slate-500 dark:text-slate-400">{resource.link}</p>
    </div>
  );
}

function HighlightCard({ item, expanded, onToggle, onRefreshLinks, refreshing }: {
  item: LtxHighlightItem;
  expanded: boolean;
  onToggle: () => void;
  onRefreshLinks: () => void;
  refreshing: boolean;
}) {
  const ltxResources = item.resources.filter((resource) => resource.is_ltx || resource.tags.includes("ltx"));
  const otherResources = item.resources.filter((resource) => !(resource.is_ltx || resource.tags.includes("ltx")));
  return (
    <div className={`${CARD} overflow-hidden`}>
      <div className="flex flex-col gap-4 p-4 sm:flex-row">
        <div className="relative w-full shrink-0 overflow-hidden rounded-xl bg-slate-100 sm:w-44 dark:bg-slate-800">
          {item.cover_url ? (
            <img src={item.cover_url} alt={`${item.code} 封面`} className="aspect-[3/2] w-full object-cover sm:aspect-[3/4]" loading="lazy" />
          ) : (
            <div className="flex aspect-[3/2] w-full items-center justify-center text-xs text-slate-400 sm:aspect-[3/4]">暂无封面</div>
          )}
          <span className="absolute left-2 top-2 rounded-lg bg-amber-400 px-2 py-0.5 text-xs font-bold text-slate-900 shadow">
            {item.score ? item.score.toFixed(1) : "--"} 分
          </span>
        </div>

        <div className="min-w-0 flex-1">
          <div className="flex flex-wrap items-center gap-2">
            <span className="rounded-lg bg-slate-900 px-2 py-0.5 text-xs font-bold text-white dark:bg-white dark:text-slate-900">{item.code}</span>
            <Tag tone="blue">ltx</Tag>
            {item.has_subtitles && <Tag tone="emerald">中文字幕</Tag>}
            <Tag tone="amber">{item.owner}</Tag>
            <span className="text-xs text-slate-500 dark:text-slate-400">#{item.work_id}</span>
            {item.release_date && <span className="text-xs text-slate-500 dark:text-slate-400">{item.release_date}</span>}
            {item.duration_minutes > 0 && <span className="text-xs text-slate-500 dark:text-slate-400">{item.duration_minutes} 分钟</span>}
          </div>
          <h3 className="mt-2 text-sm font-semibold leading-relaxed text-slate-900 dark:text-slate-100">{item.title || item.title_ja}</h3>
          {item.title_ja && item.title !== item.title_ja && (
            <p className="mt-1 line-clamp-2 text-xs text-slate-500 dark:text-slate-400">{item.title_ja}</p>
          )}
          <div className="mt-2 flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-slate-500 dark:text-slate-400">
            <span>剧照 {item.stills.length} 张</span>
            <span>资源 {item.resources.length} 条</span>
            <span>LTX 资源 {ltxResources.length} 条</span>
            {item.maker && <span>片商 {item.maker}</span>}
            {item.actresses.length > 0 && <span>出演 {item.actresses.join(" / ")}</span>}
            <span>链接检查 {formatTime(item.links_checked_at)}</span>
          </div>
          {item.link_error && (
            <p className="mt-2 rounded-lg bg-rose-50 px-2 py-1 text-xs text-rose-600 dark:bg-rose-950/50 dark:text-rose-300">{item.link_error}</p>
          )}
          <div className="mt-3 flex flex-wrap items-center gap-2">
            <button type="button" onClick={onToggle} className={BTN_GHOST}>{expanded ? "收起详情" : "展开剧照与链接"}</button>
            <button type="button" onClick={onRefreshLinks} disabled={refreshing} className={BTN_GHOST}>
              {refreshing ? "正在刷新链接…" : "刷新本条链接"}
            </button>
            <a href={item.detail_url} target="_blank" rel="noreferrer" className="text-xs font-medium text-blue-600 hover:underline dark:text-blue-400">打开 javcosmos 原页</a>
          </div>
        </div>
      </div>

      {expanded && (
        <div className="border-t border-slate-200 px-4 py-4 dark:border-slate-800">
          <div>
            <div className="mb-2 flex items-center justify-between">
              <h4 className="text-xs font-semibold text-slate-700 dark:text-slate-200">剧照（{item.stills.length}）</h4>
              <span className="text-[11px] text-slate-400">经 MOM-Cloud 封面代理加载</span>
            </div>
            {item.stills.length > 0 ? (
              <div className="flex gap-2 overflow-x-auto pb-2">
                {item.stills.map((url, index) => (
                  <a key={url} href={url} target="_blank" rel="noreferrer" className="shrink-0 overflow-hidden rounded-lg border border-slate-200 bg-slate-100 dark:border-slate-800 dark:bg-slate-800">
                    <img src={url} alt={`${item.code} 剧照 ${index + 1}`} className="h-24 w-auto object-cover" loading="lazy" />
                  </a>
                ))}
              </div>
            ) : (
              <p className="text-xs text-slate-500 dark:text-slate-400">暂无剧照，点击「同步榜单」拉取详情。</p>
            )}
          </div>

          <div className="mt-4">
            <div className="mb-2 flex flex-wrap items-center gap-2">
              <h4 className="text-xs font-semibold text-slate-700 dark:text-slate-200">下载资源（{item.resources.length}）</h4>
              <Tag tone="amber">owner · {item.owner}</Tag>
              <Tag tone="blue">tag · ltx</Tag>
              <span className="text-[11px] text-slate-400">默认磁力第一顺位为 LTX</span>
            </div>
            {item.resources.length === 0 ? (
              <p className="rounded-xl border border-dashed border-slate-300 px-3 py-4 text-xs text-slate-500 dark:border-slate-700 dark:text-slate-400">
                暂无磁力 / ed2k 链接。先确认云端已配置 javcosmos 登录 Cookie，再点击「刷新本条链接」。
              </p>
            ) : (
              <div className="space-y-2">
                {[...ltxResources, ...otherResources].map((resource, index) => (
                  <ResourceRow key={`${resource.link}-${index}`} resource={resource} />
                ))}
              </div>
            )}
          </div>

          {(item.genres.length > 0 || item.actresses.length > 0 || item.series) && (
            <div className="mt-4 grid gap-2 text-xs text-slate-500 sm:grid-cols-3 dark:text-slate-400">
              {item.series && <div><span className="font-medium text-slate-700 dark:text-slate-300">系列：</span>{item.series}</div>}
              {item.maker && <div><span className="font-medium text-slate-700 dark:text-slate-300">片商：</span>{item.maker}</div>}
              {item.actresses.length > 0 && <div><span className="font-medium text-slate-700 dark:text-slate-300">出演：</span>{item.actresses.join(" / ")}</div>}
              {item.genres.length > 0 && <div className="sm:col-span-3"><span className="font-medium text-slate-700 dark:text-slate-300">类别：</span>{item.genres.join(" · ")}</div>}
            </div>
          )}
        </div>
      )}
    </div>
  );
}

export default function LtxHighlightsPanel({ token }: { token: string }) {
  const [data, setData] = useState<LtxHighlightListResponse | null>(null);
  const [loading, setLoading] = useState(false);
  const [syncing, setSyncing] = useState(false);
  const [busyId, setBusyId] = useState("");
  const [error, setError] = useState("");
  const [message, setMessage] = useState("");
  const [expandedId, setExpandedId] = useState("");
  const generationRef = useRef(0);
  const loadSequenceRef = useRef(0);

  async function load() {
    const generation = generationRef.current;
    const loadSequence = ++loadSequenceRef.current;
    const isCurrent = () => generationRef.current === generation && loadSequenceRef.current === loadSequence;
    setLoading(true);
    setError("");
    try {
      const response = await api.adminLtxHighlights(token);
      if (!isCurrent()) return;
      setData(response);
      if (!expandedId && response.items.length > 0) setExpandedId(response.items[0]?.work_id ?? "");
    } catch (err) {
      if (isCurrent()) setError(errorText(err));
    } finally {
      if (isCurrent()) setLoading(false);
    }
  }

  useEffect(() => {
    generationRef.current += 1;
    loadSequenceRef.current += 1;
    setData(null);
    setExpandedId("");
    setSyncing(false);
    setBusyId("");
    setError("");
    setMessage("");
    void load();
    return () => {
      generationRef.current += 1;
      loadSequenceRef.current += 1;
    };
    // load 读取当前 token；其它状态重置只应发生在登录态切换时。
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [token]);

  async function sync(forceLinks: boolean) {
    const generation = generationRef.current;
    setSyncing(true);
    setError("");
    setMessage("");
    try {
      const result = await api.syncLtxHighlights(token, {
        pages: 2,
        details: 48,
        link_limit: 48,
        force_links: forceLinks,
        force_details: forceLinks,
      });
      if (generationRef.current !== generation) return;
      setMessage(
        `同步完成：榜单 ${result.list_items} 条，详情 ${result.details_fetched} 条，链接拉取 ${result.links_fetched} 条（可用 ${result.links_available} 条），保存 ${result.saved} 条` +
        (result.first_error ? `；另有提示：${result.first_error}` : ""),
      );
      await load();
    } catch (err) {
      if (generationRef.current === generation) setError(errorText(err));
    } finally {
      if (generationRef.current === generation) setSyncing(false);
    }
  }

  async function refreshLinks(workId: string) {
    const generation = generationRef.current;
    setBusyId(workId);
    setError("");
    setMessage("");
    try {
      const result = await api.refreshLtxHighlightLinks(token, workId);
      if (generationRef.current !== generation) return;
      if (!result.ok) {
        setError(errorText(result.error || "刷新链接失败"));
      } else {
        setMessage(`作品 #${workId} 的磁力 / ed2k 已刷新`);
      }
      await load();
    } catch (err) {
      if (generationRef.current === generation) setError(errorText(err));
    } finally {
      if (generationRef.current === generation) setBusyId("");
    }
  }

  const items = data?.items ?? [];
  return (
    <div className="space-y-4">
      <section className={`${CARD} p-5`}>
        <div className="flex flex-col gap-3 lg:flex-row lg:items-start lg:justify-between">
          <div>
            <h2 className="text-lg font-semibold text-slate-900 dark:text-slate-100">LTX 高分推荐</h2>
            <p className="mt-1 max-w-3xl text-sm leading-relaxed text-slate-500 dark:text-slate-400">
              抓取 javcosmos LTX 专区评分榜（<code className="rounded bg-slate-100 px-1 text-xs dark:bg-slate-800">/zones/ltx?sort=rated</code>）：封面、剧照、磁力 / ed2k。
              owner 统一为 <strong className="text-slate-700 dark:text-slate-200">{data?.owner || "LTXLTX 无码（推荐）"}</strong>，
              标签带 <strong className="text-slate-700 dark:text-slate-200">ltx</strong>，资源列表中 LTX 始终排在普通磁力之前。
            </p>
          </div>
          <div className="flex shrink-0 flex-wrap gap-2">
            <button type="button" className={BTN_PRIMARY} disabled={syncing} onClick={() => void sync(false)}>
              {syncing ? "正在同步榜单…" : "同步榜单"}
            </button>
            <button type="button" className={BTN_GHOST} disabled={syncing} onClick={() => void sync(true)}>
              全量刷新封面 / 剧照 / 链接
            </button>
          </div>
        </div>
        <div className="mt-4 grid grid-cols-2 gap-3 sm:grid-cols-4">
          <div className="rounded-xl bg-slate-50 px-3 py-2 dark:bg-slate-950/60">
            <div className="text-[11px] text-slate-500 dark:text-slate-400">榜单条目</div>
            <div className="mt-0.5 text-xl font-bold text-slate-900 dark:text-slate-100">{data?.total ?? 0}</div>
          </div>
          <div className="rounded-xl bg-slate-50 px-3 py-2 dark:bg-slate-950/60">
            <div className="text-[11px] text-slate-500 dark:text-slate-400">已有链接</div>
            <div className="mt-0.5 text-xl font-bold text-slate-900 dark:text-slate-100">{data?.links_ready ?? items.filter((item) => item.has_links).length}</div>
          </div>
          <div className="rounded-xl bg-slate-50 px-3 py-2 dark:bg-slate-950/60">
            <div className="text-[11px] text-slate-500 dark:text-slate-400">最近同步</div>
            <div className="mt-0.5 text-sm font-semibold text-slate-900 dark:text-slate-100">{formatTime(data?.synced_at)}</div>
          </div>
          <div className="rounded-xl bg-slate-50 px-3 py-2 dark:bg-slate-950/60">
            <div className="text-[11px] text-slate-500 dark:text-slate-400">统一 owner / tag</div>
            <div className="mt-0.5 truncate text-sm font-semibold text-slate-900 dark:text-slate-100">{data?.owner || "LTXLTX 无码（推荐）"} · ltx</div>
          </div>
        </div>
        {message && <p className="mt-3 rounded-xl bg-emerald-50 px-3 py-2 text-sm text-emerald-700 dark:bg-emerald-950/40 dark:text-emerald-300">{message}</p>}
        {error && <p className="mt-3 rounded-xl bg-rose-50 px-3 py-2 text-sm text-rose-700 dark:bg-rose-950/40 dark:text-rose-300">{error}</p>}
      </section>

      {loading && items.length === 0 ? (
        <div className={`${CARD} p-10 text-center text-sm text-slate-500`}>正在读取 LTX 高分推荐…</div>
      ) : items.length === 0 ? (
        <div className={`${CARD} p-10 text-center text-sm text-slate-500`}>
          还没有数据，点击右上角「同步榜单」开始抓取 javcosmos LTX 专区。
        </div>
      ) : (
        <div className="space-y-3">
          {items.map((item) => (
            <HighlightCard
              key={item.work_id}
              item={item}
              expanded={expandedId === item.work_id}
              onToggle={() => setExpandedId(expandedId === item.work_id ? "" : item.work_id)}
              onRefreshLinks={() => void refreshLinks(item.work_id)}
              refreshing={busyId === item.work_id}
            />
          ))}
        </div>
      )}
    </div>
  );
}