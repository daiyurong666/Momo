import { Hono } from "hono";

/**
 * MOM-Cloud 0.12.0 云端能力扩展：
 * 1) 快闪随机源（云端池 + 动漫/时长过滤 + 去重）
 * 2) Peach 全站抓取与自动过门（直连 + Browser Rendering + 边缘缓存）
 * 3) Hub 源广场目录/订阅包 + BOX 内容源下载（云端票据与边缘缓存）
 * 4) ONE / 黄果 / 买瓜 目录与详情网络中转（云端缓存/线路容灾）
 * 5) 图片处理代理（统一 Referer / 尺寸 / 格式 / 缓存）
 * 6) 远程配置与功能开关（D1 app_config 下发）
 */

type FeatureEnv = {
  DB: D1Database;
  LTX_CACHE?: KVNamespace;
  BROWSER?: any;
  CF_ACCOUNT_ID?: string;
  CF_EMAIL?: string;
  CF_API_KEY?: string;
};

const FEATURE_VERSION = "0.12.0";
const PEACH_UA =
  "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
const HUB_BASE = "https://hub.zxsos.codes";
const FLASH_BASE = "https://pektino.com";
const ONE_CONFIG_URL =
  "https://gist.githubusercontent.com/ios151/17454c8d4caf1f813735e87710e4f24c/raw/one-config.json";
const BUY_GUA_HOMES = [
  "https://51cg5.com",
  "https://51cg5.crodbjgy.cc",
  "https://51cg5.jqxjdqms.cc",
  "https://51cg1.com",
  "https://51cg2.com",
  "https://51cg9.com",
];
const RELAY_KEY = "mom-cloud-relay-v1";
const EDGE_CACHE_BASE = "https://mom-cloud-edge.internal";
const FLASH_SOURCE_BLOCKED_KEY = "flash:source:blocked:v3";
const flashSourceBlockedState = { until: 0 };
const FLASH_SOURCE_BLOCK_SECONDS = 300;
const FLASH_METADATA_TIMEOUT_MS = 6_000;
const FLASH_PAGE_FILTERED_TTL_SECONDS = 600;
const PEACH_TOTAL_BUDGET_MS = 18_000;
const PEACH_DIRECT_TIMEOUT_MS = 8_000;
const PEACH_BROWSER_MAX_TIMEOUT_MS = 16_000;
const PEACH_NEGATIVE_TTL_SECONDS = 60;
function jsonError(status: number, error: string, message = ""): Response {
  return new Response(JSON.stringify({ ok: false, error, message: message || error }), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" },
  });
}

function jsonOk(payload: unknown, status = 200, extraHeaders: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(payload), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store", ...extraHeaders },
  });
}

function nowMs(): number {
  return Date.now();
}

async function readBodyObject(request: Request): Promise<Record<string, unknown>> {
  try {
    const value = await request.json();
    return isRecord(value) ? value : {};
  } catch {
    return {};
  }
}

function isRecord(value: unknown): value is Record<string, any> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function normalizeHost(hostname: string): string {
  return hostname.trim().toLowerCase().replace(/^\[|\]$/g, "");
}

function isPrivateHost(hostname: string): boolean {
  const host = normalizeHost(hostname);
  if (!host) return true;
  if (host === "localhost" || host.endsWith(".localhost") || host.endsWith(".local") || host.endsWith(".internal")) {
    return true;
  }
  if (host === "::1" || host.startsWith("fc") || host.startsWith("fd") || host.startsWith("fe80") || host.startsWith("::ffff:")) {
    return true;
  }
  if (/^\d{1,3}(\.\d{1,3}){3}$/.test(host)) {
    const parts = host.split(".").map(Number);
    if (parts.some((part) => part < 0 || part > 255)) return true;
    if (parts[0] === 10 || parts[0] === 127 || parts[0] === 0) return true;
    if (parts[0] === 169 && parts[1] === 254) return true;
    if (parts[0] === 172 && parts[1] >= 16 && parts[1] <= 31) return true;
    if (parts[0] === 192 && parts[1] === 168) return true;
    if (parts[0] === 100 && parts[1] >= 64 && parts[1] <= 127) return true;
    return false;
  }
  if (/^[0-9]+$/.test(host)) return true;
  return false;
}

function parsePublicURL(raw: string, options: { allowHttp?: boolean } = {}): URL | null {
  const value = (raw ?? "").trim();
  if (!value || value.length > 2048) return null;
  try {
    const url = new URL(value);
    const scheme = url.protocol.toLowerCase();
    if (scheme !== "https:" && !(options.allowHttp && scheme === "http:")) return null;
    if (url.username || url.password) return null;
    if (isPrivateHost(url.hostname)) return null;
    return url;
  } catch {
    return null;
  }
}

async function sha256Hex(value: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return Array.from(new Uint8Array(digest)).map((b) => b.toString(16).padStart(2, "0")).join("");
}

function bytesToBase64(bytes: Uint8Array): string {
  let binary = "";
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    binary += String.fromCharCode(...bytes.subarray(i, i + chunk));
  }
  return btoa(binary);
}

function base64ToBytes(value: string): Uint8Array {
  const binary = atob(value);
  const out = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) out[i] = binary.charCodeAt(i);
  return out;
}

async function fetchWithTimeout(
  url: string,
  init: RequestInit,
  timeoutMs: number,
  externalSignal?: AbortSignal,
): Promise<Response> {
  const controller = new AbortController();
  const onAbort = () => controller.abort();
  if (externalSignal) {
    if (externalSignal.aborted) controller.abort();
    else externalSignal.addEventListener("abort", onAbort, { once: true });
  }
  const timer = setTimeout(() => controller.abort(), Math.max(1, timeoutMs));
  try {
    return await fetch(url, { ...init, signal: controller.signal });
  } finally {
    clearTimeout(timer);
    externalSignal?.removeEventListener("abort", onAbort);
  }
}

async function kvGetJson<T>(env: FeatureEnv, key: string): Promise<T | null> {
  if (!env.LTX_CACHE) return null;
  try {
    const value = await env.LTX_CACHE.get(key, { type: "json" });
    return (value as T) ?? null;
  } catch {
    return null;
  }
}

async function kvPutJson(env: FeatureEnv, key: string, value: unknown, expirationTtl: number): Promise<void> {
  if (!env.LTX_CACHE) return;
  try {
    await env.LTX_CACHE.put(key, JSON.stringify(value), { expirationTtl });
  } catch {
    // 缓存失败不影响主流程
  }
}

async function kvDelete(env: FeatureEnv, key: string): Promise<void> {
  if (!env.LTX_CACHE) return;
  try {
    await env.LTX_CACHE.delete(key);
  } catch {
    // ignore
  }
}

// ============================================================================
// 1. 快闪随机源
// ============================================================================

type FlashEntry = {
  id: number;
  url_code: string | null;
  video_url: string;
  thumb_url: string | null;
  duration: number;
  account: string | null;
  anime_title: string | null;
  views: number;
  favorites: number;
  page_url: string | null;
};

type FlashPool = {
  updated_at: number;
  pages: number[];
  items: FlashEntry[];
};

type FlashMediaTag = {
  tag_id?: number;
  name?: string;
  name_zh_cn?: string;
  name_zh_tw?: string;
  code?: string;
};

type FlashMediaMetadata = {
  time?: number;
  anime_title?: string;
  tags?: FlashMediaTag[];
};

const FLASH_MIN_DURATION = 20;
const FLASH_ANIME_KEYWORDS = [
  "anime",
  "animation",
  "animated",
  "cartoon",
  "hentai",
  "mmd",
  "3dcg",
  "2dcg",
  "acg",
  "动漫",
  "动画",
  "二次元",
  "里番",
  "アニメ",
];

function normalizedOptional(value: string | null | undefined): string | null {
  if (value === null || value === undefined) return null;
  const trimmed = value.trim();
  if (!trimmed || trimmed.toLowerCase() === "null") return null;
  return trimmed;
}

function containsAnimeKeyword(raw: string | null | undefined): boolean {
  if (!raw) return false;
  const lower = raw.toLowerCase();
  return FLASH_ANIME_KEYWORDS.some((keyword) => lower.includes(keyword));
}

function parseFlashPage(html: string): FlashEntry[] {
  const text = html.replace(/\\"/g, '"');
  const headRe = /"id":(\d+),"url_cd":/g;
  const heads: Array<{ id: number; index: number }> = [];
  let match: RegExpExecArray | null;
  while ((match = headRe.exec(text)) !== null) {
    heads.push({ id: Number(match[1]), index: match.index });
  }
  const seen = new Set<number>();
  const items: FlashEntry[] = [];
  const field = (pattern: RegExp, chunk: string): string | null => {
    const m = pattern.exec(chunk);
    return m && m[1] ? m[1] : null;
  };
  for (let i = 0; i < heads.length; i += 1) {
    const head = heads[i];
    if (!Number.isFinite(head.id) || seen.has(head.id)) continue;
    const start = head.index;
    const end = i + 1 < heads.length ? heads[i + 1].index : Math.min(text.length, start + 4000);
    if (end <= start) continue;
    const chunk = text.slice(start, end);
    const video = field(/"url":"(https:\/\/video\.twimg\.com\/[^"]+)"/, chunk);
    if (!video) continue;
    seen.add(head.id);
    const duration = Number(field(/"time":(\d+),/, chunk) ?? "0") || 0;
    const thumb = field(/"thumbnail":"(https:\/\/pbs\.twimg\.com\/[^"]+)"/, chunk);
    const account = field(/"tweet_account":"([^"]+)"/, chunk);
    const urlCode = field(/"url_cd":"([^"]+)"/, chunk);
    const animeTitle = field(/"anime_title":"((?:[^"\\]|\\.)*)"/, chunk);
    const views = Number(field(/"pv":"?(\d+)"?/, chunk) ?? "0") || 0;
    const favorites = Number(field(/"favorite":"?(\d+)"?/, chunk) ?? "0") || 0;
    items.push({
      id: head.id,
      url_code: normalizedOptional(urlCode),
      video_url: video,
      thumb_url: thumb && thumb.startsWith("https://") ? thumb : null,
      duration,
      account: normalizedOptional(account),
      anime_title: normalizedOptional(animeTitle),
      views,
      favorites,
      page_url: null,
    });
  }
  return items;
}

function flashAllowsBeforeMetadata(item: FlashEntry): boolean {
  if (!item.duration || item.duration <= FLASH_MIN_DURATION) return false;
  if (containsAnimeKeyword(item.anime_title)) return false;
  if (containsAnimeKeyword(item.account)) return false;
  return true;
}

function flashMetadataBlocked(meta: FlashMediaMetadata): boolean {
  if (typeof meta.time === "number" && meta.time <= FLASH_MIN_DURATION) return true;
  if (containsAnimeKeyword(normalizedOptional(meta.anime_title))) return true;
  for (const tag of meta.tags ?? []) {
    if (tag.tag_id === 7) return true;
    const text = [tag.name, tag.name_zh_cn, tag.name_zh_tw, tag.code]
      .map((value) => normalizedOptional(value))
      .filter(Boolean)
      .join(" ");
    if (containsAnimeKeyword(text)) return true;
  }
  return false;
}

async function mapLimit<T, R>(items: T[], limit: number, fn: (item: T, index: number) => Promise<R>): Promise<R[]> {
  const results: R[] = new Array(items.length);
  let cursor = 0;
  const workers = Array.from({ length: Math.min(Math.max(1, limit), Math.max(1, items.length)) }, async () => {
    while (true) {
      const index = cursor;
      cursor += 1;
      if (index >= items.length) return;
      results[index] = await fn(items[index], index);
    }
  });
  await Promise.all(workers);
  return results;
}

async function flashMetadataAllows(env: FeatureEnv, code: string): Promise<boolean> {
  const cacheKey = `flash:meta:v2:${code}`;
  const cached = await kvGetJson<{ blocked: boolean }>(env, cacheKey);
  if (cached && typeof cached.blocked === "boolean") return !cached.blocked;
  try {
    const response = await fetchWithTimeout(
      `${FLASH_BASE}/api/media/${encodeURIComponent(code)}`,
      {
        headers: {
          "user-agent": PEACH_UA,
          accept: "application/json",
          "accept-language": "zh-CN,zh;q=0.9",
        },
      },
      FLASH_METADATA_TIMEOUT_MS,
    );
    if (!response.ok) return true;
    const meta = (await response.json()) as FlashMediaMetadata;
    const blocked = flashMetadataBlocked(meta ?? {});
    await kvPutJson(env, cacheKey, { blocked }, 20 * 60);
    return !blocked;
  } catch {
    return true;
  }
}

async function fetchFlashPage(env: FeatureEnv, page: number, maxCandidates = 30): Promise<FlashEntry[]> {
  const filteredKey = `flash:page:filtered:v3:${page}:${maxCandidates}`;
  const filteredCached = await kvGetJson<{ items: FlashEntry[] }>(env, filteredKey);
  if (filteredCached && Array.isArray(filteredCached.items)) return filteredCached.items;
  const pageURL = `${FLASH_BASE}/zh-CN?sort=favorite&page=${page}`;
  const cacheKey = `flash:page:v2:${page}`;
  let html = (await kvGetJson<{ html: string }>(env, cacheKey))?.html ?? "";
  if (!html) {
    let directOK = false;
    let directStatus = 0;
    try {
      const response = await fetchWithTimeout(
        pageURL,
        {
          headers: {
            "user-agent": PEACH_UA,
            "accept-language": "zh-CN,zh;q=0.9",
            accept: "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
          },
        },
        16_000,
      );
      directStatus = response.status;
      const text = await response.text();
      if (response.ok && !looksLikeCloudflareChallenge(response.status, response.headers, text)) {
        html = text;
        directOK = true;
      }
    } catch {
      directOK = false;
    }
    if (!directOK) {
      // 520~530/1016 是机房出口被源站 CDN 直接拒绝，云端浏览器同出口也拿不到页面，避免浪费浏览器额度。
      if (directStatus >= 520 && directStatus <= 530) throw new Error("FLASH_SOURCE_BLOCKED");
      if (!env.CF_ACCOUNT_ID || !env.CF_EMAIL || !env.CF_API_KEY) throw new Error("FLASH_SOURCE_BLOCKED");
      try {
        html = await browserRenderContent(env, pageURL, 25_000);
        if (html.length < 1000) throw new Error("FLASH_BROWSER_EMPTY");
      } catch {
        // 浏览器额度/并发受限时同样短期熔断，避免每次快闪刷新都先空等一次浏览器失败。
        throw new Error("FLASH_SOURCE_BLOCKED");
      }
    }
    if (html) await kvPutJson(env, cacheKey, { html }, 1800);
  }
  const parsed = parseFlashPage(html);
  const prelim = parsed.filter(flashAllowsBeforeMetadata);
  if (prelim.length === 0) return [];
  const candidates = prelim.slice(0, Math.max(1, maxCandidates));
  const allowed = await mapLimit(candidates, 10, async (item) => {
    const code = item.url_code;
    if (!code) return true;
    return flashMetadataAllows(env, code);
  });
  const filtered = candidates.filter((_, index) => allowed[index]);
  if (filtered.length > 0) {
    await kvPutJson(env, filteredKey, { items: filtered }, FLASH_PAGE_FILTERED_TTL_SECONDS);
  }
  return filtered;
}

function shuffleArray<T>(items: T[]): T[] {
  const copy = items.slice();
  for (let i = copy.length - 1; i > 0; i -= 1) {
    const j = Math.floor(Math.random() * (i + 1));
    [copy[i], copy[j]] = [copy[j], copy[i]];
  }
  return copy;
}

async function loadFlashPool(env: FeatureEnv): Promise<FlashPool> {
  const stored = await kvGetJson<FlashPool>(env, "flash:pool:v3");
  if (stored && Array.isArray(stored.items) && Array.isArray(stored.pages)) {
    return { updated_at: stored.updated_at || 0, pages: stored.pages, items: stored.items };
  }
  return { updated_at: nowMs(), pages: [], items: [] };
}

async function saveFlashPool(env: FeatureEnv, pool: FlashPool): Promise<void> {
  pool.updated_at = nowMs();
  if (pool.items.length > 3000) pool.items = pool.items.slice(-3000);
  await kvPutJson(env, "flash:pool:v3", pool, 3600);
}

async function handleFlashRandom(c: any): Promise<Response> {
  const env = c.env as FeatureEnv;
  const limitRaw = Number(c.req.query("limit") ?? "20");
  const limit = Math.min(Math.max(Number.isFinite(limitRaw) ? Math.floor(limitRaw) : 20, 1), 60);
  const client = (c.req.query("client") ?? "").trim().replace(/[^a-zA-Z0-9_-]/g, "").slice(0, 64);
  const seenQuery = (c.req.query("seen") ?? "")
    .split(",")
    .map((value: string) => Number(value.trim()))
    .filter((value: number) => Number.isFinite(value) && value > 0);

  const seenKey = client ? `flash:seen:v3:${client}` : "";
  let seenIDs: number[] = [];
  if (seenKey) {
    const stored = await kvGetJson<number[]>(env, seenKey);
    if (Array.isArray(stored)) seenIDs = stored.filter((value) => Number.isFinite(value));
  } else {
    seenIDs = seenQuery;
  }
  const seenSet = new Set<number>(seenIDs);

  const blocked = await kvGetJson<{ until: number }>(env, FLASH_SOURCE_BLOCKED_KEY);
  const blockedUntil = Math.max(flashSourceBlockedState.until, Number(blocked?.until ?? 0));
  if (blockedUntil > nowMs()) {
    flashSourceBlockedState.until = blockedUntil;
    return jsonOk({ ok: true, version: FEATURE_VERSION, items: [], total: 0, seen: 0, exhausted: true, source_blocked: true });
  }

  const pool = await loadFlashPool(env);
  let poolChanged = false;
  if (pool.items.length === 0 && pool.pages.length >= 10) {
    // 之前整轮页面抓取失败时不要把坏页永久锁死，清掉后允许下一轮重新尝试。
    pool.pages = [];
    poolChanged = true;
  }
  let sourceBlocked = false;
  const tryFetchPages = async (maxPages: number) => {
    let fetched = 0;
    while (fetched < maxPages && pool.pages.length < 10) {
      const candidates = [];
      for (let page = 1; page <= 10; page += 1) {
        if (!pool.pages.includes(page)) candidates.push(page);
      }
      if (candidates.length === 0) break;
      const page = candidates[Math.floor(Math.random() * candidates.length)];
      fetched += 1;
      try {
        const entries = await fetchFlashPage(env, page, Math.max(limit * 2, 24));
        pool.pages.push(page);
        poolChanged = true;
        const existing = new Set(pool.items.map((item) => item.id));
        for (const entry of entries) {
          if (!existing.has(entry.id)) {
            existing.add(entry.id);
            pool.items.push(entry);
          }
        }
      } catch (error) {
        const message = error instanceof Error ? error.message : String(error);
        // 源站拒绝机房出口时不要锁死页面池，直接熔断一段时间；前端会立即回退本机直连。
        if (message.includes("FLASH_SOURCE_BLOCKED")) {
          sourceBlocked = true;
          break;
        }
        // 其他页面抓取失败时也记入本轮，避免同一个坏页反复重试
        pool.pages.push(page);
        poolChanged = true;
      }
    }
  };

  let unseen = pool.items.filter((item) => !seenSet.has(item.id));
  if (unseen.length < limit) {
    // 单次请求最多尝试 1 页，避免源站慢或拒绝时在 Worker 内顺序空转。
    await tryFetchPages(1);
    unseen = pool.items.filter((item) => !seenSet.has(item.id));
  }
  if (sourceBlocked) {
    const until = nowMs() + FLASH_SOURCE_BLOCK_SECONDS * 1000;
    flashSourceBlockedState.until = until;
    await kvPutJson(env, FLASH_SOURCE_BLOCKED_KEY, { until }, FLASH_SOURCE_BLOCK_SECONDS);
    if (poolChanged) await saveFlashPool(env, pool);
    return jsonOk({ ok: true, version: FEATURE_VERSION, items: [], total: pool.items.length, seen: 0, exhausted: true, source_blocked: true });
  }

  let reset = false;
  if (unseen.length === 0) {
    if (pool.pages.length >= 10 && pool.items.length > 0) {
      // 全站 1~10 页已经走完一轮：清空该客户端 seen，重新随机一轮
      reset = true;
      if (seenKey) await kvDelete(env, seenKey);
      const currentIDs = new Set(seenIDs);
      const nextPool = pool.items.filter((item) => !currentIDs.has(item.id));
      unseen = nextPool.length > 0 ? nextPool : pool.items;
      if (pool.pages.length >= 10) pool.pages = [];
      poolChanged = true;
    }
  }

  if (poolChanged) await saveFlashPool(env, pool);

  if (unseen.length === 0) {
    return jsonOk({ ok: true, version: FEATURE_VERSION, items: [], total: 0, seen: 0, exhausted: true });
  }

  const selected = shuffleArray(unseen).slice(0, limit);
  if (seenKey) {
    const merged = reset ? selected.map((item) => item.id) : Array.from(new Set([...seenIDs, ...selected.map((item) => item.id)]));
    const bounded = merged.slice(-3500);
    await kvPutJson(env, seenKey, bounded, 30 * 24 * 60 * 60);
  }
  return jsonOk({
    ok: true,
    version: FEATURE_VERSION,
    items: selected,
    total: pool.items.length,
    exhausted: false,
    reset,
    remaining: Math.max(0, unseen.length - selected.length),
  });
}

// ============================================================================
// 2. Peach 抓取与自动过门
// ============================================================================

const peachInflight = new Map<string, Promise<PeachFetchResult>>();
type BuyGuaPageResult = { html: string; home: string; final_url: string; updated_at: number };
const buyGuaInflight = new Map<string, Promise<BuyGuaPageResult>>();
type ImageResult =
  | { ok: true; body: ArrayBuffer; contentType: string }
  | { ok: false; status: number; code: string };
const imageInflight = new Map<string, Promise<ImageResult>>();

class PeachHttpError extends Error {
  status: number;
  code: string;

  constructor(status: number, code: string, message: string) {
    super(message);
    this.status = status;
    this.code = code;
  }
}

// 全账号共享的浏览器冷却窗口：普通 Browser Rendering 内容接口与 LTX 的 Puppeteer 队列共用，
// 避免两套链各自排队却同时抢同一个 Cloudflare Browser Rendering 并发额度。
let browserAccountLastUsedAt = 0;
let browserAccountReservedUntil = 0;

export function markBrowserAccountUse(at = nowMs()): void {
  browserAccountLastUsedAt = at;
}

export function reserveBrowserAccount(until: number): void {
  browserAccountReservedUntil = Math.max(browserAccountReservedUntil, until);
}

export function browserAccountReadyAt(): number {
  return Math.max(browserAccountLastUsedAt, browserAccountReservedUntil);
}

// 单一浏览器队列：interactive（桃/详情/用户触发）优先于 background（Cron 刷新），
// 排队等待、冷却等待与请求本身全部计入同一个 deadline 预算，避免 429 持链睡眠拖垮其它请求。
const BROWSER_MIN_INTERVAL_MS = 4_000;
const BROWSER_MAX_PENDING = 4;
type BrowserPriority = "interactive" | "background";
type BrowserQueueEntry = {
  priority: number;
  sequence: number;
  deadline: number;
  settled: boolean;
  grant: (release: () => void) => void;
  reject: (error: Error) => void;
  timer: ReturnType<typeof setTimeout> | null;
};
const browserQueue: BrowserQueueEntry[] = [];
let browserQueueBusy = false;
let browserQueueSequence = 0;

function drainBrowserQueue(): void {
  if (browserQueueBusy) return;
  const now = nowMs();
  for (let i = browserQueue.length - 1; i >= 0; i -= 1) {
    const item = browserQueue[i];
    if (item.settled) {
      browserQueue.splice(i, 1);
    } else if (item.deadline <= now) {
      item.settled = true;
      if (item.timer) clearTimeout(item.timer);
      browserQueue.splice(i, 1);
      item.reject(new Error("BROWSER_BUDGET_EXHAUSTED"));
    }
  }
  if (browserQueue.length === 0) return;
  browserQueue.sort((a, b) => a.priority - b.priority || a.sequence - b.sequence);
  const next = browserQueue[0];
  const readyAt = Math.max(browserAccountLastUsedAt, browserAccountReservedUntil) + BROWSER_MIN_INTERVAL_MS;
  const waitMs = Math.max(0, readyAt - nowMs());
  const remaining = next.deadline - nowMs();
  if (remaining <= 0) {
    itemReject(next, "BROWSER_BUDGET_EXHAUSTED");
    return drainBrowserQueue();
  }
  if (waitMs >= remaining) {
    // 排队/冷却等待已超过该请求的 deadline，立即失败，不占着浏览器队列空等。
    itemReject(next, "BROWSER_BUDGET_EXHAUSTED");
    return drainBrowserQueue();
  }
  browserQueue.shift();
  next.settled = true;
  if (next.timer) clearTimeout(next.timer);
  browserQueueBusy = true;
  const start = () => {
    if (nowMs() >= next.deadline) {
      browserQueueBusy = false;
      next.reject(new Error("BROWSER_BUDGET_EXHAUSTED"));
      drainBrowserQueue();
      return;
    }
    browserAccountLastUsedAt = nowMs();
    browserAccountReservedUntil = Math.max(browserAccountReservedUntil, browserAccountLastUsedAt);
    let released = false;
    next.grant(() => {
      if (released) return;
      released = true;
      browserQueueBusy = false;
      drainBrowserQueue();
    });
  };
  if (waitMs > 0) setTimeout(start, waitMs);
  else start();
}

function itemReject(entry: BrowserQueueEntry, message: string): void {
  if (entry.settled) return;
  entry.settled = true;
  if (entry.timer) clearTimeout(entry.timer);
  const index = browserQueue.indexOf(entry);
  if (index >= 0) browserQueue.splice(index, 1);
  entry.reject(new Error(message));
}

function acquireBrowserSlot(priority: BrowserPriority, deadline: number): Promise<() => void> {
  const now = nowMs();
  const pendingCount = browserQueue.length + (browserQueueBusy ? 1 : 0);
  if (pendingCount >= BROWSER_MAX_PENDING) return Promise.reject(new Error("BROWSER_QUEUE_FULL"));
  if (deadline <= now) return Promise.reject(new Error("BROWSER_BUDGET_EXHAUSTED"));
  return new Promise<() => void>((resolve, reject) => {
    const entry: BrowserQueueEntry = {
      priority: priority === "interactive" ? 0 : 1,
      sequence: browserQueueSequence++,
      deadline,
      settled: false,
      grant: (release) => resolve(release),
      reject,
      timer: null,
    };
    entry.timer = setTimeout(() => {
      if (entry.settled) return;
      itemReject(entry, "BROWSER_BUDGET_EXHAUSTED");
      drainBrowserQueue();
    }, Math.max(0, deadline - now));
    browserQueue.push(entry);
    drainBrowserQueue();
  });
}

export async function browserRenderHtmlShared(
  env: any,
  url: string,
  options: { timeoutMs?: number; waitUntil?: string; priority?: BrowserPriority } = {},
): Promise<string> {
  const accountId = env.CF_ACCOUNT_ID?.trim();
  const email = env.CF_EMAIL?.trim();
  const apiKey = env.CF_API_KEY?.trim();
  if (!accountId || !email || !apiKey) throw new Error("BROWSER_RENDER_NOT_CONFIGURED");
  const timeoutMs = Math.max(1_000, Math.floor(options.timeoutMs ?? 45_000));
  const priority: BrowserPriority = options.priority === "background" ? "background" : "interactive";
  const waitUntil = options.waitUntil || "domcontentloaded";
  const deadline = nowMs() + timeoutMs;
  const release = await acquireBrowserSlot(priority, deadline);
  try {
    const remaining = deadline - nowMs();
    if (remaining <= 0) throw new Error("BROWSER_BUDGET_EXHAUSTED");
    const response = await fetchWithTimeout(
      `https://api.cloudflare.com/client/v4/accounts/${encodeURIComponent(accountId)}/browser-rendering/content`,
      {
        method: "POST",
        headers: {
          "X-Auth-Email": email,
          "X-Auth-Key": apiKey,
          "content-type": "application/json",
        },
        body: JSON.stringify({ url, gotoOptions: { waitUntil, timeout: Math.min(30_000, remaining) } }),
      },
      remaining,
    );
    const raw = await response.text();
    if (response.status === 429) throw new Error("BROWSER_RENDER_RATE_LIMITED");
    if (!response.ok) throw new Error(`BROWSER_RENDER_HTTP_${response.status}`);
    let parsed: any;
    try {
      parsed = JSON.parse(raw);
    } catch {
      throw new Error("BROWSER_RENDER_INVALID_JSON");
    }
    if (!parsed || parsed.success !== true || typeof parsed.result !== "string" || !parsed.result.trim()) {
      throw new Error("BROWSER_RENDER_FAILED");
    }
    return parsed.result;
  } finally {
    release();
  }
}

async function browserRenderContent(env: FeatureEnv, url: string, timeoutMs = 45_000): Promise<string> {
  return browserRenderHtmlShared(env, url, { timeoutMs, priority: "interactive" });
}

function looksLikeCloudflareChallenge(status: number, headers: Headers, text: string): boolean {
  if (status === 403 || status === 429 || status === 451 || status === 503) return true;
  if (status >= 520 && status <= 530) return true;
  if ((headers.get("cf-mitigated") ?? "").toLowerCase() === "challenge") return true;
  const head = text.slice(0, 6000);
  return /just a moment|challenge-platform|cf-browser-verification|cf-chl-|attention required|you have been blocked|error code: 1016|error code: 1020|verify you are human|enable javascript and cookies/i.test(head);
}

type PeachFetchResult = {
  status: number;
  content_type: string;
  final_url: string;
  text: string;
  used_browser: boolean;
  cached: boolean;
  updated_at: number;
};

async function peachFetchDirect(
  url: URL,
  accept: string,
  referer: string | null,
  timeoutMs = PEACH_DIRECT_TIMEOUT_MS,
): Promise<{ result: PeachFetchResult; challenge: boolean }> {
  const headers: Record<string, string> = {
    "user-agent": PEACH_UA,
    accept,
    "accept-language": "zh-CN,zh;q=0.9,ja;q=0.6,en;q=0.5",
  };
  if (referer) headers.referer = referer;
  const response = await fetchWithTimeout(url.toString(), { method: "GET", redirect: "follow", headers }, timeoutMs);
  const contentType = response.headers.get("content-type") ?? "text/html; charset=utf-8";
  const buffer = await response.arrayBuffer();
  if (buffer.byteLength > 4 * 1024 * 1024) throw new Error("PEACH_RESPONSE_TOO_LARGE");
  const text = new TextDecoder("utf-8").decode(buffer);
  const challenge = looksLikeCloudflareChallenge(response.status, response.headers, text);
  return {
    result: {
      status: response.status,
      content_type: contentType,
      final_url: response.url || url.toString(),
      text,
      used_browser: false,
      cached: false,
      updated_at: nowMs(),
    },
    challenge,
  };
}

async function fetchPeachResult(
  env: FeatureEnv,
  url: URL,
  accept: string,
  referer: string | null,
): Promise<PeachFetchResult> {
  const started = nowMs();
  const urlNegKey = `peach:neg:v3:${await sha256Hex(url.toString())}`;
  const negative = await kvGetJson<{ until: number }>(env, urlNegKey);
  if (negative && Number(negative.until) > nowMs()) {
    throw new PeachHttpError(429, "PEACH_BROWSER_BUSY", "BROWSER_RENDER_CACHED_BUSY");
  }

  const directBudget = Math.max(2_000, Math.min(PEACH_DIRECT_TIMEOUT_MS, PEACH_TOTAL_BUDGET_MS - (nowMs() - started)));
  let direct: Awaited<ReturnType<typeof peachFetchDirect>>;
  try {
    direct = await peachFetchDirect(url, accept, referer, directBudget);
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    throw new PeachHttpError(502, "PEACH_FETCH_FAILED", message.slice(0, 180));
  }
  if (!direct.challenge) return direct.result;

  if (!env.CF_ACCOUNT_ID || !env.CF_EMAIL || !env.CF_API_KEY) {
    throw new PeachHttpError(503, "PEACH_BROWSER_NOT_CONFIGURED", "直连遇到挑战页且云端浏览器未配置");
  }

  const hostKey = `peach:browserhost:v3:${normalizeHost(url.hostname)}`;
  const hostNegative = await kvGetJson<{ until: number }>(env, hostKey);
  if (hostNegative && Number(hostNegative.until) > nowMs()) {
    await kvPutJson(env, urlNegKey, { until: nowMs() + PEACH_NEGATIVE_TTL_SECONDS * 1000 }, PEACH_NEGATIVE_TTL_SECONDS);
    throw new PeachHttpError(429, "PEACH_BROWSER_BUSY", "BROWSER_RENDER_HOST_COOLDOWN");
  }

  const remaining = PEACH_TOTAL_BUDGET_MS - (nowMs() - started);
  if (remaining <= 2_000) {
    await kvPutJson(env, urlNegKey, { until: nowMs() + PEACH_NEGATIVE_TTL_SECONDS * 1000 }, PEACH_NEGATIVE_TTL_SECONDS);
    throw new PeachHttpError(429, "PEACH_BROWSER_BUSY", "BROWSER_BUDGET_EXHAUSTED");
  }

  try {
    const html = await browserRenderContent(env, url.toString(), Math.min(remaining, PEACH_BROWSER_MAX_TIMEOUT_MS));
    await kvDelete(env, hostKey);
    return {
      status: 200,
      content_type: "text/html; charset=utf-8",
      final_url: url.toString(),
      text: html,
      used_browser: true,
      cached: false,
      updated_at: nowMs(),
    };
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    const isRate = /429|rate limit|too many|quota|time limit|QUEUE_FULL|BUDGET/i.test(message);
    await kvPutJson(env, urlNegKey, { until: nowMs() + PEACH_NEGATIVE_TTL_SECONDS * 1000 }, PEACH_NEGATIVE_TTL_SECONDS);
    if (isRate) {
      await kvPutJson(env, hostKey, { until: nowMs() + PEACH_NEGATIVE_TTL_SECONDS * 1000 }, PEACH_NEGATIVE_TTL_SECONDS);
    }
    throw new PeachHttpError(
      isRate ? 429 : 502,
      isRate ? "PEACH_BROWSER_BUSY" : "PEACH_BROWSER_FAILED",
      message.slice(0, 180),
    );
  }
}

async function handlePeachFetch(c: any): Promise<Response> {
  const env = c.env as FeatureEnv;
  const rawURL = c.req.query("url") ?? "";
  const url = parsePublicURL(rawURL, { allowHttp: true });
  if (!url) return jsonError(400, "INVALID_PEACH_URL");
  const fresh = c.req.query("fresh") === "1";
  const accept = c.req.query("accept") || "text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8";
  const refererRaw = c.req.query("referer") ?? "";
  const refererURL = refererRaw ? parsePublicURL(refererRaw, { allowHttp: true }) : null;
  const referer = refererURL ? refererURL.toString() : null;
  const cacheKey = `peach:fetch:v2:${await sha256Hex(`${url.toString()}|${accept.slice(0, 80)}`)}`;
  if (!fresh) {
    const cached = await kvGetJson<PeachFetchResult>(env, cacheKey);
    if (cached && typeof cached.text === "string") {
      return jsonOk({ ok: true, version: FEATURE_VERSION, ...cached, cached: true });
    }
  }

  try {
    let result: PeachFetchResult;
    if (!fresh) {
      let inflight = peachInflight.get(cacheKey);
      if (!inflight) {
        let created: Promise<PeachFetchResult>;
        created = fetchPeachResult(env, url, accept, referer).finally(() => {
          if (peachInflight.get(cacheKey) === created) peachInflight.delete(cacheKey);
        });
        inflight = created;
        peachInflight.set(cacheKey, inflight);
      }
      result = await inflight;
    } else {
      result = await fetchPeachResult(env, url, accept, referer);
    }
    await kvPutJson(env, cacheKey, result, result.used_browser ? 600 : 300);
    return jsonOk({ ok: true, version: FEATURE_VERSION, ...result, cached: false });
  } catch (error) {
    if (error instanceof PeachHttpError) {
      return jsonError(error.status, error.code, error.message.slice(0, 180));
    }
    const message = error instanceof Error ? error.message : String(error);
    return jsonError(502, "PEACH_FETCH_FAILED", message.slice(0, 180));
  }
}

// ============================================================================
// 3. Hub 源广场 / BOX 内容源
// ============================================================================

type HubSession = { authorId: string; cookie: string };

async function hubLogin(key: string): Promise<HubSession> {
  const response = await fetchWithTimeout(
    `${HUB_BASE}/api/authors/login`,
    {
      method: "POST",
      headers: {
        "content-type": "application/json",
        accept: "application/json",
        "user-agent": "MOM-Cloud/1.0",
        referer: `${HUB_BASE}/`,
      },
      body: JSON.stringify({ key }),
    },
    15_000,
  );
  const text = await response.text();
  if (!response.ok) throw new Error(`HUB_LOGIN_HTTP_${response.status}`);
  let payload: any;
  try {
    payload = JSON.parse(text);
  } catch {
    throw new Error("HUB_LOGIN_INVALID_JSON");
  }
  const authorId = typeof payload?.author?.id === "string" ? payload.author.id : "";
  if (!authorId) throw new Error("HUB_LOGIN_NO_AUTHOR");
  const rawCookie = response.headers.get("set-cookie") ?? "";
  const matched = rawCookie.match(/hgplaza_author=[^;,\s]+/);
  if (!matched) throw new Error("HUB_LOGIN_NO_COOKIE");
  return { authorId, cookie: matched[0] };
}

async function hubDownloadTicket(session: HubSession, path: string): Promise<string> {
  const response = await fetchWithTimeout(
    `${HUB_BASE}/api/download-link`,
    {
      method: "POST",
      headers: {
        "content-type": "application/json",
        accept: "application/json",
        "user-agent": "MOM-Cloud/1.0",
        referer: `${HUB_BASE}/`,
        cookie: session.cookie,
      },
      body: JSON.stringify({ path, account: session.authorId, importHit: false }),
    },
    15_000,
  );
  const text = await response.text();
  if (response.status === 409) throw new Error("HUB_TICKET_CONFLICT");
  if (!response.ok) throw new Error(`HUB_TICKET_HTTP_${response.status}`);
  let payload: any;
  try {
    payload = JSON.parse(text);
  } catch {
    throw new Error("HUB_TICKET_INVALID_JSON");
  }
  const raw = typeof payload?.url === "string" ? payload.url : "";
  if (!raw) throw new Error("HUB_TICKET_NO_URL");
  return new URL(raw, HUB_BASE).toString();
}

function hubKeyFromRequest(c: any): string {
  return (c.req.header("x-mom-hub-key") ?? c.req.query("key") ?? "").trim();
}

async function handleHubCatalog(c: any): Promise<Response> {
  const env = c.env as FeatureEnv;
  const key = hubKeyFromRequest(c);
  if (!key) return jsonError(400, "MISSING_HUB_KEY");
  const cacheKey = `hub:catalog:v2:${await sha256Hex(key)}`;
  if (c.req.query("refresh") !== "1") {
    const cached = await kvGetJson<{ raw: string; updated_at: number }>(env, cacheKey);
    if (cached && typeof cached.raw === "string") {
      return new Response(cached.raw, {
        status: 200,
        headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store", "x-mom-hub-cache": "hit" },
      });
    }
  }
  try {
    const session = await hubLogin(key);
    const response = await fetchWithTimeout(
      `${HUB_BASE}/api/catalog`,
      {
        headers: {
          accept: "application/json",
          "user-agent": "MOM-Cloud/1.0",
          referer: `${HUB_BASE}/`,
          cookie: session.cookie,
        },
      },
      20_000,
    );
    const raw = await response.text();
    if (!response.ok) {
      if (response.status === 401 || response.status === 403) return jsonError(401, "HUB_UNAUTHORIZED");
      return jsonError(502, `HUB_CATALOG_HTTP_${response.status}`);
    }
    await kvPutJson(env, cacheKey, { raw, updated_at: nowMs() }, 600);
    return new Response(raw, {
      status: 200,
      headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store", "x-mom-hub-cache": "miss" },
    });
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    if (/HTTP_401|HTTP_403|UNAUTHORIZED/.test(message)) return jsonError(401, "HUB_UNAUTHORIZED", message);
    return jsonError(502, "HUB_CATALOG_FAILED", message.slice(0, 180));
  }
}

async function handleHubPackage(c: any): Promise<Response> {
  const env = c.env as FeatureEnv;
  const key = hubKeyFromRequest(c);
  if (!key) return jsonError(400, "MISSING_HUB_KEY");
  const slug = (c.req.query("slug") ?? "").trim();
  if (!/^[A-Za-z0-9._-]{1,160}$/.test(slug)) return jsonError(400, "INVALID_HUB_SLUG");
  const cacheKey = `hub:package:v2:${slug}:${await sha256Hex(key)}`;
  if (c.req.query("refresh") !== "1") {
    const cached = await kvGetJson<{ raw: string }>(env, cacheKey);
    if (cached && typeof cached.raw === "string") {
      return new Response(cached.raw, {
        status: 200,
        headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store", "x-mom-hub-cache": "hit" },
      });
    }
  }
  try {
    let session = await hubLogin(key);
    const path = `/s/${slug}.json`;
    let ticket: string;
    try {
      ticket = await hubDownloadTicket(session, path);
    } catch (error) {
      if (!(error instanceof Error) || error.message !== "HUB_TICKET_CONFLICT") throw error;
      session = await hubLogin(key);
      ticket = await hubDownloadTicket(session, path);
    }
    const response = await fetchWithTimeout(
      ticket,
      {
        headers: {
          accept: "application/json, */*",
          "user-agent": "MOM-Cloud/1.0",
          referer: `${HUB_BASE}/`,
          cookie: session.cookie,
        },
      },
      30_000,
    );
    const raw = await response.text();
    if (!response.ok) {
      if (response.status === 401 || response.status === 403) return jsonError(401, "HUB_UNAUTHORIZED");
      return jsonError(502, `HUB_PACKAGE_HTTP_${response.status}`);
    }
    try {
      JSON.parse(raw);
    } catch {
      return jsonError(502, "HUB_PACKAGE_NOT_JSON");
    }
    await kvPutJson(env, cacheKey, { raw }, 6 * 60 * 60);
    return new Response(raw, {
      status: 200,
      headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store", "x-mom-hub-cache": "miss" },
    });
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    return jsonError(502, "HUB_PACKAGE_FAILED", message.slice(0, 180));
  }
}

async function handleHubSearch(c: any): Promise<Response> {
  const env = c.env as FeatureEnv;
  const key = hubKeyFromRequest(c);
  if (!key) return jsonError(400, "MISSING_HUB_KEY");
  const q = (c.req.query("q") ?? "").trim().toLowerCase();
  const cacheKey = `hub:catalog:v2:${await sha256Hex(key)}`;
  let raw = (await kvGetJson<{ raw: string }>(env, cacheKey))?.raw ?? "";
  if (!raw) {
    const catalogResponse = await handleHubCatalog(c);
    if (catalogResponse.status !== 200) return catalogResponse;
    raw = await catalogResponse.text();
  }
  try {
    const parsed = JSON.parse(raw);
    const list = Array.isArray(parsed?.items) ? parsed.items : Array.isArray(parsed) ? parsed : [];
    const items = list.filter((item: any) => {
      if (!q) return true;
      const haystack = [
        item?.id,
        item?.slug,
        item?.name,
        item?.summary,
        item?.description,
        item?.author,
        item?.groupName,
        Array.isArray(item?.tags) ? item.tags.join(" ") : "",
      ]
        .filter((value) => typeof value === "string" || typeof value === "number")
        .join(" ")
        .toLowerCase();
      return haystack.includes(q);
    });
    return jsonOk({ ok: true, version: FEATURE_VERSION, items, total: items.length });
  } catch {
    return jsonError(502, "HUB_CATALOG_INVALID_JSON");
  }
}

async function handleBoxSource(c: any): Promise<Response> {
  const env = c.env as FeatureEnv;
  const url = parsePublicURL(c.req.query("url") ?? "", { allowHttp: true });
  if (!url) return jsonError(400, "INVALID_BOX_SOURCE_URL");
  const ua = (c.req.header("x-mom-box-ua") ?? c.req.query("ua") ?? "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15").slice(0, 240);
  const cacheKey = `box:source:v2:${await sha256Hex(`${url.toString()}|${ua}`)}`;
  if (c.req.query("fresh") !== "1") {
    const cached = await kvGetJson<{ body_b64: string; content_type: string }>(env, cacheKey);
    if (cached && typeof cached.body_b64 === "string") {
      return new Response(base64ToBytes(cached.body_b64), {
        status: 200,
        headers: {
          "content-type": cached.content_type || "application/octet-stream",
          "cache-control": "no-store",
          "x-mom-box-cache": "hit",
        },
      });
    }
  }
  try {
    const response = await fetchWithTimeout(url.toString(), { headers: { "user-agent": ua, accept: "*/*" } }, 25_000);
    if (!response.ok) return jsonError(502, `BOX_SOURCE_HTTP_${response.status}`);
    const buffer = new Uint8Array(await response.arrayBuffer());
    if (buffer.byteLength === 0) return jsonError(502, "BOX_SOURCE_EMPTY");
    if (buffer.byteLength > 4 * 1024 * 1024) return jsonError(413, "BOX_SOURCE_TOO_LARGE");
    const contentType = (response.headers.get("content-type") ?? "application/octet-stream").split(";")[0].trim();
    await kvPutJson(
      env,
      cacheKey,
      { body_b64: bytesToBase64(buffer), content_type: contentType },
      30 * 60,
    );
    return new Response(buffer, {
      status: 200,
      headers: {
        "content-type": contentType,
        "cache-control": "no-store",
        "x-mom-box-cache": "miss",
      },
    });
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    return jsonError(502, "BOX_SOURCE_FAILED", message.slice(0, 180));
  }
}

// ============================================================================
// 4. 模块网络中转 / 买瓜线路容灾
// ============================================================================

const RELAY_ALLOWED_HEADERS = new Set([
  "accept",
  "accept-language",
  "content-type",
  "authorization",
  "user-agent",
  "referer",
  "origin",
  "x-hg-public-json",
  "app-version",
  "ip",
  "platform",
  "uuid",
  "user-key",
  "timestamp",
  "sign",
  "token",
]);

async function handleModuleRelay(c: any): Promise<Response> {
  const env = c.env as FeatureEnv;
  if ((c.req.header("x-mom-relay-key") ?? "") !== RELAY_KEY) return jsonError(403, "RELAY_FORBIDDEN");
  const body = await readBodyObject(c.req.raw);
  const module = typeof body.module === "string" ? body.module.trim().toLowerCase() : "";
  if (!["one", "huangguo", "buygua"].includes(module)) return jsonError(400, "INVALID_MODULE");
  const url = parsePublicURL(typeof body.url === "string" ? body.url : "", { allowHttp: true });
  if (!url) return jsonError(400, "INVALID_RELAY_URL");
  const method = typeof body.method === "string" ? body.method.toUpperCase() : "GET";
  if (!["GET", "POST", "HEAD"].includes(method)) return jsonError(400, "INVALID_METHOD");
  const requestHeaders: Record<string, string> = {};
  if (isRecord(body.headers)) {
    for (const [key, value] of Object.entries(body.headers)) {
      const lower = key.toLowerCase();
      if (!RELAY_ALLOWED_HEADERS.has(lower) || typeof value !== "string") continue;
      requestHeaders[lower] = value.slice(0, 2000);
    }
  }
  if (!requestHeaders["user-agent"]) requestHeaders["user-agent"] = PEACH_UA;
  let requestBody: Uint8Array | undefined;
  if (method === "POST" && typeof body.body_base64 === "string" && body.body_base64) {
    try {
      requestBody = base64ToBytes(body.body_base64);
    } catch {
      return jsonError(400, "INVALID_BODY_BASE64");
    }
    if (requestBody.byteLength > 1024 * 1024) return jsonError(413, "RELAY_BODY_TOO_LARGE");
  }
  const cacheKey =
    method === "GET"
      ? `relay:v2:${module}:${await sha256Hex(`${url.toString()}|${requestHeaders.accept ?? ""}|${requestHeaders.referer ?? ""}`)}`
      : "";
  if (cacheKey && body.fresh !== true) {
    const cached = await kvGetJson<any>(env, cacheKey);
    if (cached && typeof cached.body_base64 === "string") {
      return jsonOk({ ok: true, version: FEATURE_VERSION, ...cached, cached: true });
    }
  }
  try {
    const response = await fetchWithTimeout(
      url.toString(),
      {
        method,
        headers: requestHeaders,
        body: method === "POST" ? requestBody : undefined,
        redirect: "follow",
      },
      25_000,
    );
    const buffer = new Uint8Array(await response.arrayBuffer());
    if (buffer.byteLength > 5 * 1024 * 1024) return jsonError(502, "RELAY_RESPONSE_TOO_LARGE");
    const result = {
      status: response.status,
      content_type: response.headers.get("content-type") ?? "application/octet-stream",
      final_url: response.url || url.toString(),
      body_base64: bytesToBase64(buffer),
      updated_at: nowMs(),
    };
    if (cacheKey && response.ok) await kvPutJson(env, cacheKey, result, 90);
    return jsonOk({ ok: true, version: FEATURE_VERSION, ...result });
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    return jsonError(502, "RELAY_FAILED", message.slice(0, 180));
  }
}

async function fetchBuyGuaPage(path: string): Promise<BuyGuaPageResult> {
  const controllers = BUY_GUA_HOMES.map(() => new AbortController());
  const attempts = BUY_GUA_HOMES.map(async (home, index) => {
    const target = home + path;
    const response = await fetchWithTimeout(
      target,
      {
        headers: {
          "user-agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15",
          accept: "text/html,application/xhtml+xml",
          "accept-language": "zh-CN,zh;q=0.9",
          referer: `${home}/`,
        },
      },
      12_000,
      controllers[index].signal,
    );
    if (response.status !== 200) throw new Error(`HTTP ${response.status}`);
    const html = await response.text();
    if (controllers[index].signal.aborted) throw new Error("aborted");
    if (html.length < 256) throw new Error("页面内容过短");
    let effectiveHome = home;
    try {
      effectiveHome = new URL(response.url || target).origin;
    } catch {
      effectiveHome = home;
    }
    return { html, home: effectiveHome, final_url: response.url || target, updated_at: nowMs() };
  });
  try {
    // 多个候选线路同时对冲，谁先返回有效页面就用谁；胜出后立即 abort 其余线路的请求与响应体读取。
    const result = await Promise.any(attempts);
    for (const controller of controllers) controller.abort();
    return result;
  } catch (error) {
    for (const controller of controllers) controller.abort();
    throw error;
  }
}

async function handleBuyGuaPage(c: any): Promise<Response> {
  const env = c.env as FeatureEnv;
  const path = c.req.query("path") ?? "";
  if (!path.startsWith("/") || path.startsWith("//") || path.includes("://") || path.length > 600) {
    return jsonError(400, "INVALID_BUYGUAPATH");
  }
  const fresh = c.req.query("fresh") === "1";
  const cacheKey = `buygua:page:v2:${await sha256Hex(path)}`;
  if (!fresh) {
    const cached = await kvGetJson<BuyGuaPageResult>(env, cacheKey);
    if (cached && typeof cached.html === "string") {
      return jsonOk({ ok: true, version: FEATURE_VERSION, ...cached, cached: true });
    }
  }
  try {
    let result: BuyGuaPageResult;
    if (fresh) {
      result = await fetchBuyGuaPage(path);
    } else {
      let inflight = buyGuaInflight.get(cacheKey);
      if (!inflight) {
        let created: Promise<BuyGuaPageResult>;
        created = fetchBuyGuaPage(path).finally(() => {
          if (buyGuaInflight.get(cacheKey) === created) buyGuaInflight.delete(cacheKey);
        });
        inflight = created;
        buyGuaInflight.set(cacheKey, inflight);
      }
      result = await inflight;
    }
    if (!fresh) await kvPutJson(env, cacheKey, result, 180);
    return jsonOk({ ok: true, version: FEATURE_VERSION, ...result, cached: false });
  } catch (error) {
    const errors = error instanceof AggregateError ? error.errors : [error];
    const lastReason = errors
      .map((item: unknown) => (item instanceof Error ? item.message : String(item)))
      .slice(-2)
      .join("; ") || "无可用线路";
    return jsonError(502, "BUY_GUA_UNAVAILABLE", lastReason.slice(0, 180));
  }
}

async function handleOneConfig(c: any): Promise<Response> {
  const env = c.env as FeatureEnv;
  const cacheKey = "one:config:v2";
  if (c.req.query("fresh") !== "1") {
    const cached = await kvGetJson<{ raw: string }>(env, cacheKey);
    if (cached && typeof cached.raw === "string") {
      return new Response(cached.raw, {
        status: 200,
        headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store", "x-mom-one-cache": "hit" },
      });
    }
  }
  try {
    const response = await fetchWithTimeout(
      ONE_CONFIG_URL,
      { headers: { "user-agent": PEACH_UA, accept: "application/json" } },
      15_000,
    );
    if (!response.ok) return jsonError(502, `ONE_CONFIG_HTTP_${response.status}`);
    const raw = await response.text();
    JSON.parse(raw);
    await kvPutJson(env, cacheKey, { raw }, 1800);
    return new Response(raw, {
      status: 200,
      headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store", "x-mom-one-cache": "miss" },
    });
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    return jsonError(502, "ONE_CONFIG_FAILED", message.slice(0, 180));
  }
}

// ============================================================================
// 5. 图片处理代理
// ============================================================================

const IMAGE_FORMATS = new Set(["jpeg", "jpg", "png", "webp", "avif"]);

async function handleImageProxy(c: any): Promise<Response> {
  const raw = c.req.query("url") ?? "";
  const url = parsePublicURL(raw, { allowHttp: true });
  if (!url) return jsonError(400, "INVALID_IMAGE_URL");
  const rawMode = c.req.query("raw") === "1";
  const widthRaw = Number(c.req.query("w") ?? "0");
  const width = Number.isFinite(widthRaw) && widthRaw > 0 ? Math.min(Math.max(Math.floor(widthRaw), 32), 2000) : 0;
  const heightRaw = Number(c.req.query("h") ?? "0");
  const height = Number.isFinite(heightRaw) && heightRaw > 0 ? Math.min(Math.max(Math.floor(heightRaw), 32), 2000) : 0;
  const formatRaw = (c.req.query("fmt") ?? "").trim().toLowerCase();
  const format = IMAGE_FORMATS.has(formatRaw) ? (formatRaw === "jpg" ? "jpeg" : formatRaw) : "";
  const qualityRaw = Number(c.req.query("q") ?? "82");
  const quality = Number.isFinite(qualityRaw) ? Math.min(Math.max(Math.floor(qualityRaw), 1), 95) : 82;
  const refererRaw = c.req.query("referer") ?? "";
  const refererURL = refererRaw ? parsePublicURL(refererRaw, { allowHttp: true }) : null;
  const referer = refererURL ? refererURL.toString() : `${url.protocol}//${url.host}/`;

  const headers: Record<string, string> = {
    "user-agent": PEACH_UA,
    accept: rawMode ? "*/*" : "image/avif,image/webp,image/apng,image/*,*/*;q=0.8",
    "accept-language": "zh-CN,zh;q=0.9,ja;q=0.6,en;q=0.5",
    referer,
  };
  const fetchImage = async (withResize: boolean): Promise<Response> => {
    const init: any = { method: "GET", headers, redirect: "follow" };
    if (withResize) {
      init.cf = {
        cacheEverything: true,
        cacheTtl: 604800,
        image: {
          ...(width ? { width } : {}),
          ...(height ? { height } : {}),
          ...(format ? { format } : {}),
          ...(format ? { quality } : {}),
        },
      };
    }
    return await fetchWithTimeout(url.toString(), init, 20_000);
  };

  const cacheKeyString = JSON.stringify([url.toString(), rawMode, width, height, format, quality, referer]);
  const edgeCacheKey = new Request(`${EDGE_CACHE_BASE}/image/${await sha256Hex(cacheKeyString)}`, { method: "GET" });
  const edgeCache = typeof caches !== "undefined" && (caches as any).default ? (caches as any).default as Cache : null;
  if (edgeCache) {
    try {
      const hit = await edgeCache.match(edgeCacheKey);
      if (hit) return hit;
    } catch {
      // ignore cache errors
    }
  }

  const singleflightKey = await sha256Hex(cacheKeyString);
  let inflight = imageInflight.get(singleflightKey);
  if (!inflight) {
    let created: Promise<ImageResult>;
    created = (async (): Promise<ImageResult> => {
      let upstream: Response;
      try {
        upstream = await fetchImage(!rawMode && Boolean(width || height || format));
        if (!upstream.ok && !rawMode && (width || height || format)) {
          upstream = await fetchImage(false);
        }
      } catch {
        return { ok: false, status: 502, code: "IMAGE_SOURCE_UNREACHABLE" };
      }
      if (upstream.status === 404) return { ok: false, status: 404, code: "IMAGE_NOT_FOUND" };
      if (!upstream.ok) return { ok: false, status: 502, code: `IMAGE_HTTP_${upstream.status}` };
      const responseType = (upstream.headers.get("content-type") ?? "application/octet-stream").split(";")[0].trim().toLowerCase();
      const allowedRaw = !responseType.includes("html") && !responseType.includes("json");
      if (rawMode ? !allowedRaw : !responseType.startsWith("image/")) {
        return { ok: false, status: 502, code: rawMode ? "IMAGE_RAW_NOT_BINARY" : "IMAGE_NOT_IMAGE" };
      }
      const body = await upstream.arrayBuffer();
      if (body.byteLength === 0) return { ok: false, status: 502, code: "IMAGE_EMPTY" };
      if (body.byteLength > 8 * 1024 * 1024) return { ok: false, status: 413, code: "IMAGE_TOO_LARGE" };
      return { ok: true, body, contentType: responseType };
    })().finally(() => {
      if (imageInflight.get(singleflightKey) === created) imageInflight.delete(singleflightKey);
    });
    imageInflight.set(singleflightKey, created);
    inflight = created;
  }
  const result = await inflight;
  if (!result.ok) return jsonError(result.status, result.code);
  const responseHeaders = new Headers({
    "content-type": result.contentType,
    "content-length": String(result.body.byteLength),
    "cache-control": "public, max-age=604800, immutable",
    "access-control-allow-origin": "*",
    "x-mom-image-cache": "edge-proxy",
  });
  const response = new Response(result.body, { status: 200, headers: responseHeaders });
  if (edgeCache) {
    try {
      const cachePut = edgeCache.put(edgeCacheKey, response.clone());
      try {
        c.executionCtx.waitUntil(cachePut.catch(() => undefined));
      } catch {
        void cachePut.catch(() => undefined);
      }
    } catch {
      // ignore cache write errors
    }
  }
  return response;
}

// ============================================================================
// 6. 远程配置与功能开关
// ============================================================================

const DEFAULT_REMOTE_CONFIG = {
  version: 1,
  updated_at: 0,
  cloud_features: {
    peach: true,
    flash: true,
    hub: true,
    box: true,
    one: true,
    huangguo: true,
    buygua: true,
    images: true,
    remote_config: true,
  },
  modules: {
    jav: true,
    ltx: true,
    peach: true,
    flash: true,
    hub: true,
    box: true,
    one: true,
    huangguo: true,
    buygua: true,
  },
  limits: {
    flash_page_size: 20,
    flash_query_page_size: 20,
    image_max_width: 1600,
    peach_cache_ttl: 300,
  },
  ui: {
    cloud_toggle_subtitle: "刮削 / 快闪 / 目录 / 图片走云端",
    announcement_banner: "",
    update_hint: "",
  },
};

function mergeConfigObjects(base: Record<string, any>, override: Record<string, any>): Record<string, any> {
  const out: Record<string, any> = { ...base };
  for (const [key, value] of Object.entries(override)) {
    if (isRecord(value) && isRecord(base[key])) {
      out[key] = mergeConfigObjects(base[key], value);
    } else if (value !== undefined) {
      out[key] = value;
    }
  }
  return out;
}

const REMOTE_CONFIG_CACHE_TTL_MS = 30_000;
let remoteConfigCache: { at: number; value: { config: Record<string, any>; updated_at: number } } | null = null;

async function readRemoteConfig(env: FeatureEnv): Promise<{ config: Record<string, any>; updated_at: number }> {
  if (remoteConfigCache && nowMs() - remoteConfigCache.at < REMOTE_CONFIG_CACHE_TTL_MS) {
    return remoteConfigCache.value;
  }
  let value: { config: Record<string, any>; updated_at: number } = {
    config: { ...DEFAULT_REMOTE_CONFIG, updated_at: 0 },
    updated_at: 0,
  };
  try {
    const row = await env.DB.prepare("SELECT key, value, updated_at FROM app_config WHERE key = ?")
      .bind("remote.config.v1")
      .first<{ key: string; value: string; updated_at: number }>();
    if (row && row.value) {
      const parsed = JSON.parse(row.value);
      if (isRecord(parsed)) {
        value = { config: mergeConfigObjects(DEFAULT_REMOTE_CONFIG as any, parsed), updated_at: row.updated_at || 0 };
      }
    }
  } catch {
    // 表缺失或 JSON 损坏时返回默认配置
  }
  remoteConfigCache = { at: nowMs(), value };
  return value;
}

async function handleRemoteConfig(c: any): Promise<Response> {
  const env = c.env as FeatureEnv;
  const { config, updated_at } = await readRemoteConfig(env);
  return jsonOk({ ok: true, version: FEATURE_VERSION, item: { ...config, updated_at }, updated_at });
}

async function handleAdminRemoteConfigPut(c: any): Promise<Response> {
  const env = c.env as FeatureEnv;
  const body = await readBodyObject(c.req.raw);
  const normalized: Record<string, any> = {};
  for (const key of ["version", "cloud_features", "modules", "limits", "ui"]) {
    if (!(key in body)) continue;
    const value = body[key];
    if (key === "version") {
      if (typeof value === "number" && Number.isFinite(value)) normalized.version = Math.floor(value);
      continue;
    }
    if (!isRecord(value)) return jsonError(400, `INVALID_${key.toUpperCase()}`);
    if (key === "cloud_features" || key === "modules") {
      const map: Record<string, boolean> = {};
      for (const [k, v] of Object.entries(value)) {
        if (!/^[a-zA-Z0-9_.-]{1,40}$/.test(k)) return jsonError(400, "INVALID_CONFIG_KEY");
        if (typeof v !== "boolean") return jsonError(400, "INVALID_CONFIG_VALUE");
        map[k] = v;
      }
      normalized[key] = map;
    } else if (key === "limits") {
      const map: Record<string, number> = {};
      for (const [k, v] of Object.entries(value)) {
        if (!/^[a-zA-Z0-9_.-]{1,40}$/.test(k) || typeof v !== "number" || !Number.isFinite(v)) {
          return jsonError(400, "INVALID_LIMIT");
        }
        map[k] = v;
      }
      normalized[key] = map;
    } else {
      const map: Record<string, string> = {};
      for (const [k, v] of Object.entries(value)) {
        if (!/^[a-zA-Z0-9_.-]{1,40}$/.test(k) || typeof v !== "string") {
          return jsonError(400, "INVALID_UI_VALUE");
        }
        map[k] = v.slice(0, 1000);
      }
      normalized.ui = map;
    }
  }
  if (Object.keys(normalized).length === 0) return jsonError(400, "EMPTY_REMOTE_CONFIG");
  const current = await readRemoteConfig(env);
  const merged = mergeConfigObjects(current.config as any, normalized);
  remoteConfigCache = null;
  merged.updated_at = nowMs();
  const raw = JSON.stringify(merged);
  if (raw.length > 20000) return jsonError(400, "REMOTE_CONFIG_TOO_LARGE");
  await env.DB.prepare(
    `INSERT INTO app_config (key, value, updated_at) VALUES (?, ?, ?)
     ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at`,
  )
    .bind("remote.config.v1", raw, nowMs())
    .run();
  return jsonOk({ ok: true, version: FEATURE_VERSION, item: merged });
}

// ============================================================================
// 路由注册
// ============================================================================

export function createFeatureRoutes(): Hono<{ Bindings: FeatureEnv }> {
  const app = new Hono<{ Bindings: FeatureEnv }>();

  app.get("/api/flash/random", handleFlashRandom);
  app.get("/api/peach/fetch", handlePeachFetch);
  app.get("/api/hub/catalog", handleHubCatalog);
  app.get("/api/hub/package", handleHubPackage);
  app.get("/api/hub/search", handleHubSearch);
  app.get("/api/box/source", handleBoxSource);
  app.post("/api/relay", handleModuleRelay);
  app.get("/api/buygua/page", handleBuyGuaPage);
  app.get("/api/one/config", handleOneConfig);
  app.get("/api/image", handleImageProxy);
  app.get("/api/remote-config", handleRemoteConfig);
  app.get("/api/admin/remote-config", async (c) => {
    const env = c.env as FeatureEnv;
    const { config, updated_at } = await readRemoteConfig(env);
    return jsonOk({ ok: true, version: FEATURE_VERSION, item: { ...config, updated_at }, updated_at });
  });
  app.put("/api/admin/remote-config", handleAdminRemoteConfigPut);

  app.get("/api/cloud-features/meta", (c) =>
    jsonOk({
      ok: true,
      version: FEATURE_VERSION,
      features: [
        "peach_fetch_gate",
        "flash_random",
        "hub_catalog_package",
        "box_source_proxy",
        "module_relay",
        "buygua_page",
        "image_proxy",
        "remote_config",
      ],
      endpoints: [
        "/api/flash/random",
        "/api/peach/fetch",
        "/api/hub/catalog",
        "/api/hub/package",
        "/api/hub/search",
        "/api/box/source",
        "/api/relay",
        "/api/buygua/page",
        "/api/one/config",
        "/api/image",
        "/api/remote-config",
      ],
    }),
  );

  return app;
}