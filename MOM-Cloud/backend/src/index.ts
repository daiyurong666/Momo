import { Hono } from "hono";
import puppeteer from "@cloudflare/puppeteer";
import { createHmac } from "node:crypto";
import { createFeatureRoutes, browserRenderHtmlShared, markBrowserAccountUse, reserveBrowserAccount, browserAccountReadyAt } from "./features";
import { createLtxHighlightRoutes, syncLtxHighlights, refreshStaleHighlightLinks, LTX_HIGHLIGHT_OWNER } from "./ltxHighlights";
import { SqliteDatabase, createSqlMirrorDB, sqlMirrorStub } from "./sqlMirror";
import { createEmergencySnapshotMiddleware, createEmergencyAdminMiddleware } from "./emergencySnapshot";

type Bindings = {
  DB: D1Database;
  ASSETS: Fetcher;
  ADMIN_TOKEN?: string;
  ADMIN_EMAIL?: string;
  ADMIN_PASSWORD_HASH?: string;
  ADMIN_SESSION_SECRET?: string;
  APP_NAME?: string;
  CF_ACCOUNT_ID?: string;
  CF_EMAIL?: string;
  CF_API_KEY?: string;
  LTX_COOKIE?: string;
  LTX_ACCOUNT_POOL_ENABLED?: string;
  LTX_GATE_USER_AGENT?: string;
  LTX_D1_PAUSE_UNTIL?: string;
  LTX_CACHE?: KVNamespace;
  JAVCOSMOS_COOKIE?: string;
  BROWSER?: any;
  SQLDB?: DurableObjectNamespace;
  SQL_MIRROR?: string;
  D1_EMERGENCY_UNTIL?: string;
  D1_CRON_DISABLED?: string;
};

type AnnouncementRow = {
  id: number;
  title: string;
  body: string;
  published: number;
  created_at: number;
  updated_at: number;
};

type SourceHealthRow = {
  source_id: string;
  name: string;
  status: string;
  detail: string;
  latency_ms: number | null;
  checked_at: number;
  updated_at: number;
  check_url: string;
  enabled: number;
  category: string;
  kind: string;
  weight: number;
  probe_result: string;
  probe_http_status: number | null;
  probe_error: string;
  last_probed_at: number | null;
};

type PublicSourceHealthRow = Omit<SourceHealthRow, "check_url">;

type ConfigRow = {
  key: string;
  value: string;
  updated_at: number;
};

type MetadataRow = {
  cache_key: string;
  source_id: string;
  code: string;
  payload_json: string;
  expires_at: number;
  updated_at: number;
};

type JavSyncQueueRow = {
  code: string;
  status: string;
  attempts: number;
  last_error: string;
  source_id: string;
  cover_url: string;
  created_at: number;
  updated_at: number;
  synced_at: number | null;
};

type JavWorkSourceRow = {
  code: string;
  source_id: string;
  title: string;
  actresses_json: string;
  genres_json: string;
  studio: string;
  release_date: string;
  cover_url: string;
  stills_json: string;
  payload_json: string;
  updated_at: number;
};

type JavWorkRow = {
  code: string;
  title: string;
  actresses_json: string;
  genres_json: string;
  studio: string;
  release_date: string;
  cover_url: string;
  stills_json: string;
  source_id: string;
  payload_json: string;
  expires_at: number | null;
  created_at: number;
  updated_at: number;
};

type JavActressRow = {
  name: string;
  name_ja: string;
  avatar_url: string;
  profile_json: string;
  updated_at: number;
};

type LtxItemRow = {
  item_id: string;
  code: string;
  title: string;
  category: string;
  actresses_json: string;
  tags_json: string;
  cover_url: string;
  detail_url: string;
  magnet: string;
  ed2k: string;
  published_at: number | null;
  active: number;
  payload_json: string;
  resource_meta_json?: string;
  link_checked_at?: number;
  link_error?: string;
  last_seen_at?: number;
  claimed_links_json?: string;
  created_at: number;
  updated_at: number;
};

type LtxRunRow = {
  id: number;
  started_at: number;
  finished_at: number;
  mode: string;
  total: number;
  upserted: number;
  deactivated: number;
  message: string;
};

type LtxCatalogStateRow = {
  id: number;
  codes_json: string;
  total: number;
  synced_at: number;
  source_updated_at: number;
  snapshot?: string;
  updated_at?: number;
  sync_offset?: number;
  sync_total?: number;
  sync_snapshot?: string;
  sync_marker?: number;
  sync_started_at?: number;
};

class HttpError extends Error {
  status: number;
  constructor(status: number, message: string) {
    super(message);
    this.status = status;
  }
}

const app = new Hono<{ Bindings: Bindings }>();


type CloudLogInput = {
  level?: "info" | "warn" | "error";
  category?: string;
  path?: string;
  method?: string;
  status?: number | null;
  duration_ms?: number | null;
  code?: string;
  message?: string;
  meta?: Record<string, unknown> | null;
};

async function recordCloudLog(env: Bindings, input: CloudLogInput): Promise<void> {
  const entry = {
    ts: now(),
    level: input.level ?? "info",
    category: (input.category ?? "general").slice(0, 48),
    path: (input.path ?? "").slice(0, 240),
    method: (input.method ?? "").slice(0, 12),
    status: typeof input.status === "number" ? input.status : null,
    duration_ms: typeof input.duration_ms === "number" ? Math.round(input.duration_ms) : null,
    code: (input.code ?? "").slice(0, 80),
    message: (input.message ?? "").slice(0, 500),
    meta_json: input.meta ? JSON.stringify(input.meta).slice(0, 1200) : "",
  };
  try {
    console.log(`[cloudlog] ${JSON.stringify(entry)}`);
  } catch { /* ignore */ }
  if (!env?.DB) return;
  try {
    await env.DB.prepare(
      `INSERT INTO cloud_logs (ts, level, category, path, method, status, duration_ms, code, message, meta_json)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
    ).bind(
      entry.ts,
      entry.level,
      entry.category,
      entry.path,
      entry.method,
      entry.status,
      entry.duration_ms,
      entry.code,
      entry.message,
      entry.meta_json,
    ).run();
  } catch {
    // 日志表缺失或 D1 写入额度耗尽时不影响业务响应。
  }
}

function scheduleCloudLog(c: any, input: CloudLogInput): void {
  try {
    const ctx = c.executionCtx;
    if (ctx && typeof ctx.waitUntil === "function") {
      ctx.waitUntil(recordCloudLog(c.env, input).catch(() => undefined));
      return;
    }
  } catch { /* 无 ExecutionContext */ }
  void recordCloudLog(c.env, input).catch(() => undefined);
}


// API 默认不缓存，避免目录总数/同步状态被边缘或浏览器旧响应覆盖；封面代理自带 7 天缓存头，保留其设置。
app.use("/api/*", async (c, next) => {
  await next();
  if (!c.res.headers.has("cache-control")) {
    c.res.headers.set("cache-control", "no-store");
  }
});
app.use("/api/*", createEmergencySnapshotMiddleware());
app.use("/api/*", async (c, next) => {
  const started = now();
  const path = c.req.path;
  const method = c.req.method;
  const skip = path.startsWith("/api/logs") || path === "/api/health" || path === "/api";
  let failure: unknown = null;
  try {
    await next();
  } catch (error) {
    failure = error;
    throw error;
  } finally {
    if (!skip) {
      try {
        const elapsed = now() - started;
        let status = c.res?.status ?? (failure ? 500 : 200);
        let code = "";
        let detail = "";
        if (failure instanceof HttpError) {
          status = failure.status;
          code = failure.message.split(":")[0].trim().slice(0, 80);
          detail = failure.message.slice(0, 300);
        } else if (failure) {
          code = "INTERNAL_ERROR";
          detail = (failure instanceof Error ? failure.message : String(failure)).slice(0, 300);
        } else if (status >= 400 && c.res) {
          try {
            const parsed = JSON.parse(await c.res.clone().text());
            if (isRecord(parsed) && typeof parsed.error === "string") {
              code = parsed.error.split(":")[0].trim().slice(0, 80);
            }
            if (isRecord(parsed) && typeof parsed.message === "string") {
              detail = parsed.message.slice(0, 200);
            }
          } catch { /* non-json error */ }
        }
        const isImage = path === "/api/image" || path === "/api/cover";
        const slow = elapsed >= (isImage ? 4_000 : 1_800);
        if (failure || status >= 400 || slow) {
          const input: CloudLogInput = {
            level: failure || status >= 500 ? "error" : status >= 400 ? "warn" : "info",
            category: isImage ? "image" : "http",
            path,
            method,
            status,
            duration_ms: elapsed,
            code,
            message: detail || code || (slow ? "slow_request" : ""),
          };
          try {
            const ctx = c.executionCtx;
            if (ctx && typeof ctx.waitUntil === "function") {
              ctx.waitUntil(recordCloudLog(c.env, input).catch(() => undefined));
            } else {
              void recordCloudLog(c.env, input);
            }
          } catch {
            void recordCloudLog(c.env, input);
          }
        }
      } catch { /* 日志异常不能影响 API */ }
    }
  }
});

const SOURCE_STATUSES = new Set([
  "usable",
  "partial",
  "gate_passed",
  "restricted",
  "miss",
  "failed",
  "untested",
]);

const PROBE_RESULTS = new Set(["untested", "ok", "blocked", "error", "skipped"]);
const SOURCE_ID_RE = /^[a-z0-9][a-z0-9_-]{0,63}$/i;
const TAG_RE = /^[a-z0-9][a-z0-9_-]{0,31}$/i;
const LTX_ITEM_ID_RE = /^[A-Za-z0-9][A-Za-z0-9._:@-]{0,127}$/;
const VERSION = "0.12.4";
const AUTO_GATE_LABEL = "自动过门可用";

const BROWSER_UA =
  "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36";
const LTX_BASE_URL = "https://ltxlib.dpdns.org";
const LTX_DMM_SERIES_ONE = new Set(
  "AEGE.AKDL.DANDY.DLDSS.DRPT.DVDES.FNS.FSDSS.FSET.FTAV.HAWA.HBAD.HNAMH.IENF.INDI.KIRE.MSFH.MTALL.NAMH.NAMHVR.NHDTA.NHDTB.NHDTC.NOSKN.PFT.PIH.RCTD.SDAB.SDAM.SDDE.SDEN.SDJS.SDMT.SDMU.SDNM.SDSI.SGKI.STAR.STARS.START.SUN.SVDVD.SVFLA.SVMGM.SVVRT.SW.SYBI".split("."),
);
const LTX_DMM_SERIES_118 = new Set(
  ["ABP", "ABS", "BGN", "CHN", "DOCP", "EDD", "EIKR", "EVO", "FRD", "GNAB", "INU", "JBS", "JOB", "MAS", "MEK", "PXH", "SGA", "SRS", "TEM", "WAT", "YRZ"],
);

// 34 个刮削源的默认探测地址，与 MOM/MOMScrapeSourceCatalog.swift 保持一致。
const SOURCE_CHECK_URLS: Record<string, string> = {
  dmm: "https://api.video.dmm.co.jp/graphql",
  fanza: "https://www.dmm.co.jp/",
  "1pondo": "https://www.1pondo.tv/",
  prestige: "https://www.prestige-av.com/",
  mgstage: "https://www.mgstage.com/",
  faleno: "https://faleno.jp/",
  dahlia: "https://dahlia-av.jp/",
  makers: "https://www.s1s1s1.com/",
  fc2: "https://adult.contents.fc2.com/",
  fc2cmadb: "https://fc2cmadb.com/",
  fc2ppvdb: "https://fc2ppv-db.com/",
  javten: "https://javten.com/",
  javarchive: "https://javarchive.com/",
  sougouwiki: "https://seesaawiki.jp/w/sougouwiki/",
  av_neme: "https://seesaawiki.jp/av_neme/",
  av_name: "https://seesaawiki.jp/av_name/",
  javranking: "https://javranking.cc/zh-hans/",
  "123av": "https://123av.com/cn/",
  jable: "https://jable.tv/",
  javday: "https://www.javday.one/",
  whos: "https://whos.tv/",
  avbase: "https://www.avbase.net/",
  javbus: "https://www.javbus.com/",
  javdb: "https://javdb.com/",
  freejavbt: "https://freejavbt.com/",
  airav: "https://airavmk.com/",
  avsox: "https://avsox.click/",
  stashdb: "https://stashdb.org/",
  theporndb: "https://theporndb.net/",
  "vixen-network": "https://www.vixen.com/",
};

function now(): number {
  return Date.now();
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

async function readJson(request: Request): Promise<Record<string, unknown>> {
  let body: unknown;
  try {
    body = await request.json();
  } catch {
    throw new HttpError(400, "INVALID_JSON");
  }
  if (!isRecord(body)) throw new HttpError(400, "INVALID_BODY");
  return body;
}

function requiredString(body: Record<string, unknown>, key: string, max: number): string {
  const value = body[key];
  if (typeof value !== "string") throw new HttpError(400, `INVALID_${key.toUpperCase()}`);
  const trimmed = value.trim();
  if (!trimmed || trimmed.length > max) throw new HttpError(400, `INVALID_${key.toUpperCase()}`);
  return trimmed;
}

function optionalString(body: Record<string, unknown>, key: string, max: number): string {
  const value = body[key];
  if (value === undefined || value === null) return "";
  if (typeof value !== "string") throw new HttpError(400, `INVALID_${key.toUpperCase()}`);
  const trimmed = value.trim();
  if (trimmed.length > max) throw new HttpError(400, `INVALID_${key.toUpperCase()}`);
  return trimmed;
}

function optionalInteger(
  body: Record<string, unknown>,
  key: string,
  min: number,
  max: number,
  fallback: number,
): number {
  const value = body[key];
  if (value === undefined || value === null || value === "") return fallback;
  const num = Number(value);
  if (!Number.isFinite(num) || !Number.isInteger(num) || num < min || num > max) {
    throw new HttpError(400, `INVALID_${key.toUpperCase()}`);
  }
  return num;
}

function optionalBoolean(body: Record<string, unknown>, key: string, fallback: boolean): boolean {
  const value = body[key];
  if (value === undefined || value === null) return fallback;
  if (typeof value === "boolean") return value;
  if (value === 0 || value === 1) return value === 1;
  if (value === "0" || value === "1") return value === "1";
  if (value === "true" || value === "false") return value === "true";
  throw new HttpError(400, `INVALID_${key.toUpperCase()}`);
}

function optionalTimestamp(value: unknown, key: string): number | null {
  if (value === undefined || value === null || value === "") return null;
  if (typeof value === "number" && Number.isFinite(value) && value >= 0) return Math.round(value);
  if (typeof value === "string") {
    const parsed = Date.parse(value);
    if (!Number.isNaN(parsed) && parsed >= 0) return parsed;
  }
  throw new HttpError(400, `INVALID_${key.toUpperCase()}`);
}

function parseStringArray(
  value: unknown,
  key: string,
  maxItemLength: number,
  maxCount: number,
): string[] {
  if (value === undefined || value === null) return [];
  if (!Array.isArray(value)) throw new HttpError(400, `INVALID_${key.toUpperCase()}`);
  const result: string[] = [];
  for (const item of value) {
    if (typeof item !== "string") throw new HttpError(400, `INVALID_${key.toUpperCase()}`);
    const trimmed = item.trim();
    if (!trimmed) continue;
    if (trimmed.length > maxItemLength) throw new HttpError(400, `INVALID_${key.toUpperCase()}`);
    if (!result.includes(trimmed)) result.push(trimmed);
    if (result.length > maxCount) throw new HttpError(400, `INVALID_${key.toUpperCase()}`);
  }
  return result;
}

function parseSourceId(raw: string): string {
  const value = raw.trim();
  if (!SOURCE_ID_RE.test(value)) throw new HttpError(400, "INVALID_SOURCE_ID");
  return value;
}

function parseCode(raw: string): string {
  const value = raw.trim().toUpperCase();
  if (!/^[A-Z0-9][A-Z0-9._-]{0,63}$/.test(value)) throw new HttpError(400, "INVALID_CODE");
  return value;
}

function parseLtxItemId(raw: string): string {
  const value = raw.trim();
  if (!LTX_ITEM_ID_RE.test(value)) throw new HttpError(400, "INVALID_ITEM_ID");
  return value;
}

function parseLimit(raw: string | undefined, fallback = 20, max = 100): number {
  if (!raw) return fallback;
  const n = Number(raw);
  if (!Number.isFinite(n) || !Number.isInteger(n) || n < 1 || n > max) {
    throw new HttpError(400, "INVALID_LIMIT");
  }
  return n;
}

function parseOffset(raw: string | undefined, max = 1_000_000): number {
  if (!raw) return 0;
  const n = Number(raw);
  if (!Number.isFinite(n) || !Number.isInteger(n) || n < 0 || n > max) {
    throw new HttpError(400, "INVALID_OFFSET");
  }
  return n;
}

function parseNonNegativeTimestamp(raw: string | undefined, key: string): number | null {
  if (!raw) return null;
  const n = Number(raw);
  if (!Number.isFinite(n) || n < 0) throw new HttpError(400, `INVALID_${key.toUpperCase()}`);
  return Math.round(n);
}

function likeTerm(raw: string): string {
  return `%${raw.replace(/[\\%_]/g, "\\$&")}%`;
}

function parseJsonAny(raw: string): unknown {
  try {
    return JSON.parse(raw) as unknown;
  } catch {
    return {};
  }
}

function parseJsonArray(raw: string): string[] {
  try {
    const value = JSON.parse(raw) as unknown;
    return Array.isArray(value) ? value.filter((item): item is string => typeof item === "string") : [];
  } catch {
    return [];
  }
}

function parsePayload(value: unknown): { json: string; size: number } {
  const payload = value === undefined ? {} : value;
  let json: string;
  try {
    json = JSON.stringify(payload);
  } catch {
    throw new HttpError(400, "INVALID_PAYLOAD");
  }
  if (json === undefined) json = "{}";
  if (json.length > 100_000) throw new HttpError(400, "PAYLOAD_TOO_LARGE");
  return { json, size: json.length };
}

function parseTtl(value: unknown, fallback: number | null): number | null {
  if (value === undefined || value === null) return fallback;
  const num = Number(value);
  if (!Number.isFinite(num) || num < 60 || num > 2_592_000) {
    throw new HttpError(400, "INVALID_TTL_SECONDS");
  }
  return Math.round(num);
}

async function sha256(value: string): Promise<Uint8Array> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return new Uint8Array(digest);
}

async function tokensEqual(provided: string, expected: string): Promise<boolean> {
  const [a, b] = await Promise.all([sha256(provided), sha256(expected)]);
  let diff = 0;
  for (let i = 0; i < a.length; i += 1) diff |= a[i] ^ b[i];
  return diff === 0;
}

function bytesEqual(left: Uint8Array, right: Uint8Array): boolean {
  if (left.length !== right.length) return false;
  let diff = 0;
  for (let i = 0; i < left.length; i += 1) diff |= left[i] ^ right[i];
  return diff === 0;
}

function base64UrlEncode(bytes: Uint8Array): string {
  let binary = "";
  for (let i = 0; i < bytes.length; i += 1) binary += String.fromCharCode(bytes[i]);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

function base64UrlDecode(text: string): Uint8Array | null {
  try {
    const normalized = text.replace(/-/g, "+").replace(/_/g, "/");
    const padded = normalized + "===".slice((normalized.length + 3) % 4);
    const binary = atob(padded);
    const bytes = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i += 1) bytes[i] = binary.charCodeAt(i);
    return bytes;
  } catch {
    return null;
  }
}

async function adminPasswordHash(password: string): Promise<string> {
  const encoder = new TextEncoder();
  const key = await crypto.subtle.importKey("raw", encoder.encode(password), "PBKDF2", false, ["deriveBits"]);
  const bits = await crypto.subtle.deriveBits(
    { name: "PBKDF2", salt: encoder.encode("mom-cloud-admin-v1"), iterations: 100000, hash: "SHA-256" },
    key,
    256,
  );
  return Array.from(new Uint8Array(bits)).map((byte) => byte.toString(16).padStart(2, "0")).join("");
}

async function adminSessionSecret(env: Bindings): Promise<string> {
  return env.ADMIN_SESSION_SECRET?.trim() || env.ADMIN_TOKEN?.trim() || "";
}

async function hmacSha256Bytes(secret: string, data: string): Promise<Uint8Array> {
  const encoder = new TextEncoder();
  const key = await crypto.subtle.importKey("raw", encoder.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const signature = await crypto.subtle.sign("HMAC", key, encoder.encode(data));
  return new Uint8Array(signature);
}

const ADMIN_SESSION_TTL_SECONDS = 7 * 24 * 60 * 60;

async function createAdminSession(env: Bindings, email: string): Promise<{ token: string; expiresAt: number }> {
  const secret = await adminSessionSecret(env);
  if (!secret) throw new HttpError(503, "ADMIN_SESSION_NOT_CONFIGURED");
  const nowSeconds = Math.floor(Date.now() / 1000);
  const expiresAt = nowSeconds + ADMIN_SESSION_TTL_SECONDS;
  const payload = base64UrlEncode(new TextEncoder().encode(JSON.stringify({ sub: email, iat: nowSeconds, exp: expiresAt })));
  const signature = base64UrlEncode(await hmacSha256Bytes(secret, payload));
  return { token: `${payload}.${signature}`, expiresAt };
}

async function verifyAdminSession(env: Bindings, token: string): Promise<string | null> {
  const secret = await adminSessionSecret(env);
  const expectedEmail = env.ADMIN_EMAIL?.trim().toLowerCase() || "";
  if (!secret || !expectedEmail) return null;
  const parts = token.split(".");
  if (parts.length !== 2) return null;
  const [payloadPart, signaturePart] = parts;
  const expectedSignature = await hmacSha256Bytes(secret, payloadPart);
  const providedSignature = base64UrlDecode(signaturePart);
  if (!providedSignature || !bytesEqual(expectedSignature, providedSignature)) return null;
  const payloadBytes = base64UrlDecode(payloadPart);
  if (!payloadBytes) return null;
  try {
    const parsed = JSON.parse(new TextDecoder().decode(payloadBytes));
    if (!isRecord(parsed)) return null;
    const sub = typeof parsed.sub === "string" ? parsed.sub.toLowerCase() : "";
    const exp = typeof parsed.exp === "number" ? parsed.exp : 0;
    if (!sub || exp <= Math.floor(Date.now() / 1000)) return null;
    if (!(await tokensEqual(sub, expectedEmail))) return null;
    return sub;
  } catch {
    return null;
  }
}

async function runBatched(db: D1Database, statements: D1PreparedStatement[], chunkSize = 40): Promise<void> {
  for (let i = 0; i < statements.length; i += chunkSize) {
    await db.batch(statements.slice(i, i + chunkSize));
  }
}

function decodeHtmlEntities(input: string): string {
  return input
    .replace(/&nbsp;/gi, " ")
    .replace(/&amp;/gi, "&")
    .replace(/&quot;/gi, '"')
    .replace(/&#39;|&#x27;/gi, "'")
    .replace(/&lt;/gi, "<")
    .replace(/&gt;/gi, ">")
    .replace(/&#(\d+);/g, (_match, code: string) => {
      const value = Number(code);
      return Number.isFinite(value) && value > 0 && value <= 0x10ffff ? String.fromCodePoint(value) : "";
    });
}

function cleanHtmlText(input: string): string {
  return decodeHtmlEntities(input.replace(/<script[\s\S]*?<\/script>/gi, " ").replace(/<[^>]+>/g, " "))
    .replace(/\s+/g, " ")
    .trim();
}

function firstMatch(pattern: string, text: string, flags = ""): string {
  try {
    const match = new RegExp(pattern, flags).exec(text);
    return match && typeof match[1] === "string" ? match[1] : "";
  } catch {
    return "";
  }
}

function uniqueStrings(values: unknown, maxItemLength: number, maxCount: number): string[] {
  if (!Array.isArray(values)) return [];
  const output: string[] = [];
  for (const value of values) {
    if (typeof value !== "string") continue;
    const trimmed = value.trim();
    if (!trimmed || trimmed.length > maxItemLength) continue;
    if (!output.includes(trimmed)) output.push(trimmed);
    if (output.length >= maxCount) break;
  }
  return output;
}

function absoluteUrl(value: string, base: string): string {
  const trimmed = value.trim();
  if (!trimmed) return "";
  try {
    return new URL(trimmed, base).toString();
  } catch {
    return "";
  }
}

type FetchTextResult = {
  status: number;
  text: string;
  url: string;
  headers: Headers;
};

async function fetchText(
  url: string,
  options: {
    method?: string;
    headers?: Record<string, string>;
    body?: string;
    timeoutMs?: number;
    redirect?: "follow" | "manual" | "error";
  } = {},
): Promise<FetchTextResult> {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), options.timeoutMs ?? 12_000);
  try {
    const response = await fetch(url, {
      method: options.method ?? "GET",
      headers: options.headers,
      body: options.body,
      redirect: options.redirect ?? "follow",
      signal: controller.signal,
    });
    const text = await response.text();
    return {
      status: response.status,
      text,
      url: response.url || url,
      headers: response.headers,
    };
  } finally {
    clearTimeout(timeout);
  }
}


function extractAttrValue(tag: string, name: string): string {
  const pattern = new RegExp(`(?:^|\\s)${name}\\s*=\\s*(?:"([^"]*)"|'([^']*)'|([^\\s>]+))`, "i");
  const match = pattern.exec(tag);
  if (!match) return "";
  return decodeHtmlEntities(match[1] ?? match[2] ?? match[3] ?? "").trim();
}

function extractImgAttrByClass(html: string, className: string, attr: string): string {
  const tagRe = /<img\b[^>]*>/gi;
  const classRe = new RegExp(`class\\s*=\\s*["'][^"']*\\b${className}\\b`, "i");
  for (let match = tagRe.exec(html); match; match = tagRe.exec(html)) {
    const tag = match[0];
    if (!classRe.test(tag)) continue;
    const value = extractAttrValue(tag, attr);
    if (value) return value;
  }
  return "";
}

function extractFirstImgAttr(html: string, attrs: string[]): string {
  const tagRe = /<img\b[^>]*>/gi;
  for (let match = tagRe.exec(html); match; match = tagRe.exec(html)) {
    for (const attr of attrs) {
      const value = extractAttrValue(match[0], attr);
      if (!value || /placeholder|data:image/i.test(value)) continue;
      return value;
    }
  }
  return "";
}

function looksLikeChallengeResponse(status: number, headers: Headers, html: string): boolean {
  if (status === 403 || status === 429 || status === 451 || status === 503) return true;
  if ((headers.get("cf-mitigated") ?? "").toLowerCase() === "challenge") return true;
  const head = html.slice(0, 5000);
  return /just a moment|challenge-platform|cf-browser-verification|cf-chl-|attention required|you have been blocked|error code: 1020/i.test(head);
}

async function browserRenderHtml(env: Bindings, url: string, timeoutMs = 50_000, waitUntil = "domcontentloaded"): Promise<string> {
  // 复用 features.ts 的单一浏览器队列：与 Peach/Flash 等共用并发上限、4 秒冷却与 deadline 预算；
  // 429 只返回失败让调用方快速降级，不再在队列链内 hold 住 10~15 秒。
  return browserRenderHtmlShared(env, url, { timeoutMs, waitUntil, priority: "interactive" });
}

let av123BrowserBindingChain: Promise<void> = Promise.resolve();
type Av123BrowserResolveResult = {
  detailHtml: string;
  detailUrl: string;
  card: { slug: string; title: string; cover: string; duration: string } | null;
  streamRaw: string;
};

function av123Sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, Math.max(0, ms)));
}

function isAv123BrowserRateLimit(error: unknown): boolean {
  const text = error instanceof Error ? error.message : String(error);
  return /\b429\b|rate limit|rate_limit|too many requests|unable to create new browser/i.test(text);
}

/// BROWSER 绑定在账号并发额度被占用时会直接抛 429：有限次退避重试，并与 REST 浏览器队列共享冷却时间。
async function launchAv123BrowserWithRetry(env: Bindings, maxAttempts = 3): Promise<any> {
  if (!env.BROWSER) throw new Error("AV123_BROWSER_NOT_CONFIGURED");
  let lastError: unknown = null;
  for (let attempt = 1; attempt <= maxAttempts; attempt += 1) {
    const cooldown = browserAccountReadyAt() + 4_500 - Date.now();
    if (cooldown > 0 && cooldown <= 9_000) await av123Sleep(cooldown);
    try {
      const startedAt = Date.now();
      markBrowserAccountUse(startedAt);
      reserveBrowserAccount(startedAt + 5_000);
      return await puppeteer.launch(env.BROWSER);
    } catch (error) {
      lastError = error;
      reserveBrowserAccount(Date.now() + 6_000);
      console.warn(`[av123] browser launch attempt=${attempt}/${maxAttempts} failed: ${javErrText(error).slice(0, 180)}`);
      if (!isAv123BrowserRateLimit(error) || attempt >= maxAttempts) break;
      await av123Sleep(1_400 * attempt);
    }
  }
  throw lastError instanceof Error ? lastError : new Error(String(lastError || "Unable to create browser"));
}

/// REST Browser Rendering 兜底：仅读取详情 HTML，stream JSON 仍由外层直连/浏览器绑定获取。
async function av123ResolveViaRestRender(
  env: Bindings,
  displayCode: string,
  slugGuess: string,
): Promise<Av123BrowserResolveResult> {
  const empty: Av123BrowserResolveResult = { detailHtml: "", detailUrl: "", card: null, streamRaw: "" };
  const usableDetail = (html: string): boolean => Boolean(html) && (html.includes("JSON.parse") || html.includes("player(JSON.parse"));
  const render = async (url: string): Promise<string> => {
    try {
      return await browserRenderHtmlAv123(env, url, 35_000);
    } catch (error) {
      console.warn(`[av123] rest render failed url=${url.slice(0, 120)} err=${javErrText(error).slice(0, 160)}`);
      return "";
    }
  };
  if (slugGuess) {
    const guessUrl = `https://123av.com/cn/v/${encodeURIComponent(slugGuess)}`;
    const html = await render(guessUrl);
    if (usableDetail(html)) return { detailHtml: html, detailUrl: guessUrl, card: null, streamRaw: "" };
  }
  let card: { slug: string; title: string; cover: string; duration: string } | null = null;
  const searchUrl = `https://123av.com/cn/search?keyword=${encodeURIComponent(displayCode)}`;
  const searchHtml = await render(searchUrl);
  if (searchHtml.includes("card__link")) card = find123avSearchCard(searchHtml, displayCode);
  if (!card) return empty;
  const detailUrl = `https://123av.com/cn/v/${encodeURIComponent(card.slug)}`;
  const detailHtml = await render(detailUrl);
  if (!usableDetail(detailHtml)) return empty;
  return { detailHtml, detailUrl, card, streamRaw: "" };
}

/// 单次 BROWSER 绑定会话完成 123AV 详情 + 播放器 stream JSON 读取，避免一次解析多次启动浏览器触发账号 429。
async function av123BrowserResolve(env: Bindings, displayCode: string, slugGuess: string): Promise<Av123BrowserResolveResult> {
  const empty: Av123BrowserResolveResult = { detailHtml: "", detailUrl: "", card: null, streamRaw: "" };
  if (!env.BROWSER) return empty;
  const previous = av123BrowserBindingChain;
  let release: () => void = () => undefined;
  av123BrowserBindingChain = new Promise<void>((resolve) => { release = resolve; });
  await previous.catch(() => undefined);
  let browser: any = null;
  try {
    browser = await launchAv123BrowserWithRetry(env, 3);
    const page = await browser.newPage();
    await page.setUserAgent(IPHONE_UA);
    await page.setExtraHTTPHeaders({
      referer: "https://123av.com/cn/",
      "accept-language": "zh-CN,zh;q=0.9,en;q=0.8",
    });
    const navigate = async (url: string): Promise<{ status: number; html: string }> => {
      const response = await page.goto(url, { waitUntil: "domcontentloaded", timeout: 30_000 });
      const html = await page.content();
      return { status: response?.status?.() ?? 0, html: typeof html === "string" ? html : "" };
    };
    const usableDetail = (html: string): boolean => html.includes("JSON.parse") || html.includes("player(JSON.parse");
    let card: { slug: string; title: string; cover: string; duration: string } | null = null;
    let detailUrl = "";
    let detailHtml = "";
    if (slugGuess) {
      const guessUrl = `https://123av.com/cn/v/${encodeURIComponent(slugGuess)}`;
      try {
        const guessed = await navigate(guessUrl);
        if (guessed.status < 400 && usableDetail(guessed.html)) {
          detailUrl = guessUrl;
          detailHtml = guessed.html;
        }
      } catch { /* 猜测地址不可用时继续走搜索 */ }
    }
    if (!detailHtml) {
      const searchUrl = `https://123av.com/cn/search?keyword=${encodeURIComponent(displayCode)}`;
      try {
        const searched = await navigate(searchUrl);
        if (searched.html.includes("card__link")) {
          card = find123avSearchCard(searched.html, displayCode);
        }
      } catch { /* 搜索失败按未找到处理 */ }
      if (card) {
        const candidateUrl = `https://123av.com/cn/v/${encodeURIComponent(card.slug)}`;
        try {
          const candidate = await navigate(candidateUrl);
          if (candidate.status < 400 && usableDetail(candidate.html)) {
            detailUrl = candidateUrl;
            detailHtml = candidate.html;
          }
        } catch { /* 详情失败按未找到处理 */ }
      }
    }
    if (!detailHtml) return empty;
    let streamRaw = "";
    const episodes = parse123avEpisodes(detailHtml);
    if (episodes.length) {
      const episodeUrl = episodes[0];
      const endpoint = streamEndpoint123av(episodeUrl);
      try {
        await page.goto(episodeUrl, { waitUntil: "domcontentloaded", timeout: 25_000 });
        const readStream = () => page.evaluate(async (arg: { targetUrl: string }) => {
          try {
            const response = await (globalThis as any).fetch(arg.targetUrl, {
              headers: { accept: "application/json,text/plain,*/*" },
            });
            return { ok: response.ok, status: response.status, text: await response.text() };
          } catch (error) {
            return { ok: false, status: 0, text: error instanceof Error ? error.message : String(error) };
          }
        }, { targetUrl: endpoint });
        let fetched = await readStream();
        if (!fetched || !fetched.ok || typeof fetched.text !== "string" || !fetched.text.trim()) {
          await av123Sleep(700);
          fetched = await readStream();
        }
        if (fetched && fetched.ok && typeof fetched.text === "string") streamRaw = fetched.text;
      } catch { /* stream 读取失败由外层返回明确错误 */ }
    }
    return { detailHtml, detailUrl, card, streamRaw };
  } finally {
    if (browser) {
      try { await browser.close(); } catch { /* 关闭失败不覆盖主结果 */ }
    }
    release();
  }
}

/// 在已打开的 123AV 播放器页内用同源 fetch 读取 stream JSON，避免直接顶层导航 JSON 被浏览器策略拦截。
async function browserFetchJsonAv123(
  env: Bindings,
  embedUrl: string,
  targetUrl: string,
  headers: Record<string, string>,
  timeoutMs = 35_000,
): Promise<string> {
  if (!env.BROWSER) return "";
  const previous = av123BrowserBindingChain;
  let release: () => void = () => undefined;
  av123BrowserBindingChain = new Promise<void>((resolve) => { release = resolve; });
  await previous.catch(() => undefined);
  let browser: any = null;
  try {
    browser = await launchAv123BrowserWithRetry(env, 3);
    const page = await browser.newPage();
    await page.setUserAgent(IPHONE_UA);
    await page.setExtraHTTPHeaders({
      referer: "https://123av.com/cn/",
      "accept-language": "zh-CN,zh;q=0.9,en;q=0.8",
    });
    await page.goto(embedUrl, { waitUntil: "domcontentloaded", timeout: Math.min(timeoutMs, 30_000) });
    const result = await page.evaluate(async (arg: { targetUrl: string }) => {
      try {
        const response = await (globalThis as any).fetch(arg.targetUrl, {
          headers: { accept: "application/json,text/plain,*/*" },
        });
        return { ok: response.ok, status: response.status, text: await response.text() };
      } catch (error) {
        return { ok: false, status: 0, text: error instanceof Error ? error.message : String(error) };
      }
    }, { targetUrl });
    if (!result || typeof result.text !== "string" || !result.text.trim()) return "";
    if (!result.ok) throw new Error(`AV123_STREAM_HTTP_${result.status}`);
    return result.text;
  } finally {
    if (browser) {
      try { await browser.close(); } catch { /* 关闭失败不覆盖主结果 */ }
    }
    release();
  }
}


/// 123AV 在 REST Browser Rendering 队列 429 时改用 Worker 的 BROWSER 绑定再试一次。
/// 两条通道都可能受账号并发额度影响，绑定通道只作为同一自动过门流程的兜底，不改变直连优先策略。
async function browserRenderHtmlAv123(
  env: Bindings,
  url: string,
  timeoutMs = 35_000,
  priority: "interactive" | "background" = "interactive",
): Promise<string> {
  for (let attempt = 1; attempt <= 2; attempt += 1) {
    try {
      const html = await browserRenderHtmlShared(env, url, { timeoutMs, waitUntil: "domcontentloaded", priority });
      if (html) return html;
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      if (!/RATE_LIMITED|HTTP_429|BUDGET_EXHAUSTED/.test(message)) throw error;
      if (attempt < 2) await av123Sleep(1_200);
    }
  }
  if (!env.BROWSER) return "";
  const previous = av123BrowserBindingChain;
  let release: () => void = () => undefined;
  av123BrowserBindingChain = new Promise<void>((resolve) => { release = resolve; });
  await previous.catch(() => undefined);
  let browser: any = null;
  try {
    browser = await launchAv123BrowserWithRetry(env, 3);
    const page = await browser.newPage();
    await page.setUserAgent(IPHONE_UA);
    await page.setExtraHTTPHeaders({
      referer: "https://123av.com/cn/",
      "accept-language": "zh-CN,zh;q=0.9,en;q=0.8",
    });
    const response = await page.goto(url, { waitUntil: "domcontentloaded", timeout: Math.min(timeoutMs, 30_000) });
    const status = response?.status?.() ?? 0;
    if (status >= 400) throw new Error(`BROWSER_BINDING_HTTP_${status}`);
    const html = await page.content();
    return typeof html === "string" ? html : "";
  } finally {
    if (browser) {
      try { await browser.close(); } catch { /* 关闭失败不覆盖主结果 */ }
    }
    release();
  }
}

function stripLeadingJavCode(code: string, rawTitle: string): string {
  const title = rawTitle.trim();
  if (!title) return "";
  const upperTitle = title.toUpperCase();
  const upperCode = code.toUpperCase();
  if (upperTitle.startsWith(upperCode)) {
    return title.slice(code.length).replace(/^[\s\-_:：/|—–]+/, "").trim();
  }
  const compact = code.replace(/-/g, "");
  const compactTitle = upperTitle.replace(/[\s\-_/]+/g, "");
  if (compact && compactTitle.startsWith(compact)) {
    const idx = title.search(/[-_/]/);
    if (idx > 0 && /^[A-Za-z0-9-]+$/.test(title.slice(0, idx))) {
      return title.slice(idx + 1).replace(/^[\s\-_:：/|—–]+/, "").trim();
    }
  }
  return title;
}

app.post("/api/admin/auth/login", async (c) => {
  const expectedEmail = c.env.ADMIN_EMAIL?.trim().toLowerCase() || "";
  const expectedHash = c.env.ADMIN_PASSWORD_HASH?.trim().toLowerCase() || "";
  if (!expectedEmail || !expectedHash) {
    return c.json({ ok: false, error: "ADMIN_LOGIN_NOT_CONFIGURED" }, 503);
  }
  const body = await readJson(c.req.raw);
  const email = typeof body.email === "string" ? body.email.trim().toLowerCase() : "";
  const password = typeof body.password === "string" ? body.password : "";
  if (!email || !password) {
    return c.json({ ok: false, error: "MISSING_CREDENTIALS" }, 400);
  }
  const emailOK = await tokensEqual(email, expectedEmail);
  const passwordOK = await tokensEqual(await adminPasswordHash(password), expectedHash);
  if (!emailOK || !passwordOK) {
    return c.json({ ok: false, error: "INVALID_CREDENTIALS" }, 401);
  }
  const session = await createAdminSession(c.env, expectedEmail);
  return c.json({ ok: true, token: session.token, email: expectedEmail, expires_at: session.expiresAt });
});

app.use("/api/admin/*", async (c, next) => {
  const header = c.req.header("Authorization") ?? "";
  const match = /^Bearer\s+(.+)$/i.exec(header);
  const provided = match ? match[1].trim() : "";
  if (!provided) {
    return c.json({ ok: false, error: "UNAUTHORIZED" }, 401);
  }
  const sessionEmail = await verifyAdminSession(c.env, provided);
  const expectedToken = c.env.ADMIN_TOKEN?.trim() || "";
  const legacyTokenOK = expectedToken ? await tokensEqual(provided, expectedToken) : false;
  if (!sessionEmail && !legacyTokenOK) {
    return c.json({ ok: false, error: "UNAUTHORIZED" }, 401);
  }
  await next();
});

app.use("/api/admin/*", createEmergencyAdminMiddleware());

app.get("/api/admin/diag/fetch", async (c) => {
  const url = c.req.query("url") || "";
  if (!/^https:\/\/(?:123av\.com|sadie-shop\.site|[a-z0-9.-]+\.freeboldspirit\.site)\//i.test(url)) throw new HttpError(400, "URL_NOT_ALLOWED");
  const ua = c.req.query("ua") === "iphone" ? IPHONE_UA : BROWSER_UA;
  if (c.req.query("render") === "1") {
    const html = await browserRenderHtml(c.env, url, 35_000);
    return c.json({
      ok: true,
      renderer: "browser",
      length: html.length,
      has_card: html.includes("card__link"),
      has_parse: html.includes("JSON.parse('"),
      challenge: looksLikeChallengeResponse(200, new Headers(), html),
      head: html.slice(0, 240),
    });
  }
  const response = await fetchText(url, {
    timeoutMs: 15_000,
    headers: { ...JAV_SOURCE_HEADERS, "user-agent": ua, referer: "https://123av.com/cn/" },
  });
  return c.json({
    ok: true,
    status: response.status,
    final_url: response.url || "",
    content_type: response.headers.get("content-type") || "",
    cf_mitigated: response.headers.get("cf-mitigated") || "",
    length: response.text.length,
    has_card: response.text.includes("card__link"),
    has_parse: response.text.includes("JSON.parse('"),
    challenge: looksLikeChallengeResponse(response.status, response.headers, response.text),
    head: response.text.slice(0, 240),
  });
});

app.onError((error, c) => {
  if (error instanceof HttpError) {
    return c.json({ ok: false, error: error.message }, error.status as 400);
  }
  const errorText = error instanceof Error ? error.message : String(error);
  if (/daily row write limit|D1.*write limit/i.test(errorText)) {
    return c.json({ ok: false, error: "D1_DAILY_WRITE_LIMIT" }, 503);
  }
  console.error("Unhandled error:", error);
  return c.json({ ok: false, error: "INTERNAL_ERROR" }, 500);
});

function healthPayload(env: Bindings) {
  return {
    ok: true,
    service: env.APP_NAME ?? "MOM-Cloud",
    version: VERSION,
    time: now(),
  };
}

app.get("/api", (c) => c.json(healthPayload(c.env)));

app.get("/api/health", (c) => c.json(healthPayload(c.env)));

app.get("/api/logs/recent", async (c) => {
  try {
    const limitRaw = Number(c.req.query("limit") ?? "100");
    const limit = Number.isFinite(limitRaw) ? Math.min(Math.max(Math.floor(limitRaw), 1), 300) : 100;
    const level = (c.req.query("level") ?? "").trim().toLowerCase();
    const category = (c.req.query("category") ?? "").trim().toLowerCase();
    const sinceRaw = Number(c.req.query("since_id") ?? "0");
    const sinceId = Number.isFinite(sinceRaw) && sinceRaw > 0 ? Math.floor(sinceRaw) : 0;
    const where: string[] = [];
    const binds: unknown[] = [];
    if (level) { where.push("level = ?"); binds.push(level); }
    if (category) { where.push("category = ?"); binds.push(category); }
    if (sinceId > 0) { where.push("id > ?"); binds.push(sinceId); }
    const whereSql = where.length ? `WHERE ${where.join(" AND ")}` : "";
    const rows = await c.env.DB.prepare(
      `SELECT id, ts, level, category, path, method, status, duration_ms, code, message, meta_json
       FROM cloud_logs ${whereSql} ORDER BY id DESC LIMIT ?`,
    ).bind(...binds, limit).all<any>();
    const items = (rows.results ?? []).map((row: any) => ({
      id: row.id,
      ts: row.ts,
      time_iso: new Date(row.ts).toISOString(),
      level: row.level,
      category: row.category,
      path: row.path,
      method: row.method,
      status: row.status,
      duration_ms: row.duration_ms,
      code: row.code,
      message: row.message,
      meta: row.meta_json ? parseJsonAny(row.meta_json) : null,
    }));
    return c.json({ ok: true, items, count: items.length });
  } catch (error) {
    return c.json({ ok: false, error: "CLOUD_LOGS_UNAVAILABLE", detail: javErrText(error).slice(0, 200), items: [] }, 200);
  }
});

// ---- Announcements ----

app.get("/api/announcements", async (c) => {
  const result = await c.env.DB.prepare(
    "SELECT id, title, body, published, created_at, updated_at FROM announcements WHERE published = 1 ORDER BY created_at DESC, id DESC LIMIT 100",
  ).all<AnnouncementRow>();
  return c.json({ ok: true, items: result.results ?? [] });
});

app.get("/api/admin/announcements", async (c) => {
  const result = await c.env.DB.prepare(
    "SELECT id, title, body, published, created_at, updated_at FROM announcements ORDER BY created_at DESC, id DESC LIMIT 200",
  ).all<AnnouncementRow>();
  return c.json({ ok: true, items: result.results ?? [] });
});

app.post("/api/admin/announcements", async (c) => {
  const body = await readJson(c.req.raw);
  const title = requiredString(body, "title", 120);
  const content = requiredString(body, "body", 5000);
  const published = body.published === false ? 0 : 1;
  const ts = now();
  const result = await c.env.DB.prepare(
    "INSERT INTO announcements (title, body, published, created_at, updated_at) VALUES (?, ?, ?, ?, ?) RETURNING id, title, body, published, created_at, updated_at",
  ).bind(title, content, published, ts, ts).first<AnnouncementRow>();
  return c.json({ ok: true, item: result }, 201);
});

app.put("/api/admin/announcements/:id", async (c) => {
  const id = Number(c.req.param("id"));
  if (!Number.isInteger(id) || id <= 0) throw new HttpError(400, "INVALID_ID");
  const body = await readJson(c.req.raw);
  const title = requiredString(body, "title", 120);
  const content = requiredString(body, "body", 5000);
  const published = body.published === false ? 0 : 1;
  const result = await c.env.DB.prepare(
    "UPDATE announcements SET title = ?, body = ?, published = ?, updated_at = ? WHERE id = ? RETURNING id, title, body, published, created_at, updated_at",
  ).bind(title, content, published, now(), id).first<AnnouncementRow>();
  if (!result) throw new HttpError(404, "ANNOUNCEMENT_NOT_FOUND");
  return c.json({ ok: true, item: result });
});

app.delete("/api/admin/announcements/:id", async (c) => {
  const id = Number(c.req.param("id"));
  if (!Number.isInteger(id) || id <= 0) throw new HttpError(400, "INVALID_ID");
  await c.env.DB.prepare("DELETE FROM announcements WHERE id = ?").bind(id).run();
  return c.json({ ok: true });
});

// ---- Source health and probing ----

type SourceHealthBadges = {
  auto_gate: boolean;
  gate_passed: boolean;
  gate_mode: "auto_browser" | "off";
};

type AdminSourceHealthItem = SourceHealthRow & SourceHealthBadges;
type PublicSourceHealthItem = PublicSourceHealthRow & SourceHealthBadges;

function serializeAdminSource(row: SourceHealthRow): AdminSourceHealthItem {
  const enabled = row.enabled === 1;
  const gatePassed = row.status === "gate_passed" || row.probe_error === AUTO_GATE_LABEL;
  const normalizedStatus = enabled && (row.status === "gate_passed" || row.status === "usable")
    ? "usable"
    : row.status;
  return {
    ...row,
    status: normalizedStatus,
    auto_gate: enabled,
    gate_passed: enabled && gatePassed,
    gate_mode: enabled ? "auto_browser" : "off",
    probe_error: enabled && gatePassed && row.probe_result === "ok" ? AUTO_GATE_LABEL : row.probe_error,
  };
}

function serializePublicSource(row: SourceHealthRow): PublicSourceHealthItem {
  const { check_url: _checkUrl, ...rest } = serializeAdminSource(row);
  return rest;
}

app.get("/api/sources", async (c) => {
  const result = await c.env.DB.prepare(
    `SELECT * FROM source_health ORDER BY weight DESC, name COLLATE NOCASE ASC`,
  ).all<SourceHealthRow>();
  return c.json({ ok: true, items: (result.results ?? []).map(serializePublicSource) });
});

app.get("/api/admin/sources", async (c) => {
  const result = await c.env.DB.prepare(
    "SELECT * FROM source_health ORDER BY weight DESC, name COLLATE NOCASE ASC",
  ).all<SourceHealthRow>();
  return c.json({ ok: true, items: (result.results ?? []).map(serializeAdminSource) });
});

app.post("/api/admin/sources/seed-urls", async (c) => {
  const body = await readJson(c.req.raw);
  const overwrite = optionalBoolean(body, "overwrite", false);
  const existing = await c.env.DB.prepare("SELECT * FROM source_health").all<SourceHealthRow>();
  const rows = existing.results ?? [];
  const ts = now();
  const statements: D1PreparedStatement[] = [];
  let updated = 0;
  let skipped = 0;
  for (const row of rows) {
    const target = SOURCE_CHECK_URLS[row.source_id];
    if (!target) {
      skipped += 1;
      continue;
    }
    if (!overwrite && row.check_url && row.check_url.trim()) {
      skipped += 1;
      continue;
    }
    if (row.check_url === target) {
      skipped += 1;
      continue;
    }
    statements.push(
      c.env.DB.prepare(
        `UPDATE source_health SET check_url = ?, probe_result = 'untested', probe_http_status = NULL,
         probe_error = '', last_probed_at = NULL, updated_at = ? WHERE source_id = ?`,
      ).bind(target, ts, row.source_id),
    );
    updated += 1;
  }
  await runBatched(c.env.DB, statements);
  const after = await c.env.DB.prepare("SELECT * FROM source_health ORDER BY weight DESC, name COLLATE NOCASE ASC")
    .all<SourceHealthRow>();
  return c.json({ ok: true, updated, skipped, total: rows.length, items: (after.results ?? []).map(serializeAdminSource) });
});

app.put("/api/admin/sources/:sourceId", async (c) => {
  const sourceId = parseSourceId(c.req.param("sourceId"));
  const body = await readJson(c.req.raw);
  const name = requiredString(body, "name", 120);
  const status = requiredString(body, "status", 32);
  if (!SOURCE_STATUSES.has(status)) throw new HttpError(400, "INVALID_STATUS");
  const detail = optionalString(body, "detail", 1000);
  let latency: number | null = null;
  if (body.latency_ms !== undefined && body.latency_ms !== null && body.latency_ms !== "") {
    const value = Number(body.latency_ms);
    if (!Number.isFinite(value) || value < 0 || value > 600000) {
      throw new HttpError(400, "INVALID_LATENCY_MS");
    }
    latency = Math.round(value);
  }

  const existing = await c.env.DB.prepare(
    "SELECT * FROM source_health WHERE source_id = ?",
  ).bind(sourceId).first<SourceHealthRow>();

  let checkUrl = existing?.check_url ?? "";
  if ("check_url" in body) {
    checkUrl = optionalString(body, "check_url", 1000);
    if (checkUrl && !/^https?:\/\//i.test(checkUrl)) throw new HttpError(400, "INVALID_CHECK_URL");
  }
  const enabled = "enabled" in body
    ? (optionalBoolean(body, "enabled", true) ? 1 : 0)
    : (existing?.enabled ?? 1);
  let category = existing?.category ?? "";
  if ("category" in body) {
    category = optionalString(body, "category", 32);
    if (category && !TAG_RE.test(category)) throw new HttpError(400, "INVALID_CATEGORY");
  }
  let kind = existing?.kind ?? "scraper";
  if ("kind" in body) {
    kind = optionalString(body, "kind", 32) || "scraper";
    if (!TAG_RE.test(kind)) throw new HttpError(400, "INVALID_KIND");
  }
  const weight = "weight" in body
    ? optionalInteger(body, "weight", 0, 10000, existing?.weight ?? 0)
    : (existing?.weight ?? 0);

  const checkChanged = Boolean(existing && existing.check_url !== checkUrl);
  const probeResult = checkChanged ? "untested" : (existing?.probe_result ?? "untested");
  if (!PROBE_RESULTS.has(probeResult)) {
    throw new HttpError(400, "INVALID_PROBE_RESULT");
  }
  const probeHttp = checkChanged ? null : (existing?.probe_http_status ?? null);
  const probeError = checkChanged ? "" : (existing?.probe_error ?? "");
  const lastProbed = checkChanged ? null : (existing?.last_probed_at ?? null);

  const ts = now();
  const row = await c.env.DB.prepare(
    `INSERT INTO source_health (
       source_id, name, status, detail, latency_ms, checked_at, updated_at,
       check_url, enabled, category, kind, weight, probe_result, probe_http_status, probe_error, last_probed_at
     ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT(source_id) DO UPDATE SET
       name = excluded.name,
       status = excluded.status,
       detail = excluded.detail,
       latency_ms = excluded.latency_ms,
       checked_at = excluded.checked_at,
       updated_at = excluded.updated_at,
       check_url = excluded.check_url,
       enabled = excluded.enabled,
       category = excluded.category,
       kind = excluded.kind,
       weight = excluded.weight,
       probe_result = excluded.probe_result,
       probe_http_status = excluded.probe_http_status,
       probe_error = excluded.probe_error,
       last_probed_at = excluded.last_probed_at
     RETURNING *`,
  ).bind(
    sourceId, name, status, detail, latency, ts, ts,
    checkUrl, enabled, category, kind, weight, probeResult, probeHttp, probeError, lastProbed,
  ).first<SourceHealthRow>();
  return c.json({ ok: true, item: row ? serializeAdminSource(row) : null });
});

app.delete("/api/admin/sources/:sourceId", async (c) => {
  const sourceId = parseSourceId(c.req.param("sourceId"));
  await c.env.DB.prepare("DELETE FROM source_health WHERE source_id = ?").bind(sourceId).run();
  return c.json({ ok: true });
});

const REACHABLE_CLIENT_STATUSES = new Set([400, 404, 405, 406, 410, 422]);

// 部分源站需要年龄确认 Cookie 才能返回正常页面；仅补探测请求头，不改变源站真实内容。
const SOURCE_PROBE_HEADERS: Record<string, Record<string, string>> = {
  javlibrary: { cookie: "age=verified" },
  mgstage: { cookie: "adc=1" },
  javbus: { cookie: "age=verified; existmag=all; dv=1" },
};

async function probeSingleSource(
  env: Bindings,
  row: SourceHealthRow,
  options: { allowRender?: boolean } = {},
): Promise<SourceHealthRow> {
  const ts = now();
  if (!row.enabled || !row.check_url) {
    const reason = !row.enabled ? "DISABLED" : "NO_CHECK_URL";
    await env.DB.prepare(
      `UPDATE source_health SET probe_result = 'skipped', probe_http_status = NULL,
       probe_error = ?, last_probed_at = ? WHERE source_id = ?`,
    ).bind(reason, ts, row.source_id).run();
    return {
      ...row,
      probe_result: "skipped",
      probe_http_status: null,
      probe_error: reason,
      last_probed_at: ts,
    };
  }

  const allowRender = options.allowRender !== false;
  // 已由 Browser Rendering 自动过门确认的源，后续探测直接保持自动过门可用，避免重复消耗渲染额度。
  const preserveGate = row.status === "gate_passed" && row.probe_result === "ok";
  const started = Date.now();
  let httpStatus: number | null = null;
  let probeResult = "error";
  let probeError = "";
  let renderedGate = false;
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 7000);
  try {
    let host = "";
    try {
      host = new URL(row.check_url).hostname.toLowerCase();
    } catch {
      host = "";
    }
    const headers: Record<string, string> = {
      "user-agent": BROWSER_UA,
      "accept": "text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8",
      "accept-language": "zh-CN,zh;q=0.9,en;q=0.6,ja;q=0.5",
      "referer": (() => { try { return new URL(row.check_url).origin + "/"; } catch { return ""; } })(),
      ...(SOURCE_PROBE_HEADERS[row.source_id] ?? {}),
    };
    const response = await fetch(row.check_url, {
      method: "GET",
      redirect: "follow",
      signal: controller.signal,
      headers,
    });
    httpStatus = response.status;
    const mitigated = response.headers.get("cf-mitigated");
    if (mitigated === "challenge") {
      probeResult = "blocked";
      probeError = `HTTP ${httpStatus} challenge`;
    } else if (httpStatus >= 200 && httpStatus < 400) {
      probeResult = "ok";
    } else if (httpStatus === 401 || httpStatus === 403 || httpStatus === 429 || httpStatus === 451 || httpStatus === 503) {
      probeResult = "blocked";
      probeError = `HTTP ${httpStatus}`;
    } else if (REACHABLE_CLIENT_STATUSES.has(httpStatus)) {
      // 接口根路径返回 400/404/405 等状态码说明主机与 TLS 已正常响应，算“可达”。
      probeResult = "ok";
    } else {
      probeResult = "error";
      probeError = `HTTP ${httpStatus}`;
    }
    try {
      await response.body?.cancel();
    } catch {
      // Response body already consumed or empty.
    }
  } catch (error) {
    probeResult = "error";
    if (error instanceof Error) {
      probeError = error.name === "AbortError" ? "TIMEOUT" : `${error.name}: ${error.message}`;
    } else {
      probeError = String(error);
    }
    probeError = probeError.slice(0, 300);
  } finally {
    clearTimeout(timeout);
  }

  const directOk = probeResult === "ok";
  // 所有刮削源统一自动过门：直连遇到挑战/403/429/451/503 或网络错误时，自动切换 Browser Rendering。
  // 526 属于源站回源 SSL 已失效，不再浪费渲染额度；其余通过者标记为自动过门可用。
  if (allowRender && !preserveGate && (probeResult === "blocked" || probeResult === "error")
    && !/HTTP 526|ENOTFOUND|ECONNREFUSED/i.test(probeError)) {
    try {
      let rendered = await browserRenderHtml(env, row.check_url, 35_000);
      if (!rendered || looksLikeChallengeResponse(200, new Headers(), rendered)) {
        // 第一次只等 DOMContentLoaded 时仍在挑战页，再用 networkidle2 给挑战脚本完成跳转的时间。
        rendered = await browserRenderHtml(env, row.check_url, 45_000, "networkidle2");
      }
      if (rendered && !looksLikeChallengeResponse(200, new Headers(), rendered)) {
        probeResult = "ok";
        httpStatus = 200;
        probeError = AUTO_GATE_LABEL;
        renderedGate = true;
      } else {
        probeError = `${probeError}; browser-rendering 仍返回挑战页`.slice(0, 300);
      }
    } catch (browserError) {
      const suffix = browserError instanceof Error ? browserError.message : "failed";
      probeError = `${probeError}; browser-rendering: ${suffix}`.slice(0, 300);
    }
  }

  const preserved = preserveGate && !directOk && probeResult !== "ok";
  if (preserved) {
    probeResult = "ok";
    httpStatus = 200;
    probeError = AUTO_GATE_LABEL;
  }

  let nextStatus: string | null = null;
  if (probeResult === "ok") {
    nextStatus = renderedGate || preserved ? "gate_passed" : "usable";
  }

  const latency = Math.max(0, Date.now() - started);
  await env.DB.prepare(
    `UPDATE source_health SET probe_result = ?, probe_http_status = ?, probe_error = ?,
     latency_ms = ?, last_probed_at = ?, status = COALESCE(?, status), checked_at = ? WHERE source_id = ?`,
  ).bind(probeResult, httpStatus, probeError, latency, ts, nextStatus, ts, row.source_id).run();
  return {
    ...row,
    status: (nextStatus ?? row.status) as SourceHealthRow["status"],
    latency_ms: latency,
    probe_result: probeResult,
    probe_http_status: httpStatus,
    probe_error: probeError,
    last_probed_at: ts,
  };
}

async function probeAllSources(env: Bindings, concurrency = 12, allowRender = true): Promise<SourceHealthRow[]> {
  const result = await env.DB.prepare(
    "SELECT * FROM source_health WHERE enabled = 1 AND check_url <> '' ORDER BY source_id ASC",
  ).all<SourceHealthRow>();
  const queue = [...(result.results ?? [])];
  const output: SourceHealthRow[] = [];
  const workers = Math.min(concurrency, Math.max(1, queue.length));
  async function worker() {
    for (;;) {
      const row = queue.shift();
      if (!row) return;
      output.push(await probeSingleSource(env, row, { allowRender }));
    }
  }
  await Promise.all(Array.from({ length: workers }, () => worker()));
  return output;
}

app.post("/api/admin/sources/probe", async (c) => {
  const allowRender = c.req.query("render") !== "0";
  const results = await probeAllSources(c.env, 12, allowRender);
  return c.json({ ok: true, probed: results.length, items: results.map(serializeAdminSource) });
});

app.post("/api/admin/sources/:sourceId/probe", async (c) => {
  const sourceId = parseSourceId(c.req.param("sourceId"));
  const row = await c.env.DB.prepare(
    "SELECT * FROM source_health WHERE source_id = ?",
  ).bind(sourceId).first<SourceHealthRow>();
  if (!row) throw new HttpError(404, "SOURCE_NOT_FOUND");
  const allowRender = c.req.query("render") !== "0";
  const result = await probeSingleSource(c.env, row, { allowRender });
  return c.json({ ok: true, item: serializeAdminSource(result) });
});


// ---- App config ----

app.get("/api/config", async (c) => {
  const result = await c.env.DB.prepare(
    "SELECT key, value, updated_at FROM app_config ORDER BY key ASC",
  ).all<ConfigRow>();
  const items: Record<string, string> = {};
  for (const row of result.results ?? []) items[row.key] = row.value;
  return c.json({ ok: true, items });
});

app.put("/api/admin/config/:key", async (c) => {
  const key = c.req.param("key").trim();
  if (!/^[a-zA-Z0-9_.-]{1,80}$/.test(key)) throw new HttpError(400, "INVALID_CONFIG_KEY");
  const body = await readJson(c.req.raw);
  if (typeof body.value !== "string") throw new HttpError(400, "INVALID_CONFIG_VALUE");
  const value = body.value;
  if (value.length > 10000) throw new HttpError(400, "CONFIG_VALUE_TOO_LONG");
  const row = await c.env.DB.prepare(
    `INSERT INTO app_config (key, value, updated_at)
     VALUES (?, ?, ?)
     ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at
     RETURNING key, value, updated_at`,
  ).bind(key, value, now()).first<ConfigRow>();
  return c.json({ ok: true, item: row });
});

app.delete("/api/admin/config/:key", async (c) => {
  const key = c.req.param("key").trim();
  if (!/^[a-zA-Z0-9_.-]{1,80}$/.test(key)) throw new HttpError(400, "INVALID_CONFIG_KEY");
  await c.env.DB.prepare("DELETE FROM app_config WHERE key = ?").bind(key).run();
  return c.json({ ok: true });
});

// ---- Generic metadata cache ----

function serializeMetadata(row: MetadataRow) {
  return {
    source_id: row.source_id,
    code: row.code,
    payload: parseJsonAny(row.payload_json),
    expires_at: row.expires_at,
    updated_at: row.updated_at,
  };
}

function parseMetadataInput(body: Record<string, unknown>, defaultTtl: number | null) {
  if (!("payload" in body)) throw new HttpError(400, "MISSING_PAYLOAD");
  const payload = parsePayload(body.payload);
  const sourceId = optionalString(body, "source_id", 64).toLowerCase() || "unknown";
  if (!SOURCE_ID_RE.test(sourceId)) throw new HttpError(400, "INVALID_SOURCE_ID");
  const ttl = parseTtl(body.ttl_seconds, defaultTtl);
  if (ttl === null) throw new HttpError(400, "INVALID_TTL_SECONDS");
  return { payloadJson: payload.json, sourceId, ttl };
}

app.get("/api/metadata", async (c) => {
  const raw = (c.req.query("codes") ?? "").trim();
  if (!raw) throw new HttpError(400, "MISSING_CODES");
  const parts = raw.split(",").map((item) => item.trim()).filter(Boolean);
  if (parts.length === 0) throw new HttpError(400, "MISSING_CODES");
  if (parts.length > 50) throw new HttpError(400, "TOO_MANY_CODES");
  const codes = Array.from(new Set(parts.map(parseCode)));
  const source = (c.req.query("source") ?? "").trim().toLowerCase();
  if (source && !SOURCE_ID_RE.test(source)) throw new HttpError(400, "INVALID_SOURCE_ID");
  const current = now();
  const placeholders = codes.map(() => "?").join(",");
  const sql = `SELECT cache_key, source_id, code, payload_json, expires_at, updated_at
    FROM metadata_cache
    WHERE code IN (${placeholders}) AND expires_at > ?${source ? " AND source_id = ?" : ""}
    ORDER BY updated_at DESC`;
  const binds: unknown[] = [...codes, current];
  if (source) binds.push(source);
  const result = await c.env.DB.prepare(sql).bind(...binds).all<MetadataRow>();
  const byCode = new Map<string, MetadataRow>();
  for (const row of result.results ?? []) {
    if (!byCode.has(row.code)) byCode.set(row.code, row);
  }
  const items = codes.filter((code) => byCode.has(code)).map((code) => serializeMetadata(byCode.get(code)!));
  const missing = codes.filter((code) => !byCode.has(code));
  return c.json({ ok: true, items, missing });
});

app.get("/api/metadata/:code", async (c) => {
  const code = parseCode(c.req.param("code"));
  const source = (c.req.query("source") ?? "").trim().toLowerCase();
  if (source && !SOURCE_ID_RE.test(source)) throw new HttpError(400, "INVALID_SOURCE_ID");
  const current = now();
  let row: MetadataRow | null = null;
  if (source) {
    row = await c.env.DB.prepare(
      `SELECT cache_key, source_id, code, payload_json, expires_at, updated_at
       FROM metadata_cache WHERE cache_key = ? AND expires_at > ?`,
    ).bind(`${source}:${code}`, current).first<MetadataRow>();
  } else {
    row = await c.env.DB.prepare(
      `SELECT cache_key, source_id, code, payload_json, expires_at, updated_at
       FROM metadata_cache WHERE code = ? AND expires_at > ? ORDER BY updated_at DESC LIMIT 1`,
    ).bind(code, current).first<MetadataRow>();
  }
  if (!row) throw new HttpError(404, "METADATA_NOT_FOUND");
  return c.json({ ok: true, item: serializeMetadata(row) });
});

app.put("/api/admin/metadata/:code", async (c) => {
  const code = parseCode(c.req.param("code"));
  const body = await readJson(c.req.raw);
  const input = parseMetadataInput(body, 86400);
  const ts = now();
  const expiresAt = ts + input.ttl * 1000;
  const cacheKey = `${input.sourceId}:${code}`;
  await c.env.DB.prepare(
    `INSERT INTO metadata_cache (cache_key, source_id, code, payload_json, expires_at, updated_at)
     VALUES (?, ?, ?, ?, ?, ?)
     ON CONFLICT(cache_key) DO UPDATE SET
       source_id = excluded.source_id,
       code = excluded.code,
       payload_json = excluded.payload_json,
       expires_at = excluded.expires_at,
       updated_at = excluded.updated_at`,
  ).bind(cacheKey, input.sourceId, code, input.payloadJson, expiresAt, ts).run();
  return c.json({
    ok: true,
    item: { source_id: input.sourceId, code, expires_at: expiresAt, updated_at: ts },
  });
});

app.post("/api/admin/metadata/bulk", async (c) => {
  const body = await readJson(c.req.raw);
  const rawItems = body.items;
  if (!Array.isArray(rawItems) || rawItems.length < 1 || rawItems.length > 100) {
    throw new HttpError(400, "INVALID_ITEMS");
  }
  const defaultTtl = parseTtl(body.default_ttl_seconds, 86400);
  if (defaultTtl === null) throw new HttpError(400, "INVALID_TTL_SECONDS");
  const ts = now();
  const statements: D1PreparedStatement[] = [];
  const saved: { source_id: string; code: string; expires_at: number; updated_at: number }[] = [];
  const seen = new Set<string>();
  for (const raw of rawItems) {
    if (!isRecord(raw)) throw new HttpError(400, "INVALID_ITEMS");
    const code = parseCode(requiredString(raw, "code", 64));
    const input = parseMetadataInput(raw, defaultTtl);
    const key = `${input.sourceId}:${code}`;
    if (seen.has(key)) continue;
    seen.add(key);
    const expiresAt = ts + input.ttl * 1000;
    statements.push(
      c.env.DB.prepare(
        `INSERT INTO metadata_cache (cache_key, source_id, code, payload_json, expires_at, updated_at)
         VALUES (?, ?, ?, ?, ?, ?)
         ON CONFLICT(cache_key) DO UPDATE SET
           source_id = excluded.source_id,
           code = excluded.code,
           payload_json = excluded.payload_json,
           expires_at = excluded.expires_at,
           updated_at = excluded.updated_at`,
      ).bind(key, input.sourceId, code, input.payloadJson, expiresAt, ts),
    );
    saved.push({ source_id: input.sourceId, code, expires_at: expiresAt, updated_at: ts });
  }
  await runBatched(c.env.DB, statements);
  return c.json({ ok: true, saved: saved.length, items: saved }, 201);
});

app.delete("/api/admin/metadata/:code", async (c) => {
  const code = parseCode(c.req.param("code"));
  const source = (c.req.query("source") ?? "").trim().toLowerCase();
  if (source) {
    if (!SOURCE_ID_RE.test(source)) throw new HttpError(400, "INVALID_SOURCE_ID");
    await c.env.DB.prepare("DELETE FROM metadata_cache WHERE cache_key = ?").bind(`${source}:${code}`).run();
  } else {
    await c.env.DB.prepare("DELETE FROM metadata_cache WHERE code = ?").bind(code).run();
  }
  return c.json({ ok: true });
});


// ---- JAV HLS edge relay (playlist rewrite + container unpack + segment cache) ----

type HlsTokenPayload = {
  u: string;
  r: string;
  s: string;
  a: "i" | "b";
  e: number;
  o?: string;
};

type HlsSessionRecord = {
  t: string;
  s: string;
  b: string;
};

const HLS_SESSION_TTL_SECONDS = 86_400;
const HLS_SEGMENT_CACHE_TTL_SECONDS = 604_800;
const HLS_MAX_BUFFERED_SEGMENT_BYTES = 8 * 1024 * 1024;

function hlsSign(env: Bindings, token: string): string {
  const secret = `mom-cloud-hls-v1:${env.ADMIN_TOKEN?.trim() || "mom-cloud-local-dev"}`;
  const digest = createHmac("sha256", secret).update(token).digest();
  return b64uEncode(new Uint8Array(digest));
}

function hlsTextEncodeB64u(value: string): string {
  return b64uEncode(new TextEncoder().encode(value));
}

function hlsTextDecodeB64u(value: string): string {
  return new TextDecoder().decode(b64uDecode(value));
}

function hlsExpiryBucket(): number {
  return Math.floor(Date.now() / 3_600_000) * 3600 + 12 * 3600;
}

function hlsLowerHeaderMap(headers: Record<string, string> | null | undefined): Record<string, string> {
  const output: Record<string, string> = {};
  if (!headers) return output;
  for (const [key, value] of Object.entries(headers)) {
    if (typeof value === "string" && value.trim()) output[key.toLowerCase()] = value.trim();
  }
  return output;
}

function hlsMakePlaylistUrl(env: Bindings, origin: string, upstreamUrl: string, headers: Record<string, string> | null | undefined, source: string): string {
  const cleanUrl = (upstreamUrl || "").trim();
  if (!/^https?:\/\//i.test(cleanUrl)) return "";
  const lower = hlsLowerHeaderMap(headers);
  const fallbackReferer = (() => {
    try { return new URL(cleanUrl).origin + "/"; } catch { return "https://huzhongsha.ccwu.cc/"; }
  })();
  const referer = lower.referer || lower.referrer || fallbackReferer;
  const ua = lower["user-agent"] || (source === "123av" ? IPHONE_UA : BROWSER_UA);
  const uaKind: "i" | "b" = /iphone|ipad|ipod|mobile/i.test(ua) ? "i" : "b";
  const payload: HlsTokenPayload = {
    u: cleanUrl,
    r: referer,
    s: source,
    a: uaKind,
    e: hlsExpiryBucket(),
  };
  const explicitOrigin = lower.origin || "";
  const refererOrigin = (() => { try { return new URL(referer).origin; } catch { return ""; } })();
  if (explicitOrigin && explicitOrigin.replace(/\/+$/, "") !== refererOrigin) payload.o = explicitOrigin;
  const token = hlsTextEncodeB64u(JSON.stringify(payload));
  const sig = hlsSign(env, token);
  return `${origin.replace(/\/+$/, "")}/api/jav/hls/${token}/${sig}/index.m3u8`;
}

function hlsParseToken(env: Bindings, token: string, sig: string): HlsTokenPayload | null {
  try {
    const expected = hlsSign(env, token);
    if (expected !== sig) return null;
    const parsed: unknown = JSON.parse(hlsTextDecodeB64u(token));
    if (!isRecord(parsed)) return null;
    if (typeof parsed.u !== "string" || !/^https?:\/\//i.test(parsed.u)) return null;
    if (typeof parsed.r !== "string" || !parsed.r) return null;
    if (typeof parsed.s !== "string" || !parsed.s) return null;
    if (typeof parsed.e !== "number" || parsed.e < Math.floor(Date.now() / 1000)) return null;
    return {
      u: parsed.u,
      r: parsed.r,
      s: parsed.s,
      a: parsed.a === "i" ? "i" : "b",
      e: parsed.e,
      o: typeof parsed.o === "string" ? parsed.o : undefined,
    };
  } catch {
    return null;
  }
}

function hlsSessionId(env: Bindings, token: string, sig: string, baseUrl: string): string {
  return hlsSign(env, `${token}|${sig}|${baseUrl}`).slice(0, 24);
}

function hlsEdgeCache(): Cache | null {
  try {
    const store = typeof caches !== "undefined" ? (caches as unknown as { default?: Cache }).default : null;
    return store ?? null;
  } catch {
    return null;
  }
}

const MOM_CLOUD_EDGE_CACHE_BASE = "https://huzhongsha.ccwu.cc/__mom_edge_cache";

function hlsSessionCacheKey(sid: string): string {
  return `${MOM_CLOUD_EDGE_CACHE_BASE}/session/${sid}`;
}

function hlsSegmentCacheKey(upstreamUrl: string): string {
  let hashed = "";
  let h1 = 0x811c9dc5;
  let h2 = 0x9e3779b9;
  for (let i = 0; i < upstreamUrl.length; i += 1) {
    const code = upstreamUrl.charCodeAt(i);
    h1 = Math.imul(h1 ^ code, 0x01000193) >>> 0;
    h2 = Math.imul(h2 ^ code, 0x85ebca6b) >>> 0;
  }
  hashed = `${h1.toString(16).padStart(8, "0")}${h2.toString(16).padStart(8, "0")}${upstreamUrl.length.toString(16)}`;
  return `${MOM_CLOUD_EDGE_CACHE_BASE}/seg/${hashed}`;
}

function hlsHashKey(input: string): string {
  let h1 = 0x811c9dc5;
  let h2 = 0x9e3779b9;
  for (let i = 0; i < input.length; i += 1) {
    const code = input.charCodeAt(i);
    h1 = Math.imul(h1 ^ code, 0x01000193) >>> 0;
    h2 = Math.imul(h2 ^ code, 0x85ebca6b) >>> 0;
  }
  return `${h1.toString(16).padStart(8, "0")}${h2.toString(16).padStart(8, "0")}${input.length.toString(16)}`;
}

function hlsPlaylistCacheKey(url: string, source: string, referer: string, uaMode: string): string {
  return `${MOM_CLOUD_EDGE_CACHE_BASE}/pl/${hlsHashKey(`${source}|${uaMode}|${referer}|${url}`)}`;
}

async function hlsGetCachedPlaylist(cacheKey: string): Promise<{ text: string; segments: number } | null> {
  const cache = hlsEdgeCache();
  if (!cache) return null;
  try {
    const hit = await cache.match(cacheKey);
    if (!hit) return null;
    const parsed: unknown = await hit.json();
    if (isRecord(parsed) && typeof parsed.text === "string" && typeof parsed.segments === "number") {
      return { text: parsed.text, segments: parsed.segments };
    }
  } catch { /* ignore */ }
  return null;
}

async function hlsStoreCachedPlaylist(cacheKey: string, text: string, segments: number): Promise<void> {
  const cache = hlsEdgeCache();
  if (!cache) return;
  try {
    await cache.put(cacheKey, new Response(JSON.stringify({ text, segments }), {
      status: 200,
      headers: { "content-type": "application/json; charset=utf-8", "cache-control": "public, max-age=180" },
    }));
  } catch { /* ignore */ }
}

function hlsUpstreamHeaders(payload: HlsTokenPayload, extra?: Record<string, string>): Record<string, string> {
  const ua = payload.a === "i" ? IPHONE_UA : BROWSER_UA;
  let origin = payload.o || "";
  if (!origin) {
    try { origin = new URL(payload.r).origin; } catch { origin = ""; }
  }
  return {
    "user-agent": ua,
    "referer": payload.r,
    ...(origin ? { origin } : {}),
    "accept": "*/*",
    ...(extra || {}),
  };
}

async function hlsFetchOnce(url: string, payload: HlsTokenPayload, range?: string | null): Promise<Response> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 22_000);
  try {
    return await fetch(url, {
      method: "GET",
      headers: hlsUpstreamHeaders(payload, range ? { range } : undefined),
      redirect: "follow",
      signal: controller.signal,
    });
  } finally {
    clearTimeout(timer);
  }
}

async function hlsFetchWithRetry(url: string, payload: HlsTokenPayload, range?: string | null): Promise<Response> {
  let lastError: unknown = null;
  for (let attempt = 0; attempt < 2; attempt += 1) {
    try {
      const response = await hlsFetchOnce(url, payload, range);
      if (response.status === 408 || response.status === 429 || response.status >= 500) {
        lastError = new Error(`HLS_UPSTREAM_HTTP_${response.status}`);
        try { await response.body?.cancel(); } catch { /* ignore */ }
      } else {
        return response;
      }
    } catch (error) {
      lastError = error;
    }
    if (attempt === 0) await new Promise((resolve) => setTimeout(resolve, 180));
  }
  throw lastError instanceof Error ? lastError : new Error("HLS_UPSTREAM_FAILED");
}

function hlsIndexOfBytes(haystack: Uint8Array, needle: string): number {
  if (!needle) return -1;
  const target = new TextEncoder().encode(needle);
  const limit = haystack.length - target.length;
  outer: for (let i = 0; i <= limit; i += 1) {
    for (let j = 0; j < target.length; j += 1) {
      if (haystack[i + j] !== target[j]) continue outer;
    }
    return i;
  }
  return -1;
}

function hlsExtractContainerPayload(bytes: Uint8Array, magic: string): { payload: Uint8Array; magic: string } | null {
  const location = hlsIndexOfBytes(bytes, magic);
  if (location < 0 || location + 16 > bytes.length) return null;
  const little = (bytes[location + 8] | (bytes[location + 9] << 8) | (bytes[location + 10] << 16) | (bytes[location + 11] << 24)) >>> 0;
  const offset = location + 16;
  if (offset >= bytes.length) return null;
  const available = bytes.length - offset;
  const length = little > 0 ? Math.min(little, available) : available;
  if (length <= 0) return null;
  return { payload: bytes.subarray(offset, offset + length), magic };
}

function hlsBytesStartWith(bytes: Uint8Array, text: string): boolean {
  if (bytes.length < text.length) return false;
  for (let i = 0; i < text.length; i += 1) {
    if (bytes[i] !== text.charCodeAt(i)) return false;
  }
  return true;
}

function hlsLooksLikePlaylistBytes(bytes: Uint8Array): boolean {
  const headLen = Math.min(bytes.length, 64);
  const head = new TextDecoder("utf-8").decode(bytes.subarray(0, headLen));
  const trimmed = head.replace(/^\uFEFF/, "").trimStart();
  return trimmed.startsWith("#EXTM3U") || trimmed.startsWith("#EXT-X-") || trimmed.startsWith("#EXTINF");
}

function hlsSniffMediaType(bytes: Uint8Array, fallback: string): string {
  if (bytes.length >= 1 && bytes[0] === 0x47) return "video/mp2t";
  if (bytes.length >= 8) {
    const sig = String.fromCharCode(bytes[4], bytes[5], bytes[6], bytes[7]);
    if (["ftyp", "styp", "moof", "moov", "mdat", "sidx"].includes(sig)) return "video/mp4";
  }
  const lower = fallback.split(";")[0].trim().toLowerCase();
  if (lower.startsWith("video/") || lower === "application/octet-stream") return lower === "application/octet-stream" ? "application/octet-stream" : lower;
  return lower || "application/octet-stream";
}

function hlsDirectoryUrl(raw: string): string {
  try {
    const parsed = new URL(raw);
    const slash = parsed.pathname.lastIndexOf("/");
    const directory = slash >= 0 ? parsed.pathname.slice(0, slash + 1) : "/";
    return `${parsed.origin}${directory.replace(/\/+/g, "/")}`;
  } catch {
    return "";
  }
}

function hlsShouldFilterJavdayAds(text: string, baseUrl: string, source: string): boolean {
  if (source === "javday") return true;
  let host = "";
  try { host = new URL(baseUrl).hostname.toLowerCase(); } catch { host = ""; }
  if (host.includes("dadi2026.com") || host.includes("dadi260522")) return true;
  return text.includes("/20261009/RCP0FQBQ/");
}

function hlsFilterJavdayAds(text: string, baseUrl: string, source: string): string {
  if (!text.includes("#EXTINF") || !hlsShouldFilterJavdayAds(text, baseUrl, source)) return text;
  const targetDirectory = hlsDirectoryUrl(baseUrl);
  if (!targetDirectory) return text;
  const headerPrefixes = [
    "#EXTM3U",
    "#EXT-X-VERSION",
    "#EXT-X-TARGETDURATION",
    "#EXT-X-MEDIA-SEQUENCE",
    "#EXT-X-PLAYLIST-TYPE",
    "#EXT-X-INDEPENDENT-SEGMENTS",
    "#EXT-X-START",
    "#EXT-X-DISCONTINUITY-SEQUENCE",
  ];
  const lines = text.split("\n");
  const output: string[] = [];
  let pendingTags: string[] = [];
  let kept = 0;
  let removed = 0;
  for (const rawLine of lines) {
    const line = rawLine.trim();
    if (!line) continue;
    if (line.startsWith("#")) {
      if (line === "#EXT-X-DISCONTINUITY") continue;
      if (line.startsWith("#EXT-X-ENDLIST")) {
        output.push(...pendingTags);
        pendingTags = [];
        output.push(line);
        continue;
      }
      if (pendingTags.length === 0 && headerPrefixes.some((prefix) => line.startsWith(prefix))) {
        output.push(line);
        continue;
      }
      pendingTags.push(line);
      continue;
    }
    let absolute = "";
    try { absolute = new URL(line, baseUrl).toString(); } catch { absolute = ""; }
    const segmentDirectory = absolute ? hlsDirectoryUrl(absolute) : "";
    if (segmentDirectory && segmentDirectory === targetDirectory) {
      output.push(...pendingTags);
      output.push(line);
      kept += 1;
    } else {
      removed += 1;
    }
    pendingTags = [];
  }
  if (removed <= 0 || kept <= 0) return text;
  return `${output.join("\n")}\n`;
}

function hlsStripDaterangeUrls(line: string): string {
  const colon = line.indexOf(":");
  if (colon < 0) return line;
  const tag = line.slice(0, colon);
  const body = line.slice(colon + 1);
  const kept = body.split(",").filter((attribute) => {
    const key = attribute.split("=")[0].trim().toUpperCase();
    return !key.includes("URI") && key !== "X-ASSET-LIST";
  });
  return `${tag}:${kept.join(",")}`;
}

function hlsSegmentUrl(origin: string, sid: string, rawUri: string, baseUrl: string): string {
  const base = origin.replace(/\/+$/, "");
  let target = "";
  try { target = new URL(rawUri, baseUrl).toString(); } catch { target = rawUri; }
  if (!/^https?:\/\//i.test(target)) return rawUri;
  const parsed = (() => { try { return new URL(target); } catch { return null; } })();
  if (parsed && !parsed.search && !parsed.hash) {
    const baseDirectory = hlsDirectoryUrl(baseUrl);
    const targetDirectory = hlsDirectoryUrl(target);
    if (baseDirectory && targetDirectory === baseDirectory) {
      const filename = parsed.pathname.slice(parsed.pathname.lastIndexOf("/") + 1);
      if (filename) return `${base}/api/jav/hls/s/${sid}/f/${hlsTextEncodeB64u(filename)}`;
    }
  }
  return `${base}/api/jav/hls/s/${sid}/x/${hlsTextEncodeB64u(target)}`;
}

function hlsRewritePlaylist(
  env: Bindings,
  origin: string,
  playlist: string,
  baseUrl: string,
  headers: Record<string, string> | null | undefined,
  source: string,
  sid: string,
): { text: string; segmentUrls: string[] } {
  const normalized = playlist.replace(/\r\n?/g, "\n");
  const filtered = hlsFilterJavdayAds(normalized, baseUrl, source);
  const mediaPlaylist = /#EXTINF:/i.test(filtered) || (!/#EXT-X-STREAM-INF:/i.test(filtered) && !/#EXT-X-MEDIA:/i.test(filtered));
  const segmentUrls: string[] = [];
  const output: string[] = [];
  for (const rawLine of filtered.split("\n")) {
    const line = rawLine.trim();
    if (!line) {
      output.push("");
      continue;
    }
    if (line.startsWith("#")) {
      if (line.startsWith("#EXT-X-CONTENT-STEERING:")) continue;
      if (line.startsWith("#EXT-X-DATERANGE:")) {
        output.push(hlsStripDaterangeUrls(line));
        continue;
      }
      if (/URI="/i.test(line)) {
        const isMediaResourceTag = line.startsWith("#EXT-X-KEY:") || line.startsWith("#EXT-X-MAP:");
        const rewritten = line.replace(/URI="([^"]*)"/gi, (full, rawUri: string) => {
          const absolute = (() => { try { return new URL(rawUri, baseUrl).toString(); } catch { return ""; } })();
          if (!absolute) return full;
          if (isMediaResourceTag) {
            return `URI="${hlsSegmentUrl(origin, sid, absolute, baseUrl)}"`;
          }
          const proxy = hlsMakePlaylistUrl(env, origin, absolute, headers, source);
          return proxy ? `URI="${proxy}"` : full;
        });
        output.push(rewritten);
        continue;
      }
      output.push(line);
      continue;
    }
    const absolute = (() => { try { return new URL(line, baseUrl).toString(); } catch { return ""; } })();
    if (!absolute) {
      output.push(line);
      continue;
    }
    if (mediaPlaylist) {
      if (segmentUrls.length < 6) segmentUrls.push(absolute);
      output.push(hlsSegmentUrl(origin, sid, absolute, baseUrl));
    } else {
      output.push(hlsMakePlaylistUrl(env, origin, absolute, headers, source) || line);
    }
  }
  return { text: output.join("\n"), segmentUrls };
}

async function hlsLoadSession(env: Bindings, sid: string): Promise<HlsSessionRecord | null> {
  const cache = hlsEdgeCache();
  if (cache) {
    try {
      const hit = await cache.match(hlsSessionCacheKey(sid));
      if (hit) {
        const parsed: unknown = JSON.parse(await hit.text());
        if (isRecord(parsed) && typeof parsed.t === "string" && typeof parsed.s === "string" && typeof parsed.b === "string") {
          return { t: parsed.t, s: parsed.s, b: parsed.b };
        }
      }
    } catch { /* fall through to KV */ }
  }
  try {
    const raw = await env.LTX_CACHE?.get(`hls:session:${sid}`);
    if (raw) {
      const parsed: unknown = JSON.parse(raw);
      if (isRecord(parsed) && typeof parsed.t === "string" && typeof parsed.s === "string" && typeof parsed.b === "string") {
        return { t: parsed.t, s: parsed.s, b: parsed.b };
      }
    }
  } catch { /* ignore KV failure */ }
  return null;
}

async function hlsStoreSession(env: Bindings, sid: string, record: HlsSessionRecord, executionCtx?: any): Promise<void> {
  const payload = JSON.stringify(record);
  const cache = hlsEdgeCache();
  if (cache) {
    try {
      await cache.put(hlsSessionCacheKey(sid), new Response(payload, {
        status: 200,
        headers: {
          "content-type": "application/json; charset=utf-8",
          "cache-control": `public, max-age=${HLS_SESSION_TTL_SECONDS}`,
        },
      }));
    } catch {
      // The KV copy below still makes the session addressable from other colos.
    }
  }
  if (env.LTX_CACHE) {
    const kvTask = env.LTX_CACHE.put(`hls:session:${sid}`, payload, { expirationTtl: HLS_SESSION_TTL_SECONDS }).catch(() => undefined);
    if (executionCtx) {
      try { executionCtx.waitUntil(kvTask); return; } catch { /* ignore */ }
    }
    await kvTask;
  }
}

type HlsFetchedMedia = {
  kind: "playlist" | "media";
  baseUrl: string;
  text?: string;
  bytes?: Uint8Array;
  contentType?: string;
};

async function hlsFetchMedia(url: string, payload: HlsTokenPayload): Promise<HlsFetchedMedia> {
  const response = await hlsFetchWithRetry(url, payload);
  if (response.status < 200 || response.status >= 300) {
    throw new HttpError(502, `HLS_UPSTREAM_HTTP_${response.status}`);
  }
  const buffer = await response.arrayBuffer();
  let bytes = new Uint8Array(buffer);
  const baseUrl = response.url || url;
  const headerType = (response.headers.get("content-type") || "").toLowerCase();
  let container: { payload: Uint8Array; magic: string } | null = null;
  if (bytes.length >= 8 && bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e && bytes[3] === 0x47) {
    container = hlsExtractContainerPayload(bytes, "JPLP") || hlsExtractContainerPayload(bytes, "JPVR");
  }
  if (!container && (headerType.includes("mpegurl") || headerType.includes("m3u8"))) {
    // plain playlist
  } else if (!container && bytes.length > 4 && (bytes[0] === 0x4a && bytes[1] === 0x50)) {
    // JPVR / JPLP directly without PNG envelope
    container = hlsExtractContainerPayload(bytes, "JPLP") || hlsExtractContainerPayload(bytes, "JPVR");
  }
  if (container) {
    bytes = new Uint8Array(container.payload);
  }
  if (hlsLooksLikePlaylistBytes(bytes) || headerType.includes("mpegurl") || headerType.includes("m3u8")) {
    return {
      kind: "playlist",
      baseUrl,
      text: new TextDecoder("utf-8").decode(bytes).replace(/^\uFEFF/, ""),
    };
  }
  const contentType = hlsSniffMediaType(bytes, headerType);
  return { kind: "media", baseUrl, bytes, contentType };
}

async function hlsGetCachedSegment(cacheKey: string): Promise<{ bytes: Uint8Array; contentType: string } | null> {
  const cache = hlsEdgeCache();
  if (!cache) return null;
  try {
    const hit = await cache.match(cacheKey);
    if (!hit) return null;
    const bytes = new Uint8Array(await hit.arrayBuffer());
    return { bytes, contentType: hit.headers.get("content-type") || "video/mp2t" };
  } catch {
    return null;
  }
}

async function hlsHasCachedSegment(cacheKey: string): Promise<boolean> {
  const cache = hlsEdgeCache();
  if (!cache) return false;
  try {
    return Boolean(await cache.match(cacheKey));
  } catch {
    return false;
  }
}

async function hlsStoreCachedSegment(cacheKey: string, bytes: Uint8Array, contentType: string, executionCtx?: any): Promise<void> {
  const cache = hlsEdgeCache();
  if (!cache || bytes.byteLength === 0 || bytes.byteLength > HLS_MAX_BUFFERED_SEGMENT_BYTES) return;
  const response = new Response(bytes, {
    status: 200,
    headers: {
      "content-type": contentType,
      "content-length": String(bytes.byteLength),
      "cache-control": `public, max-age=${HLS_SEGMENT_CACHE_TTL_SECONDS}, immutable`,
    },
  });
  const task = cache.put(cacheKey, response).catch(() => undefined);
  if (executionCtx) {
    try { executionCtx.waitUntil(task); return; } catch { /* ignore */ }
  }
  await task;
}

const hlsInflightSegments = new Map<string, Promise<HlsFetchedMedia>>();

function hlsFetchSegmentShared(upstreamUrl: string, payload: HlsTokenPayload): Promise<HlsFetchedMedia> {
  const existing = hlsInflightSegments.get(upstreamUrl);
  if (existing) return existing;
  const task = hlsFetchMedia(upstreamUrl, payload).finally(() => {
    if (hlsInflightSegments.get(upstreamUrl) === task) hlsInflightSegments.delete(upstreamUrl);
  });
  hlsInflightSegments.set(upstreamUrl, task);
  return task;
}

async function hlsPrefetchSegment(env: Bindings, upstreamUrl: string, payload: HlsTokenPayload): Promise<void> {
  const cacheKey = hlsSegmentCacheKey(upstreamUrl);
  // 仅检查缓存命中，不把整个分片读进内存再丢弃；真正播放请求才读取字节。
  if (await hlsHasCachedSegment(cacheKey)) return;
  try {
    const fetched = await hlsFetchSegmentShared(upstreamUrl, payload);
    if (fetched.kind !== "media" || !fetched.bytes) return;
    await hlsStoreCachedSegment(cacheKey, fetched.bytes, fetched.contentType || "video/mp2t");
  } catch {
    // 预取失败不影响正常播放请求
  }
}

function hlsParseByteRange(rangeHeader: string, total: number): { start: number; end: number } | null {
  const trimmed = rangeHeader.trim().toLowerCase();
  if (!trimmed.startsWith("bytes=") || total <= 0) return null;
  const spec = trimmed.slice("bytes=".length).split(",")[0]?.trim() || "";
  const parts = spec.split("-");
  if (parts.length !== 2) return null;
  let start = 0;
  let end = total - 1;
  if (!parts[0]) {
    const suffix = Number(parts[1]);
    if (!Number.isFinite(suffix) || suffix <= 0) return null;
    start = Math.max(0, total - suffix);
  } else {
    start = Number(parts[0]);
    if (!Number.isFinite(start)) return null;
    if (parts[1]) {
      end = Number(parts[1]);
      if (!Number.isFinite(end)) return null;
    }
  }
  start = Math.max(0, Math.min(total - 1, Math.trunc(start)));
  end = Math.max(start, Math.min(total - 1, Math.trunc(end)));
  if (start > end || start >= total) return null;
  return { start, end };
}

function hlsMediaResponse(bytes: Uint8Array, contentType: string, rangeHeader: string | null, headOnly: boolean, cacheControl: string): Response {
  const total = bytes.byteLength;
  const range = rangeHeader ? hlsParseByteRange(rangeHeader, total) : null;
  const start = range ? range.start : 0;
  const end = range ? range.end : total - 1;
  const payload = range ? bytes.subarray(start, end + 1) : bytes;
  const headers = new Headers({
    "content-type": contentType || "video/mp2t",
    "content-length": String(payload.byteLength),
    "accept-ranges": "bytes",
    "cache-control": cacheControl,
    "access-control-allow-origin": "*",
  });
  if (range) headers.set("content-range", `bytes ${start}-${end}/${total}`);
  if (headOnly) {
    return new Response(null, { status: range ? 206 : 200, headers });
  }
  return new Response(payload as unknown as BodyInit, { status: range ? 206 : 200, headers });
}

async function serveHlsPlaylist(c: any, token: string, sig: string): Promise<Response> {
  const env: Bindings = c.env;
  const payload = hlsParseToken(env, token, sig);
  if (!payload) throw new HttpError(403, "HLS_TOKEN_INVALID_OR_EXPIRED");
  const origin = new URL(c.req.url).origin;
  const headOnlyPlaylist = c.req.method === "HEAD";
  const playlistCacheKey = hlsPlaylistCacheKey(payload.u, payload.s, payload.r, payload.a);
  const cachedPlaylist = await hlsGetCachedPlaylist(playlistCacheKey);
  if (cachedPlaylist) {
    const cachedBody = new TextEncoder().encode(cachedPlaylist.text);
    const cachedHeaders = new Headers({
      "content-type": "application/vnd.apple.mpegurl; charset=utf-8",
      "content-length": String(cachedBody.byteLength),
      "cache-control": "public, max-age=30",
      "access-control-allow-origin": "*",
      "x-mom-hls": "edge-relay",
      "x-mom-hls-cache": "HIT",
      "x-mom-hls-segments": String(cachedPlaylist.segments),
    });
    if (headOnlyPlaylist) return new Response(null, { status: 200, headers: cachedHeaders });
    return new Response(cachedPlaylist.text, { status: 200, headers: cachedHeaders });
  }
  let fetched: HlsFetchedMedia;
  try {
    fetched = await hlsFetchMedia(payload.u, payload);
    // 单线路 master（如 JavDay）在云端直接解到 media playlist，少一次客户端往返。
    for (let depth = 0; depth < 2 && fetched.kind === "playlist" && fetched.text; depth += 1) {
      const text = fetched.text;
      if (!/#EXT-X-STREAM-INF/i.test(text) || /#EXTINF:/i.test(text)) break;
      const uris: string[] = [];
      for (const rawLine of text.split(/\r?\n/)) {
        const line = rawLine.trim();
        if (!line || line.startsWith("#")) continue;
        try { uris.push(new URL(line, fetched.baseUrl).toString()); } catch { /* ignore */ }
      }
      if (uris.length !== 1) break;
      const nested = await hlsFetchMedia(uris[0], payload);
      if (nested.kind !== "playlist" || !nested.text) break;
      fetched = nested;
    }
  } catch (error) {
    if (error instanceof HttpError) throw error;
    throw new HttpError(502, `HLS_UPSTREAM_FAILED_${javErrText(error).slice(0, 80)}`);
  }
  if (fetched.kind === "media" && fetched.bytes) {
    return hlsMediaResponse(fetched.bytes, fetched.contentType || "video/mp2t", c.req.header("range") || null, c.req.method === "HEAD", "public, max-age=60");
  }
  const baseUrl = fetched.baseUrl;
  const sid = hlsSessionId(env, token, sig, baseUrl);
  let executionCtx: any;
  try { executionCtx = c.executionCtx; } catch { executionCtx = undefined; }
  await hlsStoreSession(env, sid, { t: token, s: sig, b: baseUrl }, executionCtx);
  const rewritten = hlsRewritePlaylist(env, origin, fetched.text || "", baseUrl, hlsUpstreamHeaders(payload), payload.s, sid);
  await hlsStoreCachedPlaylist(playlistCacheKey, rewritten.text, rewritten.segmentUrls.length);
  // 正片分片按顺序预取：先首段（决定起播），完成后后台再取第二段，避免多个大分片抢带宽拖慢首段；最多等 1.5 秒即返回播放列表。
  if (rewritten.segmentUrls.length > 0) {
    const prefetch = (async () => {
      await hlsPrefetchSegment(env, rewritten.segmentUrls[0], payload);
      if (rewritten.segmentUrls.length > 1) await hlsPrefetchSegment(env, rewritten.segmentUrls[1], payload);
    })();
    await Promise.race([prefetch, new Promise((resolve) => setTimeout(resolve, 1500))]);
    if (executionCtx) {
      try { executionCtx.waitUntil(prefetch); } catch { /* ignore */ }
    }
  }
  const body = new TextEncoder().encode(rewritten.text);
  const headers = new Headers({
    "content-type": "application/vnd.apple.mpegurl; charset=utf-8",
    "content-length": String(body.byteLength),
    "cache-control": "public, max-age=30",
    "access-control-allow-origin": "*",
    "x-mom-hls": "edge-relay",
    "x-mom-hls-cache": "MISS",
    "x-mom-hls-segments": String(rewritten.segmentUrls.length),
  });
  if (headOnlyPlaylist) return new Response(null, { status: 200, headers });
  return new Response(rewritten.text, { status: 200, headers });
}

async function serveHlsSegment(c: any, sid: string, mode: string, encoded: string): Promise<Response> {
  const env: Bindings = c.env;
  const session = await hlsLoadSession(env, sid);
  if (!session) throw new HttpError(404, "HLS_SESSION_NOT_FOUND");
  const payload = hlsParseToken(env, session.t, session.s);
  if (!payload) throw new HttpError(403, "HLS_TOKEN_INVALID_OR_EXPIRED");
  let upstreamUrl = "";
  try {
    if (mode === "f") {
      const filename = hlsTextDecodeB64u(encoded);
      if (!filename || filename.includes("/") || filename.includes("\\") || filename.includes("..")) throw new Error("bad filename");
      upstreamUrl = new URL(filename, hlsDirectoryUrl(session.b)).toString();
    } else if (mode === "x") {
      upstreamUrl = hlsTextDecodeB64u(encoded);
      if (!/^https?:\/\//i.test(upstreamUrl)) throw new Error("bad absolute url");
    } else {
      throw new Error("bad mode");
    }
  } catch {
    throw new HttpError(400, "HLS_SEGMENT_URL_INVALID");
  }
  const rangeHeader = c.req.header("range") || null;
  const headOnly = c.req.method === "HEAD";
  const cacheKey = hlsSegmentCacheKey(upstreamUrl);
  const cached = await hlsGetCachedSegment(cacheKey);
  if (cached) {
    const hitResponse = hlsMediaResponse(cached.bytes, cached.contentType, rangeHeader, headOnly, `public, max-age=${HLS_SEGMENT_CACHE_TTL_SECONDS}, immutable`);
    hitResponse.headers.set("x-mom-hls-cache", "HIT");
    return hitResponse;
  }
  let fetched: HlsFetchedMedia;
  try {
    fetched = await hlsFetchSegmentShared(upstreamUrl, payload);
  } catch (error) {
    if (error instanceof HttpError) throw error;
    throw new HttpError(502, `HLS_SEGMENT_UPSTREAM_FAILED_${javErrText(error).slice(0, 80)}`);
  }
  if (fetched.kind === "playlist") {
    const origin = new URL(c.req.url).origin;
    const token = session.t;
    const baseUrl = fetched.baseUrl;
    const innerSid = hlsSessionId(env, token, session.s, baseUrl);
    await hlsStoreSession(env, innerSid, { t: token, s: session.s, b: baseUrl });
    const rewritten = hlsRewritePlaylist(env, origin, fetched.text || "", baseUrl, hlsUpstreamHeaders(payload), payload.s, innerSid);
    return new Response(rewritten.text, {
      status: 200,
      headers: {
        "content-type": "application/vnd.apple.mpegurl; charset=utf-8",
        "cache-control": "public, max-age=20",
        "access-control-allow-origin": "*",
        "x-mom-hls": "edge-relay-nested",
      },
    });
  }
  const bytes = fetched.bytes || new Uint8Array();
  const contentType = fetched.contentType || "video/mp2t";
  if (bytes.byteLength <= HLS_MAX_BUFFERED_SEGMENT_BYTES) {
    await hlsStoreCachedSegment(cacheKey, bytes, contentType);
  }
  const missResponse = hlsMediaResponse(bytes, contentType, rangeHeader, headOnly, `public, max-age=${HLS_SEGMENT_CACHE_TTL_SECONDS}, immutable`);
  missResponse.headers.set("x-mom-hls-cache", "MISS");
  return missResponse;
}

function cloudHlsPlaylistUrl(env: Bindings, origin: string, url: string, headers: Record<string, string> | null | undefined, source: string): string {
  const clean = (url || "").trim();
  if (!clean || !/^https?:\/\//i.test(clean)) return "";
  if (clean.includes("/api/jav/hls/")) return clean;
  return hlsMakePlaylistUrl(env, origin, clean, headers, source);
}

function cloudifyJavPlayback(
  env: Bindings,
  origin: string,
  sourceId: string,
  playback: Record<string, unknown> | null,
  fallbackHeaders: Record<string, string> = {},
): Record<string, unknown> | null {
  if (!playback) return null;
  const source = sourceId.toLowerCase();
  if (!(JAV_PLAYBACK_SOURCE_IDS as readonly string[]).includes(source)) return playback;
  const clone: Record<string, unknown> = { ...playback };
  const rawHeaders: Record<string, string> = {};
  if (isRecord(playback.headers)) {
    for (const [key, value] of Object.entries(playback.headers)) {
      if (typeof value === "string" && value.trim()) rawHeaders[key] = value.trim();
    }
  }
  for (const [key, value] of Object.entries(fallbackHeaders)) {
    if (rawHeaders[key] === undefined) rawHeaders[key] = value;
  }
  if (source === "javplaypro") {
    const rawUrl = typeof clone.url === "string" ? clone.url : (typeof clone.play_url === "string" ? clone.play_url : "");
    if (!rawUrl) return clone;
    const proxy = cloudHlsPlaylistUrl(env, origin, rawUrl, { referer: "https://javplaypro.cc/", origin: "https://javplaypro.cc", ...rawHeaders }, source);
    return {
      ...clone,
      url: proxy,
      play_url: proxy,
      playlist_url: proxy,
      kind: "m3u8",
      container: "",
      headers: {},
      cloud_hls: true,
    };
  }
  if (source === "123av") {
    // 123AV 的媒体域名 freeboldspirit.site 会拦截 Cloudflare Worker 出口（403 挑战），
    // 云端保留原始播放地址与请求头，由客户端本地 HLS 网关改写与回源；手机直连该媒体域名可用。
    const rawMaster = typeof clone.url === "string" ? clone.url : (typeof clone.play_url === "string" ? clone.play_url : "");
    if (!rawMaster) return clone;
    const ref = rawHeaders["Referer"] || rawHeaders["referer"] || "https://sadie-shop.site/";
    const org = rawHeaders["Origin"] || rawHeaders["origin"] || (() => { try { return new URL(ref).origin; } catch { return "https://sadie-shop.site"; } })();
    const directHeaders = {
      "Referer": ref,
      "Origin": org,
      "User-Agent": IPHONE_UA,
    };
    const rawStreams: Record<string, unknown>[] = [];
    for (const item of Array.isArray(clone.streams) ? clone.streams : []) {
      if (!isRecord(item) || typeof item.url !== "string" || !item.url) continue;
      rawStreams.push({ ...item, headers: directHeaders });
    }
    return {
      ...clone,
      url: rawMaster,
      play_url: rawMaster,
      playlist_url: rawMaster,
      streams: rawStreams,
      kind: "m3u8",
      container: "",
      headers: directHeaders,
      cloud_hls: false,
      cloud_direct: true,
      cloud_note: "123av-media-direct",
    };
  }
  const rawUrl = typeof clone.url === "string" ? clone.url : (typeof clone.play_url === "string" ? clone.play_url : "");
  const streamsRaw = Array.isArray(clone.streams) ? clone.streams : [];
  const streams: Record<string, unknown>[] = [];
  for (const item of streamsRaw) {
    if (!isRecord(item) || typeof item.url !== "string" || !item.url) continue;
    streams.push({
      ...item,
      url: cloudHlsPlaylistUrl(env, origin, item.url, rawHeaders, source),
    });
  }
  const proxyUrl = rawUrl ? cloudHlsPlaylistUrl(env, origin, rawUrl, rawHeaders, source) : (streams[0]?.url as string || "");
  if (!proxyUrl) return clone;
  if (streams.length === 0) {
    streams.push({
      url: proxyUrl,
      quality: typeof clone.quality === "string" && clone.quality ? clone.quality : "自动",
      resolution: "",
      bandwidth: null,
    });
  }
  const playlistRaw = typeof clone.playlist_url === "string" ? clone.playlist_url : rawUrl;
  const playlistProxy = playlistRaw ? cloudHlsPlaylistUrl(env, origin, playlistRaw, rawHeaders, source) : proxyUrl;
  return {
    ...clone,
    url: proxyUrl,
    play_url: proxyUrl,
    playlist_url: playlistProxy,
    streams,
    kind: "m3u8",
    container: "",
    headers: {},
    cloud_hls: true,
  };
}

// ---- JAV metadata catalog ----

function extractJavPlayback(payloadJson: string): { play_url: string; playback: Record<string, unknown> | null } {
  const payload = parseJsonAny(payloadJson);
  if (!isRecord(payload)) return { play_url: "", playback: null };
  const playback = isRecord(payload.playback) ? payload.playback : null;
  const playUrl = typeof payload.play_url === "string" && payload.play_url
    ? payload.play_url
    : (playback && typeof playback.url === "string" ? playback.url : "");
  return { play_url: playUrl, playback };
}

function isKnownJavPlaybackSourceId(sourceId: string): boolean {
  return (JAV_PLAYBACK_SOURCE_IDS as readonly string[]).includes(sourceId);
}

function javPlaybackSourceRank(sourceId: string): number {
  const index = (JAV_PLAYBACK_SOURCE_IDS as readonly string[]).indexOf(sourceId);
  return index < 0 ? 99 : index;
}

function javWorkRowFromSourceRow(source: JavWorkSourceRow): JavWorkRow {
  return {
    code: source.code,
    title: source.title,
    actresses_json: source.actresses_json,
    genres_json: source.genres_json,
    studio: source.studio,
    release_date: source.release_date,
    cover_url: source.cover_url,
    stills_json: source.stills_json,
    source_id: source.source_id,
    payload_json: source.payload_json,
    expires_at: null,
    created_at: source.updated_at,
    updated_at: source.updated_at,
  };
}

function serializeJavWorkSource(row: JavWorkSourceRow, origin = "", env?: Bindings) {
  const info = extractJavPlayback(row.payload_json);
  const cloudPlayback = env ? cloudifyJavPlayback(env, origin, row.source_id, info.playback) : info.playback;
  let playUrl = info.play_url;
  if (env && isKnownJavPlaybackSourceId(row.source_id)) {
    if (cloudPlayback && typeof cloudPlayback.url === "string" && cloudPlayback.url) {
      playUrl = cloudPlayback.url;
    } else if (playUrl) {
      playUrl = cloudHlsPlaylistUrl(env, origin, playUrl, null, row.source_id) || playUrl;
    }
  }
  return {
    source_id: row.source_id,
    title: row.title,
    cover_url: coverProxyUrl(row.cover_url, origin),
    release_date: row.release_date,
    play_url: playUrl,
    playback: cloudPlayback,
    updated_at: row.updated_at,
  };
}

function serializeJavPlaybackEntry(
  env: Bindings | undefined,
  origin: string,
  sourceId: string,
  payloadJson: string,
): Record<string, unknown> | null {
  const info = extractJavPlayback(payloadJson);
  const cloudPlayback = env ? cloudifyJavPlayback(env, origin, sourceId, info.playback) : info.playback;
  let playUrl = info.play_url;
  if (env && isKnownJavPlaybackSourceId(sourceId)) {
    if (cloudPlayback && typeof cloudPlayback.url === "string" && cloudPlayback.url) {
      playUrl = cloudPlayback.url;
    } else if (playUrl) {
      playUrl = cloudHlsPlaylistUrl(env, origin, playUrl, null, sourceId) || playUrl;
    }
  }
  if (!playUrl && !cloudPlayback) return null;
  return {
    source_id: sourceId,
    play_url: playUrl,
    ...(cloudPlayback ?? {}),
  };
}

function serializeJavWork(row: JavWorkRow, sources: JavWorkSourceRow[] = [], origin = "", env?: Bindings) {
  const sortedSources = [...sources].sort((left, right) => {
    if (left.source_id === right.source_id) return 0;
    if (left.source_id === "javranking") return -1;
    if (right.source_id === "javranking") return 1;
    return left.source_id.localeCompare(right.source_id);
  });
  const rankingSource = sortedSources.find((source) => source.source_id === "javranking") || null;
  const primary = rankingSource || row;
  const primarySourceId = rankingSource ? "javranking" : row.source_id;

  const playback: Record<string, unknown>[] = [];
  const playbackSources = sortedSources
    .filter((source) => isKnownJavPlaybackSourceId(source.source_id))
    .sort((left, right) => javPlaybackSourceRank(left.source_id) - javPlaybackSourceRank(right.source_id));
  const seenPlayback = new Set<string>();
  for (const source of playbackSources) {
    if (seenPlayback.has(source.source_id)) continue;
    const entry = serializeJavPlaybackEntry(env, origin, source.source_id, source.payload_json);
    if (entry) {
      playback.push(entry);
      seenPlayback.add(source.source_id);
    }
  }
  if (playback.length === 0 || (isKnownJavPlaybackSourceId(row.source_id) && !seenPlayback.has(row.source_id))) {
    const ownEntry = serializeJavPlaybackEntry(env, origin, row.source_id, row.payload_json);
    if (ownEntry && !seenPlayback.has(row.source_id)) playback.push(ownEntry);
  }

  const primaryPayload = parseJsonAny(primary.payload_json);
  const rawReviews = isRecord(primaryPayload) && Array.isArray(primaryPayload.reviews) ? primaryPayload.reviews : [];
  const reviews = rawReviews.map(normalizeJavRankingReview).filter((entry): entry is JavRankingReview => entry !== null);
  return {
    code: row.code,
    title: primary.title,
    actresses: parseJsonArray(primary.actresses_json),
    genres: parseJsonArray(primary.genres_json),
    studio: primary.studio,
    release_date: primary.release_date,
    cover_url: coverProxyUrl(primary.cover_url, origin),
    stills: parseJsonArray(primary.stills_json).map((url) => coverProxyUrl(url, origin)),
    reviews,
    review_count: reviews.length,
    source_id: primarySourceId,
    primary_source: primarySourceId,
    sources: sortedSources.map((source) => serializeJavWorkSource(source, origin, env)),
    playback,
    payload: primaryPayload,
    expires_at: row.expires_at,
    created_at: row.created_at,
    updated_at: row.updated_at,
  };
}

function serializeJavActress(row: JavActressRow) {
  return {
    name: row.name,
    name_ja: row.name_ja,
    avatar_url: row.avatar_url,
    profile: parseJsonAny(row.profile_json),
    updated_at: row.updated_at,
  };
}

function parseJavWorkInput(raw: unknown, ts: number): JavWorkRow {
  if (!isRecord(raw)) throw new HttpError(400, "INVALID_WORK");
  const code = parseCode(requiredString(raw, "code", 64));
  const title = optionalString(raw, "title", 300);
  const actresses = parseStringArray(raw.actresses, "actresses", 80, 50);
  const genres = parseStringArray(raw.genres, "genres", 80, 50);
  const studio = optionalString(raw, "studio", 200);
  const releaseDate = optionalString(raw, "release_date", 32);
  const coverUrl = optionalString(raw, "cover_url", 1000);
  const stills = parseStringArray(raw.stills, "stills", 1000, 30);
  let sourceId = optionalString(raw, "source_id", 64).toLowerCase() || "manual";
  if (!SOURCE_ID_RE.test(sourceId)) throw new HttpError(400, "INVALID_SOURCE_ID");
  const payload = parsePayload(raw.payload);
  const ttl = parseTtl(raw.ttl_seconds, null);
  const expiresAt = ttl === null ? null : ts + ttl * 1000;
  return {
    code,
    title,
    actresses_json: JSON.stringify(actresses),
    genres_json: JSON.stringify(genres),
    studio,
    release_date: releaseDate,
    cover_url: coverUrl,
    stills_json: JSON.stringify(stills),
    source_id: sourceId,
    payload_json: payload.json,
    expires_at: expiresAt,
    created_at: ts,
    updated_at: ts,
  };
}

function javWorkUpsertStatement(db: D1Database, row: JavWorkRow): D1PreparedStatement {
  return db.prepare(
    `INSERT INTO jav_works (
       code, title, actresses_json, genres_json, studio, release_date, cover_url,
       stills_json, source_id, payload_json, expires_at, created_at, updated_at
     ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT(code) DO UPDATE SET
       title = excluded.title,
       actresses_json = excluded.actresses_json,
       genres_json = excluded.genres_json,
       studio = excluded.studio,
       release_date = excluded.release_date,
       cover_url = excluded.cover_url,
       stills_json = excluded.stills_json,
       source_id = excluded.source_id,
       payload_json = excluded.payload_json,
       expires_at = excluded.expires_at,
       updated_at = excluded.updated_at`,
  ).bind(
    row.code, row.title, row.actresses_json, row.genres_json, row.studio,
    row.release_date, row.cover_url, row.stills_json, row.source_id,
    row.payload_json, row.expires_at, row.created_at, row.updated_at,
  );
}

function javWorkSourceFromRow(row: JavWorkRow): JavWorkSourceRow {
  return {
    code: row.code,
    source_id: row.source_id,
    title: row.title,
    actresses_json: row.actresses_json,
    genres_json: row.genres_json,
    studio: row.studio,
    release_date: row.release_date,
    cover_url: row.cover_url,
    stills_json: row.stills_json,
    payload_json: row.payload_json,
    updated_at: row.updated_at,
  };
}

function javWorkSourceUpsertStatement(db: D1Database, row: JavWorkSourceRow): D1PreparedStatement {
  return db.prepare(
    `INSERT INTO jav_work_sources (
       code, source_id, title, actresses_json, genres_json, studio, release_date,
       cover_url, stills_json, payload_json, updated_at
     ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT(code, source_id) DO UPDATE SET
       title = excluded.title,
       actresses_json = excluded.actresses_json,
       genres_json = excluded.genres_json,
       studio = excluded.studio,
       release_date = excluded.release_date,
       cover_url = excluded.cover_url,
       stills_json = excluded.stills_json,
       payload_json = excluded.payload_json,
       updated_at = excluded.updated_at`,
  ).bind(
    row.code, row.source_id, row.title, row.actresses_json, row.genres_json,
    row.studio, row.release_date, row.cover_url, row.stills_json,
    row.payload_json, row.updated_at,
  );
}

async function loadJavWorkSources(db: D1Database, codes: string[]): Promise<Map<string, JavWorkSourceRow[]>> {
  const output = new Map<string, JavWorkSourceRow[]>();
  const uniqueCodes = Array.from(new Set(codes.filter(Boolean)));
  if (uniqueCodes.length === 0) return output;
  const placeholders = uniqueCodes.map(() => "?").join(",");
  const result = await db.prepare(
    `SELECT * FROM jav_work_sources WHERE code IN (${placeholders}) ORDER BY updated_at DESC, source_id ASC`,
  ).bind(...uniqueCodes).all<JavWorkSourceRow>();
  for (const row of result.results ?? []) {
    const list = output.get(row.code) ?? [];
    list.push(row);
    output.set(row.code, list);
  }
  return output;
}

type JavKvSnapshot = {
  v: number;
  code: string;
  updated_at: number;
  work?: JavWorkRow | null;
  sources?: Record<string, JavWorkSourceRow>;
};

function javKvSnapshotKey(code: string): string {
  return `jav:snap:v2:${code}`;
}

function javIsD1WriteLimitError(error: unknown): boolean {
  const text = error instanceof Error ? error.message : String(error);
  return /daily row write limit|D1.*write limit|exceeded D1/i.test(text);
}

async function loadJavKvSnapshot(env: Bindings, code: string): Promise<JavKvSnapshot | null> {
  try {
    const raw = await env.LTX_CACHE?.get(javKvSnapshotKey(code));
    if (!raw) return null;
    const parsed: unknown = JSON.parse(raw);
    if (!isRecord(parsed) || !isRecord(parsed.sources)) return null;
    return parsed as unknown as JavKvSnapshot;
  } catch {
    return null;
  }
}

/// KV 没有原生批量 get；限制并发 8 路，避免列表页 100 行同时打满 KV 连接/子请求调度。
async function loadJavKvSnapshotsBatched(env: Bindings, codes: string[]): Promise<Map<string, JavKvSnapshot>> {
  const out = new Map<string, JavKvSnapshot>();
  if (!env.LTX_CACHE || codes.length === 0) return out;
  let cursor = 0;
  const workers = Array.from({ length: Math.min(8, codes.length) }, async () => {
    while (true) {
      const index = cursor;
      cursor += 1;
      if (index >= codes.length) return;
      const code = codes[index];
      const snapshot = await loadJavKvSnapshot(env, code);
      if (snapshot) out.set(code, snapshot);
    }
  });
  await Promise.all(workers);
  return out;
}

function javSourceHasPlaybackRow(row: JavWorkSourceRow): boolean {
  const info = extractJavPlayback(row.payload_json);
  return Boolean(info.play_url || info.playback);
}

async function saveJavKvSnapshot(
  env: Bindings,
  code: string,
  rows: JavWorkRow[],
  primary?: JavWorkRow | null,
): Promise<void> {
  if (!env.LTX_CACHE) return;
  try {
    const snapshot = await loadJavKvSnapshot(env, code) || { v: 2, code, updated_at: 0, sources: {} };
    if (!isRecord(snapshot.sources)) snapshot.sources = {};
    for (const item of rows) {
      if (!(JAV_ONLINE_SOURCE_IDS as readonly string[]).includes(item.source_id)) continue;
      const sourceRow = javWorkSourceFromRow(item);
      const existing = snapshot.sources[item.source_id];
      // 播放源详情临时失败时，不覆盖 24 小时内已经拿到的可用播放地址。
      if (existing && javSourceHasPlaybackRow(existing) && !javSourceHasPlaybackRow(sourceRow)
        && (sourceRow.updated_at - existing.updated_at) < 24 * 3_600_000) {
        continue;
      }
      snapshot.sources[item.source_id] = sourceRow;
      if (item.source_id === "javranking") {
        snapshot.work = javWorkRowFromSourceRow(sourceRow);
      }
    }
    if (primary && (primary.source_id === "javranking" || !snapshot.work)) {
      snapshot.work = primary;
      if ((JAV_ONLINE_SOURCE_IDS as readonly string[]).includes(primary.source_id)) {
        snapshot.sources[primary.source_id] = javWorkSourceFromRow(primary);
      }
    }
    snapshot.updated_at = now();
    await env.LTX_CACHE.put(javKvSnapshotKey(code), JSON.stringify(snapshot), { expirationTtl: 7 * 86_400 });
  } catch {
    // KV 只做写入限额期间的兜底与读取加速，写失败不阻断请求
  }
}

async function mergeJavStateWithKv(
  env: Bindings,
  code: string,
  row: JavWorkRow | null,
  sources: JavWorkSourceRow[],
  snapshotOverride?: JavKvSnapshot | null,
): Promise<{ row: JavWorkRow | null; sources: JavWorkSourceRow[] }> {
  const snapshot = snapshotOverride !== undefined ? snapshotOverride : await loadJavKvSnapshot(env, code);
  if (!snapshot) return { row, sources };
  const byId = new Map<string, JavWorkSourceRow>();
  for (const source of sources) byId.set(source.source_id, source);
  for (const [sourceId, source] of Object.entries(snapshot.sources || {})) {
    if (!isRecord(source) || typeof source.source_id !== "string") continue;
    const existing = byId.get(sourceId);
    if (existing && javSourceHasPlaybackRow(existing) && !javSourceHasPlaybackRow(source as unknown as JavWorkSourceRow)
      && ((source.updated_at || 0) - (existing.updated_at || 0)) < 24 * 3_600_000) {
      continue;
    }
    if (!existing || (source.updated_at || 0) >= (existing.updated_at || 0)) {
      byId.set(sourceId, source as unknown as JavWorkSourceRow);
    }
  }
  const merged = Array.from(byId.values());
  const ranking = merged.find((source) => source.source_id === "javranking");
  let nextRow = row;
  if (ranking) {
    const needRanking = !nextRow
      || nextRow.source_id !== "javranking"
      || parseJsonArray(nextRow.genres_json).length === 0
      || (ranking.updated_at || 0) >= (nextRow.updated_at || 0);
    if (needRanking) {
      nextRow = javWorkRowFromSourceRow(ranking);
      if (row?.created_at) nextRow.created_at = row.created_at;
    }
  } else if (snapshot.work && (!nextRow || (snapshot.work.updated_at || 0) > (nextRow.updated_at || 0))) {
    nextRow = snapshot.work;
  }
  return { row: nextRow, sources: merged };
}

async function loadMergedJavWork(
  env: Bindings,
  code: string,
): Promise<{ row: JavWorkRow | null; sources: JavWorkSourceRow[] }> {
  const dbRow = await env.DB.prepare("SELECT * FROM jav_works WHERE code = ?").bind(code).first<JavWorkRow>();
  const sourceMap = await loadJavWorkSources(env.DB, [code]);
  return await mergeJavStateWithKv(env, code, dbRow || null, sourceMap.get(code) ?? []);
}

function canonicalJavCode(value: string): string {
  const compact = value.trim().toUpperCase().replace(/[^A-Z0-9]/g, "");
  const match = /^[0-9]*([A-Z]+)0*(\d+)([A-Z]*)$/.exec(compact);
  if (!match) return compact;
  return `${match[1]}${Number(match[2])}${match[3]}`;
}

function sameJavCode(left: string, right: string): boolean {
  const a = canonicalJavCode(left);
  const b = canonicalJavCode(right);
  return Boolean(a) && a === b;
}

function codeFromDmmCid(cid: string): string {
  const cleaned = cid.trim().toUpperCase().replace(/^[0-9]+/, "");
  return cleaned;
}

type DmmContent = Record<string, unknown>;

async function dmmGraphQL(query: string, variables: Record<string, unknown>): Promise<Record<string, unknown>> {
  const result = await fetchText("https://api.video.dmm.co.jp/graphql", {
    method: "POST",
    timeoutMs: 12_000,
    headers: {
      "user-agent": BROWSER_UA,
      "accept": "application/json",
      "content-type": "application/json",
      "origin": "https://video.dmm.co.jp",
      "referer": "https://video.dmm.co.jp/",
    },
    body: JSON.stringify({ query, variables }),
  });
  if (result.status < 200 || result.status >= 300) {
    throw new Error(`DMM_HTTP_${result.status}`);
  }
  let parsed: unknown;
  try {
    parsed = JSON.parse(result.text);
  } catch {
    throw new Error("DMM_INVALID_JSON");
  }
  if (!isRecord(parsed) || !isRecord(parsed.data)) throw new Error("DMM_GRAPHQL_REJECTED");
  return parsed.data;
}

async function dmmContent(cid: string): Promise<DmmContent | null> {
  const query =
    "query PeachContent($id: ID!) { ppvContent(id: $id) { id title description makerContentId makerReleasedAt duration maker { id name } label { id name } series { id name } actresses { id name } directors { id name } genres { id name } packageImage { largeUrl mediumUrl } sampleImages { imageUrl } } }";
  const data = await dmmGraphQL(query, { id: cid });
  return isRecord(data.ppvContent) ? data.ppvContent : null;
}

function dmmItemMatches(code: string, item: DmmContent): boolean {
  const maker = typeof item.makerContentId === "string" ? item.makerContentId : "";
  const id = typeof item.id === "string" ? item.id : "";
  return sameJavCode(code, maker) || sameJavCode(code, id) || sameJavCode(code, codeFromDmmCid(id));
}

function namedEntries(value: unknown, keys: string[]): string[] {
  if (!Array.isArray(value)) return [];
  const output: string[] = [];
  for (const entry of value) {
    if (!isRecord(entry)) continue;
    for (const key of keys) {
      const raw = entry[key];
      if (typeof raw === "string" && raw.trim()) {
        const name = raw.trim();
        if (!output.includes(name) && name.length <= 80) output.push(name);
        break;
      }
    }
    if (output.length >= 50) break;
  }
  return output;
}

function isoDate(value: unknown): string {
  if (typeof value !== "string") return "";
  const trimmed = value.trim();
  if (!trimmed) return "";
  return /^\d{4}-\d{2}-\d{2}/.test(trimmed) ? trimmed.slice(0, 10) : trimmed.slice(0, 32);
}

async function fetchDmmJav(code: string, ts: number): Promise<JavWorkRow | null> {
  const upper = code.toUpperCase();
  const letters = firstMatch("^(?:[0-9]{3}|7|49)?([A-Z]{2,8})-?[0-9]", upper, "i");
  const digits = firstMatch("[A-Z]{2,8}-?([0-9]{1,5})(?:[A-Z]{0,2})?$", upper, "i");
  const suffix = firstMatch("[A-Z]{2,8}-?[0-9]{1,5}([A-Z]{0,2})$", upper, "i");
  const digitValue = Number(digits);
  if (!letters || !Number.isFinite(digitValue) || digitValue <= 0) return null;
  const guess = `${letters.toLowerCase()}${String(digitValue).padStart(5, "0")}${suffix.toLowerCase()}`;

  let item: DmmContent | null = null;
  try {
    item = await dmmContent(guess);
    if (item && !dmmItemMatches(code, item)) item = null;
  } catch {
    item = null;
  }

  if (!item) {
    const searchQuery =
      "query PeachSearch($limit: Int!, $sort: ContentSearchPPVSort!, $queryWord: String) { legacySearchPPV(limit: $limit, sort: $sort, queryWord: $queryWord) { result { contents { id } } } }";
    const data = await dmmGraphQL(searchQuery, {
      limit: 30,
      sort: "RELEASE_DATE",
      queryWord: `${letters} ${digits}`,
    });
    const search = isRecord(data.legacySearchPPV) ? data.legacySearchPPV : null;
    const result = search && isRecord(search.result) ? search.result : null;
    const contents = result && Array.isArray(result.contents) ? result.contents : [];
    let attempts = 0;
    for (const row of contents) {
      if (!isRecord(row) || typeof row.id !== "string" || !row.id) continue;
      if (row.id === guess || !sameJavCode(code, codeFromDmmCid(row.id))) continue;
      attempts += 1;
      try {
        const candidate = await dmmContent(row.id);
        if (candidate && dmmItemMatches(code, candidate)) {
          item = candidate;
          break;
        }
      } catch {
        // 尝试下一条候选
      }
      if (attempts >= 3) break;
    }
  }

  if (!item) return null;
  const maker = isRecord(item.maker) && typeof item.maker.name === "string" ? item.maker.name.trim() : "";
  const packageImage = isRecord(item.packageImage) ? item.packageImage : {};
  const largeUrl = typeof packageImage.largeUrl === "string" ? packageImage.largeUrl.trim() : "";
  const mediumUrl = typeof packageImage.mediumUrl === "string" ? packageImage.mediumUrl.trim() : "";
  const samples: string[] = [];
  if (Array.isArray(item.sampleImages)) {
    for (const sample of item.sampleImages) {
      if (!isRecord(sample) || typeof sample.imageUrl !== "string") continue;
      const url = sample.imageUrl.trim();
      if (url && !samples.includes(url) && url.length <= 1000) samples.push(url);
      if (samples.length >= 30) break;
    }
  }
  const displayCode = typeof item.makerContentId === "string" && item.makerContentId.trim()
    ? item.makerContentId.trim().toUpperCase()
    : code.toUpperCase();
  const payload: Record<string, unknown> = {
    provider: "dmm",
    id: typeof item.id === "string" ? item.id : guess,
    maker_content_id: displayCode,
    duration: typeof item.duration === "number" ? item.duration : null,
    label: isRecord(item.label) && typeof item.label.name === "string" ? item.label.name : "",
    series: isRecord(item.series) && typeof item.series.name === "string" ? item.series.name : "",
    description: typeof item.description === "string" ? item.description.slice(0, 2000) : "",
    fetched_at: ts,
  };
  const payloadSafe = parsePayload(payload);
  return {
    code: parseCode(displayCode),
    title: typeof item.title === "string" ? item.title.trim().slice(0, 300) : "",
    actresses_json: JSON.stringify(namedEntries(item.actresses, ["name"])),
    genres_json: JSON.stringify(namedEntries(item.genres, ["name"])),
    studio: maker.slice(0, 200),
    release_date: isoDate(item.makerReleasedAt),
    cover_url: (largeUrl || mediumUrl).slice(0, 1000),
    stills_json: JSON.stringify(samples),
    source_id: "dmm",
    payload_json: payloadSafe.json,
    expires_at: null,
    created_at: ts,
    updated_at: ts,
  };
}

async function fetchJavbusJav(code: string, ts: number, env: Bindings): Promise<JavWorkRow | null> {
  const url = `https://www.javbus.com/${encodeURIComponent(code.toUpperCase())}`;
  let html = "";
  try {
    html = await fetchHtmlWithChallengeFallback(env, url, "JAVBUS", 12_000, {
      cookie: "age=verified; existmag=all; dv=1",
    });
  } catch (error) {
    if (/JAVBUS_HTTP_404/.test(javErrText(error))) return null;
    throw error;
  }
  const shown = cleanHtmlText(firstMatch('<span class="header">(?:識別碼|识别码)[:：]</span>([\\s\\S]*?)</p>', html));
  if (!shown || !sameJavCode(code, shown)) return null;
  const base = "https://www.javbus.com/";
  let title = cleanHtmlText(firstMatch("<h3>([\\s\\S]*?)</h3>", html));
  if (title.toUpperCase().startsWith(shown.toUpperCase())) title = title.slice(shown.length).trim();
  const actresses: string[] = [];
  const starRegex = /<div class="star-name">([\s\S]*?)<\/div>/gi;
  for (let match = starRegex.exec(html); match; match = starRegex.exec(html)) {
    const name = cleanHtmlText(match[1]).slice(0, 80);
    if (name && !actresses.includes(name)) actresses.push(name);
    if (actresses.length >= 50) break;
  }
  const releaseDate = cleanHtmlText(firstMatch('<span class="header">(?:發行日期|发行日期)[:：]</span>([\\s\\S]*?)</p>', html)).slice(0, 32);
  const coverHref = firstMatch('<a\\b[^>]*class="[^"]*bigImage[^"]*"[^>]*href="([^"]+)"', html)
    || firstMatch('<a\\b[^>]*href="([^"]+)"[^>]*class="[^"]*bigImage[^"]*"', html);
  const cover = absoluteUrl(coverHref, base).slice(0, 1000);
  const stills: string[] = [];
  const sampleRegex = /<a\b[^>]*class="[^"]*sample-box[^"]*"[^>]*href="([^"]+)"/gi;
  for (let match = sampleRegex.exec(html); match; match = sampleRegex.exec(html)) {
    const url = absoluteUrl(decodeHtmlEntities(match[1]), base);
    if (url && !stills.includes(url) && url.length <= 1000) stills.push(url);
    if (stills.length >= 30) break;
  }
  const genres: string[] = [];
  const genreAnchor = html.indexOf("類別:");
  const genreAnchorAlt = genreAnchor >= 0 ? genreAnchor : html.indexOf("类别:");
  if (genreAnchorAlt >= 0) {
    const block = html.slice(genreAnchorAlt, genreAnchorAlt + 6000);
    const genreRegex = /<a\b[^>]*href="[^"]*\/genre\/\d+[^"]*"[^>]*>([\s\S]*?)<\/a>/gi;
    for (let match = genreRegex.exec(block); match; match = genreRegex.exec(block)) {
      const name = cleanHtmlText(match[1]).slice(0, 80);
      if (name && !genres.includes(name)) genres.push(name);
      if (genres.length >= 50) break;
    }
  }
  const studio = cleanHtmlText(firstMatch('<span class="header">(?:製作商|制作商)[:：]</span>([\\s\\S]*?)</p>', html)).slice(0, 200);
  const displayCode = shown.toUpperCase();
  const payloadSafe = parsePayload({
    provider: "javbus",
    url: base,
    fetched_at: ts,
  });
  return {
    code: parseCode(displayCode),
    title: title.slice(0, 300),
    actresses_json: JSON.stringify(actresses),
    genres_json: JSON.stringify(genres),
    studio,
    release_date: releaseDate,
    cover_url: cover,
    stills_json: JSON.stringify(stills),
    source_id: "javbus",
    payload_json: payloadSafe.json,
    expires_at: null,
    created_at: ts,
    updated_at: ts,
  };
}

// JAV 元数据只认 JavRanking；DMM / JavBus / JavDB 等不再参与元数据抓取，仅保留历史行兼容读取。
// JavPlayPro / 123AV / JavDay / Jable 只作为独立播放源，不充当主元数据。
const JAV_METADATA_SOURCE_IDS = ["javranking"] as const;
const JAV_PLAYBACK_SOURCE_IDS = ["javplaypro", "123av", "javday", "jable"] as const;
const JAV_ACTIVE_SOURCE_IDS = ["javranking", "javplaypro", "123av", "javday", "jable"] as const;
const JAV_ONLINE_SOURCE_IDS = [
  "javranking",
  "dmm",
  "javbus",
  "javdb",
  "javday",
  "jable",
  "javplaypro",
  "123av",
] as const;
type JavOnlineSource = (typeof JAV_ONLINE_SOURCE_IDS)[number];

const IPHONE_UA =
  "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1";

function isJavOnlineSource(value: string): value is JavOnlineSource {
  return (JAV_ACTIVE_SOURCE_IDS as readonly string[]).includes(value);
}

function isJavMetadataSource(source: JavOnlineSource): boolean {
  return (JAV_METADATA_SOURCE_IDS as readonly string[]).includes(source);
}

function isJavPlaybackSource(source: JavOnlineSource): boolean {
  return (JAV_PLAYBACK_SOURCE_IDS as readonly string[]).includes(source);
}

function javErrText(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

function javDedupeStrings(values: string[]): string[] {
  return Array.from(new Set(values.map((value) => value.trim()).filter(Boolean)));
}

function javFirstNonEmpty(values: string[]): string {
  for (const value of values) {
    if (value.trim()) return value.trim();
  }
  return "";
}

function javWorkRowFromFields(args: {
  code: string;
  title: string;
  actresses: string[];
  genres: string[];
  studio: string;
  release_date: string;
  cover_url: string;
  stills: string[];
  source_id: string;
  payload: Record<string, unknown>;
  ts: number;
}): JavWorkRow {
  const payloadSafe = parsePayload(args.payload);
  return {
    code: parseCode(args.code),
    title: args.title.replace(/\s+/g, " ").trim().slice(0, 300),
    actresses_json: JSON.stringify(javDedupeStrings(args.actresses).slice(0, 50)),
    genres_json: JSON.stringify(javDedupeStrings(args.genres).slice(0, 50)),
    studio: args.studio.trim().slice(0, 160),
    release_date: args.release_date.trim().slice(0, 40),
    cover_url: args.cover_url.trim().slice(0, 2000),
    stills_json: JSON.stringify(javDedupeStrings(args.stills).slice(0, 40)),
    source_id: args.source_id,
    payload_json: payloadSafe.json,
    expires_at: null,
    created_at: args.ts,
    updated_at: args.ts,
  };
}

function javRankingScopeLabel(scope: unknown): string {
  const value = Number(scope);
  if (value === 1) return "无码";
  if (value === 2) return "FC2";
  if (value === 3) return "欧美";
  return "有码";
}

function jsonLdMovieObject(html: string): Record<string, unknown> | null {
  const scripts: string[] = [];
  const scriptRe = /<script\b[^>]*type=["']application\/ld\+json["'][^>]*>([\s\S]*?)<\/script>/gi;
  let match: RegExpExecArray | null;
  while ((match = scriptRe.exec(html)) !== null) scripts.push(match[1]);
  const inspect = (value: unknown): Record<string, unknown> | null => {
    if (Array.isArray(value)) {
      for (const item of value) {
        const found = inspect(item);
        if (found) return found;
      }
      return null;
    }
    if (!isRecord(value)) return null;
    const types = Array.isArray(value["@type"]) ? value["@type"] : [value["@type"]];
    if (types.includes("Movie")) return value;
    const graph = value["@graph"];
    if (graph) return inspect(graph);
    return null;
  };
  for (const raw of scripts) {
    try {
      const found = inspect(JSON.parse(raw));
      if (found) return found;
    } catch {
      // ignore malformed JSON-LD blocks
    }
  }
  return null;
}

function schemaNames(value: unknown): string[] {
  const names: string[] = [];
  const visit = (node: unknown): void => {
    if (!node) return;
    if (typeof node === "string") {
      const clean = cleanHtmlText(node);
      if (clean) names.push(clean);
      return;
    }
    if (Array.isArray(node)) {
      node.forEach(visit);
      return;
    }
    if (isRecord(node)) {
      const name = node.name;
      if (typeof name === "string" && cleanHtmlText(name)) names.push(cleanHtmlText(name));
    }
  };
  visit(value);
  return Array.from(new Set(names));
}

async function findJavrankingIndexRow(code: string, env?: Bindings): Promise<Record<string, unknown> | null> {
  const cacheKey = `jav:jr-index:v1:${code}`;
  if (env?.LTX_CACHE) {
    try {
      const cached = await env.LTX_CACHE.get(cacheKey);
      if (cached) {
        const parsed: unknown = JSON.parse(cached);
        if (isRecord(parsed)) return parsed;
      }
    } catch { /* fall through to upstream index */ }
  }
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 40_000);
  try {
    const response = await fetch("https://javranking.cc/zh-hans/search-index.json", {
      headers: {
        "user-agent": BROWSER_UA,
        "accept": "application/json,text/plain,*/*",
        "referer": "https://javranking.cc/zh-hans/",
      },
      signal: controller.signal,
    });
    if (response.status < 200 || response.status >= 300) {
      throw new Error(`JAVRANKING_INDEX_HTTP_${response.status}`);
    }
    if (!response.body) throw new Error("JAVRANKING_INDEX_NO_BODY");
    const reader = response.body.getReader();
    const decoder = new TextDecoder();
    let columns = [
      "id", "code", "title", "score", "scope", "cover", "date", "sub", "rank",
      "actors", "ltx", "dl", "uhd", "maker", "directors",
    ];
    let started = false;
    let prefix = "";
    let depth = 0;
    let inString = false;
    let escaped = false;
    let item = "";
    let foundRow: unknown[] | null = null;
    let doneReading = false;
    while (!foundRow && !doneReading) {
      const chunk = await reader.read();
      if (chunk.done) break;
      let text = decoder.decode(chunk.value, { stream: true });
      if (!started) {
        prefix += text;
        const videosIdx = prefix.indexOf('"videos":[');
        if (videosIdx < 0) {
          if (prefix.length > 8000) throw new Error("JAVRANKING_INDEX_BAD_FORMAT");
          continue;
        }
        const colsMatch = /"cols":(\[[\s\S]*?\])/.exec(prefix.slice(0, videosIdx));
        if (colsMatch) {
          try {
            const parsedCols = JSON.parse(colsMatch[1]);
            if (Array.isArray(parsedCols) && parsedCols.length > 1) columns = parsedCols.map(String);
          } catch {
            // keep default columns
          }
        }
        text = prefix.slice(videosIdx + '"videos":['.length);
        prefix = "";
        started = true;
        depth = 1;
        inString = false;
        escaped = false;
        item = "";
      }
      for (let i = 0; i < text.length; i += 1) {
        const ch = text[i];
        if (depth === 1) {
          if (ch === "[") {
            depth = 2;
            item = "[";
            inString = false;
            escaped = false;
          } else if (ch === "]") {
            depth = 0;
            doneReading = true;
            break;
          }
          continue;
        }
        item += ch;
        if (inString) {
          if (escaped) escaped = false;
          else if (ch === "\\") escaped = true;
          else if (ch === "\"") inString = false;
          continue;
        }
        if (ch === "\"") {
          inString = true;
          continue;
        }
        if (ch === "[") {
          depth += 1;
          continue;
        }
        if (ch === "]") {
          depth -= 1;
          if (depth === 1) {
            try {
              const row = JSON.parse(item);
              if (Array.isArray(row) && row.length > 1 && sameJavCode(String(row[1] ?? ""), code)) {
                foundRow = row;
                break;
              }
            } catch {
              // ignore malformed row
            }
            item = "";
          }
        }
      }
    }
    try { await reader.cancel(); } catch { /* ignore */ }
    if (!foundRow) return null;
    const output: Record<string, unknown> = {};
    columns.forEach((column, index) => { output[column] = foundRow![index]; });
    if (env?.LTX_CACHE) {
      try {
        await env.LTX_CACHE.put(cacheKey, JSON.stringify(output), { expirationTtl: 30 * 86_400 });
      } catch { /* cache write failure is non-fatal */ }
    }
    return output;
  } finally {
    clearTimeout(timer);
  }
}

function extractJavRankingGenres(html: string): string[] {
  if (!html) return [];
  const output: string[] = [];
  const seen = new Set<string>();
  const add = (raw: string) => {
    const text = cleanHtmlText(decodeHtmlEntities(raw)).replace(/\s+/g, " ").trim();
    if (!text || text.length > 40) return;
    if (["有码", "无码", "FC2", "欧美", "無碼", "有碼"].includes(text)) return;
    if (seen.has(text)) return;
    seen.add(text);
    output.push(text);
  };
  const collectFromBlock = (block: string) => {
    const anchorRe = /<a\b([^>]*)>([\s\S]*?)<\/a>/gi;
    let match: RegExpExecArray | null;
    while ((match = anchorRe.exec(block)) !== null) {
      const attrs = match[1];
      const href = extractAttrValue(`<a ${attrs}>`, "href");
      if (href && !/scope=censored|scope=uncensored/i.test(href)) add(match[2]);
    }
  };
  for (const id of ["facts-categories", "video-mobile-categories"]) {
    const marker = new RegExp(`<div\\b[^>]*id=["']${id}["'][^>]*>([\\s\\S]*?)</div>`, "i");
    const match = marker.exec(html);
    if (match) collectFromBlock(match[1]);
  }
  if (output.length === 0) {
    const fallbackRe = /<a\b[^>]*class=["'][^"']*\bentity-link\b[^"']*["'][^>]*href=["'][^"']*[?&]cat=[^"']*["'][^>]*>([\s\S]*?)<\/a>/gi;
    let match: RegExpExecArray | null;
    while ((match = fallbackRe.exec(html)) !== null) add(match[1]);
  }
  return output.slice(0, 50);
}

/** 从 JavRanking 详情页「剧照」区提取 samples 图片，保留原始顺序并去重；支持相对地址与 HTML 实体。 */
function extractJavRankingStills(html: string): string[] {
  if (!html) return [];
  const output: string[] = [];
  const seen = new Set<string>();
  const add = (raw: string) => {
    let value = decodeHtmlEntities(raw).trim();
    if (!value || value.startsWith("data:") || value.includes("{") || value.includes("}")) return;
    value = value.replace(/&amp;/gi, "&");
    let absolute = "";
    try {
      absolute = new URL(value, "https://javranking.cc/zh-hans/").toString();
    } catch {
      return;
    }
    if (!/^https?:\/\//i.test(absolute)) return;
    let parsed: URL;
    try {
      parsed = new URL(absolute);
    } catch {
      return;
    }
    const isSample = /\/samples\//i.test(parsed.pathname) || /c\d*\.jdbstatic\.com$/i.test(parsed.hostname);
    const isImage = /\.(?:jpe?g|png|webp|gif|avif)(?:$|[?#])/i.test(absolute);
    if (!isSample && !isImage) return;
    if (!isImage && !/\.(?:jpe?g|png|webp|gif|avif)$/i.test(parsed.pathname)) return;
    if (seen.has(absolute)) return;
    seen.add(absolute);
    output.push(absolute);
  };
  const startMatch = /id=["']preview-gallery["']/i.exec(html);
  let scope = "";
  if (startMatch && startMatch.index !== undefined) {
    const tail = html.slice(startMatch.index, startMatch.index + 80_000);
    const sectionEnd = tail.search(/<\/section>/i);
    scope = sectionEnd >= 0 ? tail.slice(0, sectionEnd) : tail;
  } else {
    const fallbackStart = html.search(/class=["'][^"']*preview-gallery__grid[^"']*["']/i);
    if (fallbackStart >= 0) scope = html.slice(fallbackStart, fallbackStart + 40_000);
  }
  const collectTags = (source: string, fallbackGallery: boolean) => {
    const tagPattern = /<(?:a|img)\b[^>]*>/gi;
    let tagMatch: RegExpExecArray | null;
    const anchors: string[] = [];
    const images: string[] = [];
    while ((tagMatch = tagPattern.exec(source)) !== null) {
      const tag = tagMatch[0];
      const className = extractAttrValue(tag, "class");
      const isTrigger = /\bpreview-gallery__trigger\b/i.test(className);
      if (isTrigger || (fallbackGallery && /^a$/i.test((/^<(\w+)/.exec(tag)?.[1] ?? "")))) {
        const href = extractAttrValue(tag, "href");
        const psrc = extractAttrValue(tag, "data-pswp-src");
        if (href) anchors.push(href);
        if (psrc) anchors.push(psrc);
      }
      if (isTrigger || fallbackGallery) {
        const src = extractAttrValue(tag, "src") || extractAttrValue(tag, "data-src");
        if (src) images.push(src);
      }
    }
    for (const value of anchors) {
      add(value);
      if (output.length >= 20) return;
    }
    if (output.length === 0) {
      for (const value of images) {
        add(value);
        if (output.length >= 20) return;
      }
    }
  };
  if (scope) collectTags(scope, true);
  if (output.length === 0) {
    // 页面没有 #preview-gallery 容器时，仅接受带 preview-gallery__trigger 类名的显式剧照链接。
    collectTags(html, false);
  }
  return output.slice(0, 20);
}

type JavRankingReview = { id: string; author: string; rating: number | null; likes: number; content: string; date: string };

function normalizeJavRankingReview(raw: unknown): JavRankingReview | null {
  if (!isRecord(raw)) return null;
  const content = cleanHtmlText(String(raw.content ?? "")).replace(/\r\n/g, "\n").trim();
  if (!content) return null;
  const author = cleanHtmlText(String(raw.author ?? "")).trim() || "匿名用户";
  const rawId = String(raw.reviewId ?? raw.id ?? "").trim();
  const date = cleanHtmlText(String(raw.date ?? "")).trim();
  const id = rawId || `${author}-${date}-${content.slice(0, 24)}`;
  const ratingNumber = typeof raw.rating === "number" ? raw.rating : Number(raw.rating);
  const rating = Number.isFinite(ratingNumber) && ratingNumber > 0 ? Math.round(ratingNumber * 10) / 10 : null;
  const likesNumber = typeof raw.likeCount === "number" ? raw.likeCount : Number(raw.likeCount ?? raw.likes ?? 0);
  const likes = Number.isFinite(likesNumber) ? Math.max(0, Math.round(likesNumber)) : 0;
  return { id, author, rating, likes, content: content.slice(0, 4000), date };
}

/** 从 JavRanking 详情页提取源站评论：优先 static-reviews-json 全量 JSON，无脚本时回退前 10 条 review-item。 */
function extractJavRankingReviews(html: string): JavRankingReview[] {
  if (!html) return [];
  const scriptMatch = /<script\b[^>]*\bid=["']static-reviews-json["'][^>]*>([\s\S]*?)<\/script>/i.exec(html);
  if (scriptMatch) {
    try {
      const parsed = JSON.parse(scriptMatch[1]);
      if (Array.isArray(parsed)) {
        const output: JavRankingReview[] = [];
        const seen = new Set<string>();
        for (const raw of parsed) {
          const review = normalizeJavRankingReview(raw);
          if (!review || seen.has(review.id)) continue;
          seen.add(review.id);
          output.push(review);
          if (output.length >= 300) break;
        }
        return output;
      }
    } catch {
      // 脚本 JSON 异常时继续走 HTML 回退解析。
    }
  }
  const output: JavRankingReview[] = [];
  const seen = new Set<string>();
  const itemPattern = /<li\b[^>]*class=["'][^"']*\breview-item\b[^"']*["'][^>]*>([\s\S]*?)<\/li>/gi;
  let match: RegExpExecArray | null;
  while ((match = itemPattern.exec(html)) !== null) {
    const item = match[1];
    const contentMatch = /<p\b[^>]*class=["'][^"']*\breview-item__content\b[^"']*["'][^>]*>([\s\S]*?)<\/p>/i.exec(item);
    if (!contentMatch) continue;
    const authorMatch = /class=["'][^"']*\breview-author\b[^"']*["'][^>]*>([\s\S]*?)<\/span>/i.exec(item);
    const dateMatch = /<time\b[^>]*datetime=["']([^"']+)["']/i.exec(item);
    const ratingMatch = /class=["'][^"']*\breview-rating\b[^"']*["'][^>]*>([\s\S]*?)<\/span>/i.exec(item);
    const likesMatch = /class=["'][^"']*\bvote-count\b[^"']*["'][^>]*>([\s\S]*?)<\/span>/i.exec(item);
    const content = cleanHtmlText(contentMatch[1]).trim();
    if (!content) continue;
    const author = authorMatch ? cleanHtmlText(authorMatch[1]).trim() : "";
    const date = dateMatch ? cleanHtmlText(dateMatch[1]).trim() : "";
    const id = `${author}-${date}-${content.slice(0, 24)}`;
    if (seen.has(id)) continue;
    seen.add(id);
    const review = normalizeJavRankingReview({
      id,
      author,
      content,
      date,
      rating: ratingMatch ? ratingMatch[1] : null,
      likeCount: likesMatch ? likesMatch[1] : 0,
    });
    if (review) output.push(review);
    if (output.length >= 30) break;
  }
  return output;
}

type JavRankingMagnetEntry = { link: string; tags: string[] };

/** 从 JavRanking 详情页磁力资源区提取 magnet 与 ed2k，并保留每条链接旁的标签（如 LTX 去码 / 无码 / 无码破解）。 */
function extractJavRankingMagnetEntries(html: string): JavRankingMagnetEntry[] {
  if (!html) return [];
  const output: JavRankingMagnetEntry[] = [];
  const seen = new Set<string>();
  const cleanTag = (raw: string): string => cleanHtmlText(decodeHtmlEntities(raw)).replace(/\s+/g, " ").trim();
  const meaningfulTag = (tag: string): boolean => {
    if (!tag || tag.includes("{label}")) return false;
    const lower = tag.toLowerCase();
    if (lower === "ed2k" || lower === "magnet" || lower === "pikpak") return false;
    if (/^\d+(?:\.\d+)?\s*[gmkt]?b$/i.test(tag)) return false;
    return true;
  };
  const add = (raw: string, tags: string[]) => {
    let value = decodeHtmlEntities(raw).trim();
    while (value.endsWith(",") || value.endsWith(";") || value.endsWith(".")) value = value.slice(0, -1).trim();
    const cleanTags = Array.from(new Set(tags.map(cleanTag).filter(meaningfulTag)));
    let key = "";
    if (/^magnet:\?/i.test(value)) {
      const hashMatch = /urn:(?:btih|btmh):([A-Fa-f0-9]{40}|[A-Za-z2-7]{32}|[A-Fa-f0-9]{64})/i.exec(value);
      if (!hashMatch) return;
      key = "m:" + hashMatch[1].toLowerCase();
    } else if (/^ed2k:\/\/\|file\|/i.test(value)) {
      const ed2kMatch = /^ed2k:\/\/\|file\|[^|]+\|\d+\|([A-Fa-f0-9]{32})\|\/?/i.exec(value);
      if (!ed2kMatch) return;
      key = "e:" + ed2kMatch[1].toLowerCase();
    } else {
      return;
    }
    if (seen.has(key)) return;
    seen.add(key);
    output.push({ link: value, tags: cleanTags });
  };
  const collectLi = (scope: string): number => {
    const liPattern = /<li\b[^>]*class=["'][^"']*\bmagnet-item\b[^"']*["'][^>]*>([\s\S]*?)<\/li>/gi;
    let match: RegExpExecArray | null;
    let count = 0;
    while ((match = liPattern.exec(scope)) !== null) {
      const li = match[1];
      let raw = "";
      const copyMatch = /data-copy-magnet\s*=\s*["']([^"']+)["']/i.exec(li);
      const nameMatch = /<a\b[^>]*class=["'][^"']*\bmagnet-item__name\b[^"']*["'][^>]*href=["']([^"']+)["']/i.exec(li);
      const hrefMatch = /href\s*=\s*["']((?:magnet:\?|ed2k:\/\/)[^"']+)["']/i.exec(li);
      raw = copyMatch?.[1] || nameMatch?.[1] || hrefMatch?.[1] || "";
      if (!raw) continue;
      const tags: string[] = [];
      const tagPattern = /<span\b[^>]*class=["'][^"']*\bmagnet-tag\b[^"']*["'][^>]*>([\s\S]*?)<\/span>/gi;
      let tagMatch: RegExpExecArray | null;
      while ((tagMatch = tagPattern.exec(li)) !== null) tags.push(tagMatch[1]);
      add(raw, tags);
      count++;
      if (output.length >= 32) break;
    }
    return count;
  };
  const markers = ['id="panel-magnets"', "id='panel-magnets'", 'class="magnet-list', "class='magnet-list", 'data-tab-panel="magnets"'];
  let scoped = false;
  for (const marker of markers) {
    const index = html.indexOf(marker);
    if (index < 0) continue;
    scoped = true;
    const slice = html.slice(Math.max(0, index - 300), index + 80_000);
    const nextPanel = slice.search(/id=["']panel-(?:reviews|collections)["']/i);
    const scope = nextPanel > 200 ? slice.slice(0, nextPanel) : slice;
    const count = collectLi(scope);
    if (count === 0) {
      // 兼容旧结构：无 li.magnet-item 时只接受资源区内显式 mag/ed2k 链接属性。
      const patterns = [
        /data-copy-magnet\s*=\s*["']([^"']+)["']/gi,
        /href\s*=\s*["']((?:magnet:\?|ed2k:\/\/)[^"']+)["']/gi,
      ];
      for (const pattern of patterns) {
        let match: RegExpExecArray | null;
        while ((match = pattern.exec(scope)) !== null) {
          add(match[1], []);
          if (output.length >= 32) break;
        }
      }
    }
    if (output.length >= 32) break;
  }
  if (!scoped) {
    // 页面没有磁力区容器时，只接受显式声明为可复制磁力的属性，避免误抓评论区与脚本模板。
    const pattern = /data-copy-magnet\s*=\s*["']([^"']+)["']/gi;
    let match: RegExpExecArray | null;
    while ((match = pattern.exec(html)) !== null) {
      add(match[1], []);
      if (output.length >= 32) break;
    }
  }
  return output.slice(0, 32);
}

function javRankingPayloadNeedsMagnetRefresh(row: JavWorkSourceRow | null | undefined): boolean {
  if (!row) return true;
  const payload = parseJsonAny(row.payload_json);
  if (!payload || typeof payload !== "object" || Array.isArray(payload)) return true;
  const record = payload as Record<string, unknown>;
  const tags = record.magnet_tags;
  if (!tags || typeof tags !== "object" || Array.isArray(tags)) return true;
  // 旧缓存没有剧照/评论字段或上次详情抓取失败时，补抓一次 JavRanking 详情页。
  return record.stills_checked !== true || !Array.isArray(record.stills)
    || record.reviews_checked !== true || !Array.isArray(record.reviews);
}

async function fetchJavrankingJav(code: string, ts: number, env: Bindings): Promise<JavWorkRow | null> {
  const indexRow = await findJavrankingIndexRow(code, env);
  if (!indexRow) return null;
  const rawId = indexRow.id;
  const videoId = typeof rawId === "number" || typeof rawId === "string" ? String(rawId) : "";
  const detailUrl = videoId ? `https://javranking.cc/zh-hans/videos/${videoId}/` : "https://javranking.cc/zh-hans/";
  let detailHtml = "";
  let detailError = "";
  if (videoId) {
    try {
      detailHtml = await fetchHtmlWithChallengeFallback(env, detailUrl, "JAVRANKING");
    } catch (error) {
      detailError = javErrText(error);
    }
  }
  const movie = detailHtml ? jsonLdMovieObject(detailHtml) : null;
  const rawActors = Array.isArray(indexRow.actors) ? indexRow.actors : [];
  const allActors: string[] = [];
  const femaleActors: string[] = [];
  for (const entry of rawActors) {
    if (Array.isArray(entry)) {
      const name = cleanHtmlText(String(entry[1] ?? ""));
      if (!name) continue;
      allActors.push(name);
      if (Number(entry[2]) === 1) femaleActors.push(name);
    } else if (typeof entry === "string" && cleanHtmlText(entry)) {
      allActors.push(cleanHtmlText(entry));
      femaleActors.push(cleanHtmlText(entry));
    }
  }
  const indexCover = typeof indexRow.cover === "string" && /^https?:/i.test(indexRow.cover)
    ? indexRow.cover
    : (videoId ? `https://static.javranking.cc/video/cover/${videoId}.webp` : "");
  const detailImage = movie
    ? javFirstNonEmpty(schemaNames(movie.image).filter((item) => /^https?:/i.test(item))
      .concat(typeof movie.image === "string" && /^https?:/i.test(movie.image) ? [movie.image] : []))
    : "";
  const rating = movie && isRecord(movie.aggregateRating) ? movie.aggregateRating : null;
  const company = movie && isRecord(movie.productionCompany) ? movie.productionCompany : null;
  const videoObject = movie && isRecord(movie.video) ? movie.video : null;
  const movieActors = movie ? schemaNames(movie.actor) : [];
  const actresses = (femaleActors.length ? femaleActors : movieActors).slice(0, 50);
  const title = cleanHtmlText(String(movie?.name || indexRow.title || code)).replace(/\s+/g, " ").trim();
  const releaseDate = cleanHtmlText(String(movie?.datePublished || indexRow.date || ""));
  const magnetEntries = extractJavRankingMagnetEntries(detailHtml);
  const stills = extractJavRankingStills(detailHtml);
  const reviews = extractJavRankingReviews(detailHtml);
  const payload: Record<string, unknown> = {
    provider: "javranking",
    url: detailUrl,
    video_id: rawId ?? null,
    score: indexRow.score ?? null,
    rank: indexRow.rank ?? null,
    scope: javRankingScopeLabel(indexRow.scope),
    date: indexRow.date ?? "",
    rating_value: rating?.ratingValue ?? null,
    rating_count: rating?.ratingCount ?? null,
    duration: typeof movie?.duration === "string" ? movie.duration : "",
    directors: movie ? schemaNames(movie.director) : [],
    actors_all: javDedupeStrings(allActors),
    preview_video_url: typeof videoObject?.contentUrl === "string" ? videoObject.contentUrl : "",
    magnets: magnetEntries.map((entry) => entry.link),
    magnet_tags: Object.fromEntries(magnetEntries.map((entry) => [entry.link, entry.tags])),
    stills,
    stills_checked: Boolean(detailHtml),
    reviews,
    reviews_checked: Boolean(detailHtml),
    review_count: reviews.length,
    cover: { mode: indexRow.cover === 1 ? "id_webp" : "raw", url: indexCover },
    fetched_at: ts,
  };
  if (detailError) payload.detail_error = detailError;
  return javWorkRowFromFields({
    code: String(movie?.alternateName || indexRow.code || code),
    title: title || code,
    actresses,
    genres: extractJavRankingGenres(detailHtml),
    studio: company && typeof company.name === "string" ? cleanHtmlText(company.name) : "",
    release_date: releaseDate,
    cover_url: detailImage || indexCover,
    stills,
    source_id: "javranking",
    payload,
    ts,
  });
}

async function fetchJavplayproJav(code: string, ts: number, _env: Bindings): Promise<JavWorkRow | null> {
  const normalized = code.trim().toUpperCase().replace(/[^A-Z0-9-]/g, "").toLowerCase();
  if (!normalized) return null;
  const url = `https://javplaypro.cc/api/v1/play/${encodeURIComponent(normalized)}`;
  const response = await fetchText(url, {
    timeoutMs: 18_000,
    headers: {
      "accept": "application/json",
      "referer": "https://javplaypro.cc/",
      "origin": "https://javplaypro.cc",
      "user-agent": BROWSER_UA,
    },
  });
  if (response.status === 404) return null;
  if (response.status < 200 || response.status >= 300) {
    throw new Error(`JAVPLAYPRO_HTTP_${response.status}`);
  }
  const parsed = parseJsonAny(response.text);
  if (!isRecord(parsed)) return null;
  const status = String(parsed.status || "");
  if (Number(parsed.code) === 404 || status === "not_found" || status === "pending") return null;
  const asset = isRecord(parsed.asset) ? parsed.asset : null;
  const video = isRecord(parsed.video) ? parsed.video : null;
  const playUrl = asset && typeof asset.url === "string" ? absoluteUrl(asset.url, "https://javplaypro.cc/") : "";
  if (!playUrl) return null;
  const videoCode = String(video?.code || code);
  const coverUrl = video && typeof video.cover_url === "string"
    ? absoluteUrl(video.cover_url, "https://javplaypro.cc/")
    : "";
  const title = cleanHtmlText(String(video?.title || videoCode));
  const payload: Record<string, unknown> = {
    provider: "javplaypro",
    input_code: code,
    normalized_code: normalized,
    mode: parsed.mode ?? null,
    asset,
    video,
    play_url: playUrl,
    playback: {
      provider: "javplaypro",
      url: playUrl,
      kind: "jplp",
      container: "jplp",
      quality: "未知",
      headers: {
        "Referer": "https://javplaypro.cc/",
        "Origin": "https://javplaypro.cc",
      },
    },
    fetched_at: ts,
  };
  return javWorkRowFromFields({
    code: videoCode,
    title: title || videoCode,
    actresses: [],
    genres: [],
    studio: "",
    release_date: typeof video?.release_date === "string" ? cleanHtmlText(video.release_date) : "",
    cover_url: coverUrl,
    stills: [],
    source_id: "javplaypro",
    payload,
    ts,
  });
}

function canonicalCodeKey(value: string): string {
  return value.toUpperCase().replace(/[^A-Z0-9]/g, "");
}

function find123avSearchCard(html: string, code: string): { slug: string; title: string; cover: string; duration: string } | null {
  const displayCode = parseCode(code);
  const codeKey = canonicalCodeKey(displayCode);
  const candidates: { slug: string; title: string; cover: string; duration: string; score: number }[] = [];
  const patterns = [
    /<a\b[^>]*href="([^"]*\/cn\/v\/[^"]+)"[^>]*class="[^"]*card__link[^"]*"[^>]*>([\s\S]*?)<\/a>/gi,
    /<a\b[^>]*class="[^"]*card__link[^"]*"[^>]*href="([^"]*\/cn\/v\/[^"]+)"[^>]*>([\s\S]*?)<\/a>/gi,
  ];
  for (const pattern of patterns) {
    let match: RegExpExecArray | null;
    while ((match = pattern.exec(html)) !== null) {
      if (match.index === undefined) continue;
      const href = match[1];
      const slugMatch = /\/cn\/v\/([^/?#]+)/.exec(href);
      if (!slugMatch) continue;
      let slug: string;
      try {
        slug = decodeURIComponent(slugMatch[1]);
      } catch {
        // 单个外部坏链接不应中断整页搜索；跳过它并继续处理后续有效卡片。
        continue;
      }
      const title = cleanHtmlText(match[2]);
      const windowText = html.slice(Math.max(0, match.index - 2200), match.index + 1200);
      const coverMatch = /<img\b[^>]*(?:class="[^"]*card__img[^"]*"[^>]*src="([^"]+)"|src="([^"]+)"[^>]*class="[^"]*card__img[^"]*")/i.exec(windowText);
      const coverRaw = coverMatch ? (coverMatch[1] || coverMatch[2] || "") : "";
      const durMatch = /class="[^"]*card__dur[^"]*"[^>]*>([^<]+)</i.exec(windowText);
      const slugKey = canonicalCodeKey(slug);
      const titleKey = canonicalCodeKey(title);
      let score = 0;
      if (slugKey === codeKey) score = 100;
      else if (slugKey.startsWith(codeKey)) score = 70;
      else if (titleKey.startsWith(codeKey)) score = 60;
      else if (titleKey.includes(codeKey)) score = 45;
      else if (slugKey.includes(codeKey)) score = 20;
      if (score > 0) {
        candidates.push({
          slug,
          title,
          cover: coverRaw ? absoluteUrl(coverRaw, "https://123av.com/cn/") : "",
          duration: durMatch ? cleanHtmlText(durMatch[1]) : "",
          score,
        });
      }
    }
  }
  if (!candidates.length) return null;
  candidates.sort((a, b) => b.score - a.score);
  const best = candidates[0];
  return { slug: best.slug, title: best.title, cover: best.cover, duration: best.duration };
}

function parse123avEpisodes(html: string): string[] {
  const urls: string[] = [];
  const literalMatch = /JSON\.parse\('([\s\S]*?)'\s*[,)]/i.exec(html);
  if (literalMatch) {
    const raw = literalMatch[1]
      .replace(/&amp;/g, "&")
      .replace(/\\u0022/gi, "\"")
      .replace(/\\u0026/gi, "&");
    try {
      const parsed = JSON.parse(raw);
      if (Array.isArray(parsed)) {
        for (const item of parsed) {
          if (!isRecord(item) || typeof item.url !== "string") continue;
          const cleanUrl = item.url.replace(/\\\//g, "/");
          const url = absoluteUrl(cleanUrl, "https://123av.com/cn/");
          if (url) urls.push(url);
        }
      }
    } catch {
      // fall through to regex fallback
    }
  }
  if (!urls.length) {
    const fallbackRe = /https?:\/\/[^"'\s<>\\]+\/e\/[A-Za-z0-9_-]+(?:\?[^"'\s<>\\]*)?/gi;
    let match: RegExpExecArray | null;
    while ((match = fallbackRe.exec(html)) !== null) {
      const url = match[0].replace(/\\\//g, "/").replace(/&amp;/g, "&");
      if (url) urls.push(url);
    }
  }
  return Array.from(new Set(urls));
}

function streamEndpoint123av(embedUrl: string): string {
  const parsed = new URL(embedUrl);
  const parts = parsed.pathname.split("/").filter(Boolean);
  let hash = parts[parts.length - 1] || "";
  if (hash === "e") hash = parts[parts.length - 2] || "";
  const params = new URLSearchParams(parsed.search);
  params.delete("id");
  params.set("id", hash);
  return `${parsed.origin}/stream?${params.toString()}`;
}

function parseJsonLoose(raw: string): unknown {
  let text = raw.trim();
  const pre = firstMatch("<pre[^>]*>([\\s\\S]*?)</pre>", text);
  if (pre) text = decodeHtmlEntities(pre).trim();
  const start = text.indexOf("{");
  const end = text.lastIndexOf("}");
  if (start >= 0 && end > start) text = text.slice(start, end + 1);
  try {
    return JSON.parse(text);
  } catch {
    return null;
  }
}

function parseHlsVariants(playlist: string, baseUrl: string): { url: string; quality: string; resolution: string; bandwidth: number | null }[] {
  const lines = playlist.split(/\r?\n/).map((line) => line.trim());
  const variants: { url: string; quality: string; resolution: string; bandwidth: number | null }[] = [];
  for (let i = 0; i < lines.length; i += 1) {
    const line = lines[i];
    if (!line.startsWith("#EXT-X-STREAM-INF:")) continue;
    const attrs = line.slice("#EXT-X-STREAM-INF:".length);
    const resolutionMatch = /(?:^|,)RESOLUTION=([^,]+)/i.exec(attrs);
    const bandwidthMatch = /(?:^|,)BANDWIDTH=(\d+)/i.exec(attrs);
    const resolution = resolutionMatch ? resolutionMatch[1].trim() : "";
    const bandwidth = bandwidthMatch ? Number(bandwidthMatch[1]) : null;
    let url = "";
    for (let j = i + 1; j < lines.length; j += 1) {
      if (!lines[j]) continue;
      if (!lines[j].startsWith("#")) {
        url = absoluteUrl(lines[j], baseUrl);
        break;
      }
    }
    if (!url) continue;
    const height = /^\d+x(\d+)$/i.exec(resolution)?.[1] || "";
    const quality = height ? `${height}P` : (bandwidth ? `${Math.round(bandwidth / 1000)}kbps` : "自动");
    variants.push({ url, quality, resolution, bandwidth });
  }
  variants.sort((a, b) => {
    const heightA = Number(/^\d+x(\d+)$/i.exec(a.resolution)?.[1] || 0);
    const heightB = Number(/^\d+x(\d+)$/i.exec(b.resolution)?.[1] || 0);
    if (heightA !== heightB) return heightB - heightA;
    return (b.bandwidth || 0) - (a.bandwidth || 0);
  });
  return variants;
}

type Av123Fc2Card = {
  code: string;
  slug: string;
  title: string;
  detail_url: string;
  cover_url: string;
  duration: string;
};

function parse123avFc2List(html: string, origin: string): { items: Av123Fc2Card[]; max_page: number } {
  const blocks = html.split(/<div\s+class=["']card["'][^>]*>/i).slice(1);
  const items: Av123Fc2Card[] = [];
  const seen = new Set<string>();
  for (const block of blocks) {
    const hrefRaw = firstMatch('<a[^>]*class=["\']card__cover["\'][^>]*href=["\']([^"\']+)["\']', block)
      || firstMatch('<a[^>]*href=["\']([^"\']*/cn/v/[^"\']+)["\'][^>]*class=["\']card__cover["\']', block);
    const slug = hrefRaw.replace(/\\\//g, "/").split("/cn/v/").pop()?.split(/[?#]/)[0]?.trim() ?? "";
    if (!slug || !slug.startsWith("fc2-")) continue;
    if (seen.has(slug)) continue;
    seen.add(slug);
    const titleMarkup = firstMatch('<a[^>]*class=["\']card__link["\'][^>]*>([\\s\\S]*?)</a>', block)
      || firstMatch('<h3[^>]*class=["\']card__title["\'][^>]*>([\\s\\S]*?)</h3>', block);
    const rawTitle = cleanHtmlText(titleMarkup);
    const numeric = firstMatch('fc2[-_ ]?(?:ppv[-_ ]?)?(\\d{5,9})', slug, "i")
      || firstMatch('FC2[-_ ]?(?:PPV[-_ ]?)?(\\d{5,9})', rawTitle, "i");
    const code = parseCode(numeric ? `FC2-PPV-${numeric}` : (slug.replace(/[^a-z0-9]+/gi, "-").toUpperCase() || "FC2"));
    const title = stripLeadingJavCode(code, rawTitle) || rawTitle || code;
    const coverRaw = firstMatch('<img[^>]*class=["\']card__img["\'][^>]*src=["\']([^"\']+)["\']', block)
      || firstMatch('<img[^>]*src=["\']([^"\']+)["\'][^>]*class=["\']card__img["\']', block);
    const cover = absoluteUrl(decodeHtmlEntities(coverRaw.replace(/\\\//g, "/")), "https://123av.com/cn/");
    const duration = cleanHtmlText(firstMatch('<span[^>]*class=["\']card__dur["\'][^>]*>([\\s\\S]*?)</span>', block));
    items.push({
      code,
      slug,
      title,
      detail_url: `https://123av.com/cn/v/${encodeURIComponent(slug)}`,
      cover_url: coverProxyUrl(cover, origin),
      duration,
    });
  }
  let maxPage = 0;
  const pageRe = /[?&]page=(\d+)/g;
  let match: RegExpExecArray | null;
  while ((match = pageRe.exec(html)) !== null) {
    const value = Number(match[1]);
    if (Number.isFinite(value) && value > maxPage) maxPage = value;
  }
  return { items, max_page: maxPage };
}

type Av123Fc2PagePayload = {
  ok: true;
  page: number;
  max_page: number;
  has_more: boolean;
  items: Av123Fc2Card[];
  synced_at?: number;
  stale?: boolean;
};
type Av123Fc2CachedEntry = { at: number; payload: Av123Fc2PagePayload };
type Av123Fc2Meta = { max_page: number; updated_at: number };
type Av123Fc2SyncState = { next_page: number; max_page: number; updated_at: number; last_error?: string };

const av123Fc2ListCache = new Map<number, Av123Fc2CachedEntry>();
const av123Fc2PageInflight = new Map<number, Promise<{ payload: Av123Fc2PagePayload; source: "memory" | "kv" | "stale" | "upstream" }>>();
const av123ResolveCache = new Map<string, { at: number; payload: Record<string, unknown> }>();
const av123ResolveInflight = new Map<string, Promise<Record<string, unknown>>>();
const AV123_FC2_PAGE_KV_PREFIX = "av123:fc2:page:v3:";
const AV123_FC2_META_KV_KEY = "av123:fc2:meta:v3";
const AV123_FC2_SYNC_KV_KEY = "av123:fc2:sync:v3";
const AV123_RESOLVE_KV_PREFIX = "av123:resolve:v3:";
const AV123_FC2_PAGE_TTL_SECONDS = 7 * 86_400;
const AV123_RESOLVE_TTL_SECONDS = 6 * 3_600;
const AV123_FC2_HEAD_FRESH_MS = 10 * 60 * 1000;
const AV123_FC2_PAGE_FRESH_MS = 30 * 60 * 1000;

async function av123KvGetJson<T>(env: Bindings, key: string): Promise<T | null> {
  if (!env.LTX_CACHE) return null;
  try {
    const raw = await env.LTX_CACHE.get(key);
    if (!raw) return null;
    return JSON.parse(raw) as T;
  } catch {
    return null;
  }
}

async function av123KvPutJson(env: Bindings, key: string, value: unknown, ttlSeconds: number): Promise<void> {
  if (!env.LTX_CACHE) return;
  try {
    await env.LTX_CACHE.put(key, JSON.stringify(value), { expirationTtl: ttlSeconds });
  } catch {
    // KV 写入失败时仅使用进程内缓存，不阻断列表/解析响应。
  }
}

function av123Fc2FreshWindowMs(page: number): number {
  return page <= 4 ? AV123_FC2_HEAD_FRESH_MS : AV123_FC2_PAGE_FRESH_MS;
}

function normalizeAv123Fc2Payload(payload: Av123Fc2PagePayload, origin: string): Av123Fc2PagePayload {
  if (!origin) return payload;
  return {
    ...payload,
    items: payload.items.map((item) => {
      const cover = item.cover_url || "";
      if (!cover.includes("/api/cover?") && !cover.includes("/api/image?")) return item;
      try {
        const url = new URL(cover);
        const raw = url.searchParams.get("url") || "";
        if (!raw || url.origin === origin) return item;
        const fallback = url.searchParams.get("fallback") || "";
        let next = `${origin}/api/cover?url=${encodeURIComponent(raw)}&v=2`;
        if (fallback) next += `&fallback=${encodeURIComponent(fallback)}`;
        return { ...item, cover_url: next };
      } catch {
        return item;
      }
    }),
  };
}

async function load123avFc2Html(
  env: Bindings,
  url: string,
  priority: "interactive" | "background" = "interactive",
  allowBrowser = true,
): Promise<string> {
  try {
    const response = await fetchText(url, {
      timeoutMs: 8_000,
      headers: { ...JAV_SOURCE_HEADERS, referer: "https://123av.com/cn/" },
    });
    if (response.status >= 200 && response.status < 300
      && !looksLikeChallengeResponse(response.status, response.headers, response.text)
      && /card__link/i.test(response.text)) {
      return response.text;
    }
  } catch {
    // 直连失败、机房出口 404 伪装页或挑战页统一进入云端浏览器渲染（自动过门）。
  }
  if (!allowBrowser) return "";
  try {
    const rendered = await browserRenderHtmlAv123(env, url, 35_000, priority);
    if (rendered && /card__link/i.test(rendered)) return rendered;
  } catch (error) {
    console.warn(`[av123] fc2 browser render failed url=${url.slice(0, 140)} err=${javErrText(error).slice(0, 180)}`);
  }
  return "";
}

async function loadAv123Fc2Page(
  env: Bindings,
  page: number,
  origin: string,
  opts: {
    allowNetwork?: boolean;
    allowBrowser?: boolean;
    forceNetwork?: boolean;
    priority?: "interactive" | "background";
    maxAgeMs?: number;
  } = {},
): Promise<{ payload: Av123Fc2PagePayload; source: "memory" | "kv" | "stale" | "upstream" }> {
  const freshWindow = opts.maxAgeMs ?? av123Fc2FreshWindowMs(page);
  if (!opts.forceNetwork) {
    const memoryEntry = av123Fc2ListCache.get(page);
    if (memoryEntry && now() - memoryEntry.at < freshWindow) {
      return { payload: normalizeAv123Fc2Payload(memoryEntry.payload, origin), source: "memory" };
    }
  }
  const kvEntry = await av123KvGetJson<Av123Fc2CachedEntry>(env, `${AV123_FC2_PAGE_KV_PREFIX}${page}`);
  if (kvEntry?.payload && Array.isArray(kvEntry.payload.items) && !opts.forceNetwork && now() - kvEntry.at < freshWindow) {
    av123Fc2ListCache.set(page, kvEntry);
    return { payload: normalizeAv123Fc2Payload(kvEntry.payload, origin), source: "kv" };
  }
  if (opts.allowNetwork === false) {
    if (kvEntry?.payload && Array.isArray(kvEntry.payload.items)) {
      return { payload: normalizeAv123Fc2Payload({ ...kvEntry.payload, stale: true }, origin), source: "stale" };
    }
    throw new HttpError(502, "AV123_FC2_UNAVAILABLE: 123AV FC2 列表缓存未命中");
  }
  if (!opts.forceNetwork) {
    const running = av123Fc2PageInflight.get(page);
    if (running) {
      const shared = await running;
      return { payload: normalizeAv123Fc2Payload(shared.payload, origin), source: shared.source };
    }
  }
  const task = (async (): Promise<{ payload: Av123Fc2PagePayload; source: "memory" | "kv" | "stale" | "upstream" }> => {
    try {
      const url = `https://123av.com/cn/makers/fc2?page=${page}`;
      const html = await load123avFc2Html(env, url, opts.priority ?? "interactive", opts.allowBrowser !== false);
      if (!html) throw new Error("AV123_FC2_UNAVAILABLE: 123AV FC2 列表直连与自动过门均未返回内容");
      const parsed = parse123avFc2List(html, origin);
      if (!parsed.items.length) throw new Error("AV123_FC2_EMPTY: 123AV FC2 列表未解析到作品卡片");
      const meta = await av123KvGetJson<Av123Fc2Meta>(env, AV123_FC2_META_KV_KEY);
      const maxPage = Math.max(parsed.max_page || 0, meta?.max_page || 0, page);
      const hasMore = (parsed.max_page || meta?.max_page || 0) > 0 ? page < maxPage : parsed.items.length >= 10;
      const payload: Av123Fc2PagePayload = {
        ok: true,
        page,
        max_page: maxPage,
        has_more: hasMore,
        items: parsed.items,
        synced_at: now(),
      };
      const entry: Av123Fc2CachedEntry = { at: now(), payload };
      av123Fc2ListCache.set(page, entry);
      await av123KvPutJson(env, `${AV123_FC2_PAGE_KV_PREFIX}${page}`, entry, AV123_FC2_PAGE_TTL_SECONDS);
      if (parsed.max_page > (meta?.max_page || 0)) {
        await av123KvPutJson(env, AV123_FC2_META_KV_KEY, { max_page: parsed.max_page, updated_at: now() }, 30 * 86_400);
      }
      return { payload, source: "upstream" };
    } catch (error) {
      if (kvEntry?.payload && Array.isArray(kvEntry.payload.items)) {
        console.warn(`[av123] fc2 page=${page} upstream failed, serving stale: ${javErrText(error).slice(0, 180)}`);
        return { payload: { ...kvEntry.payload, stale: true }, source: "stale" };
      }
      throw error instanceof HttpError ? error : new HttpError(502, javErrText(error).slice(0, 240));
    }
  })();
  if (!opts.forceNetwork) {
    av123Fc2PageInflight.set(page, task);
    task.finally(() => {
      if (av123Fc2PageInflight.get(page) === task) av123Fc2PageInflight.delete(page);
    }).catch(() => undefined);
  }
  const result = await task;
  return { payload: normalizeAv123Fc2Payload(result.payload, origin), source: result.source };
}

async function syncAv123Fc2Pages(
  env: Bindings,
  opts: { pages: number; startPage?: number; allowBrowser: boolean; origin: string; refreshHead?: boolean },
): Promise<Record<string, unknown>> {
  const budget = Math.min(Math.max(Math.floor(opts.pages || 0), 1), 30);
  const state = (await av123KvGetJson<Av123Fc2SyncState>(env, AV123_FC2_SYNC_KV_KEY))
    ?? { next_page: 1, max_page: 0, updated_at: 0 };
  const meta = await av123KvGetJson<Av123Fc2Meta>(env, AV123_FC2_META_KV_KEY);
  let maxPage = Math.max(state.max_page || 0, meta?.max_page || 0);
  const targets: { page: number; force: boolean }[] = [];
  let cursor = Math.max(1, Math.floor(opts.startPage ?? state.next_page ?? 1));
  if (opts.startPage === undefined && opts.refreshHead !== false) {
    targets.push({ page: 1, force: true });
    cursor = Math.max(2, cursor);
  }
  while (targets.length < budget) {
    if (maxPage > 0 && cursor > maxPage) cursor = 1;
    if (!targets.some((item) => item.page === cursor)) targets.push({ page: cursor, force: false });
    cursor += 1;
  }
  let succeeded = 0;
  let failed = 0;
  let cached = 0;
  let stale = 0;
  let itemCount = 0;
  let lastError = "";
  let consecutiveFailures = 0;
  for (const target of targets) {
    if (target.page > 5000) break;
    if (!target.force && opts.startPage === undefined) {
      const existing = await av123KvGetJson<Av123Fc2CachedEntry>(env, `${AV123_FC2_PAGE_KV_PREFIX}${target.page}`);
      if (existing?.payload && Array.isArray(existing.payload.items) && now() - existing.at < AV123_FC2_PAGE_FRESH_MS) {
        cached += 1;
        itemCount += existing.payload.items.length;
        cursor = target.page + 1;
        if (maxPage > 0 && cursor > maxPage) cursor = 1;
        continue;
      }
    }
    try {
      const result = await loadAv123Fc2Page(env, target.page, opts.origin, {
        forceNetwork: target.force,
        allowBrowser: opts.allowBrowser,
        priority: "background",
        maxAgeMs: target.force ? 0 : undefined,
      });
      if (result.source === "stale") stale += 1;
      else succeeded += 1;
      itemCount += result.payload.items.length;
      if (result.payload.max_page > maxPage) maxPage = result.payload.max_page;
      consecutiveFailures = 0;
    } catch (error) {
      failed += 1;
      lastError = javErrText(error).slice(0, 180);
      consecutiveFailures += 1;
    }
    cursor = target.page + 1;
    if (maxPage > 0 && cursor > maxPage) cursor = 1;
    if (consecutiveFailures >= 2) break;
    await av123Sleep(250);
  }
  if (maxPage > 0) cursor = Math.min(cursor, maxPage);
  const nextState: Av123Fc2SyncState = {
    next_page: cursor,
    max_page: maxPage,
    updated_at: now(),
    ...(lastError ? { last_error: lastError } : {}),
  };
  await av123KvPutJson(env, AV123_FC2_SYNC_KV_KEY, nextState, 30 * 86_400);
  if (maxPage > 0 && maxPage !== meta?.max_page) {
    await av123KvPutJson(env, AV123_FC2_META_KV_KEY, { max_page: maxPage, updated_at: now() }, 30 * 86_400);
  }
  return {
    processed: succeeded + failed + stale,
    succeeded,
    failed,
    cached,
    stale,
    items: itemCount,
    next_page: cursor,
    max_page: maxPage,
    last_error: lastError || undefined,
  };
}

async function fetch123avJav(code: string, ts: number, env: Bindings): Promise<JavWorkRow | null> {
  const displayCode = parseCode(code);
  const searchUrl = `https://123av.com/cn/search?keyword=${encodeURIComponent(displayCode)}`;
  const slugGuess = displayCode.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "");
  let card: { slug: string; title: string; cover: string; duration: string } | null = null;
  let detailUrl = "";
  let detailHtml = "";
  const directHtml = async (url: string, referer: string): Promise<{ html: string; status: number; blocked: boolean }> => {
    try {
      const response = await fetchText(url, {
        timeoutMs: 3_500,
        headers: { ...JAV_SOURCE_HEADERS, referer },
      });
      if (response.status >= 200 && response.status < 300
        && !looksLikeChallengeResponse(response.status, response.headers, response.text)) {
        return { html: response.text, status: response.status, blocked: false };
      }
      // 123AV 对机房出口会返回 openresty 404 伪装页，需要浏览器渲染拿真实页面。
      return {
        html: "",
        status: response.status,
        blocked: response.status === 404 || looksLikeChallengeResponse(response.status, response.headers, response.text),
      };
    } catch {
      return { html: "", status: 0, blocked: true };
    }
  };
  const loadDetail = async (url: string, referer: string): Promise<string> => {
    const direct = await directHtml(url, referer);
    if (direct.html && parse123avEpisodes(direct.html).length > 0) return direct.html;
    return "";
  };
  let browserStreamRaw = "";
  // 123AV 对 Cloudflare 机房出口固定返回 openresty 404 伪装页；有 BROWSER 绑定时直接走浏览器，
  // 避免每次解析先耗掉 2 次 3.5 秒直连超时（无浏览器绑定时仍保留直连探测）。
  const preferBrowser = Boolean(env.BROWSER);
  if (!preferBrowser && slugGuess) {
    const guessUrl = `https://123av.com/cn/v/${encodeURIComponent(slugGuess)}`;
    const guessed = await loadDetail(guessUrl, "https://123av.com/cn/");
    if (guessed) {
      detailUrl = guessUrl;
      detailHtml = guessed;
    }
  }
  if (!preferBrowser && !detailHtml) {
    const directSearch = await directHtml(searchUrl, "https://123av.com/cn/");
    const searchHtml = directSearch.html;
    if (searchHtml && searchHtml.includes("card__link")) {
      card = find123avSearchCard(searchHtml, displayCode);
    }
    if (card) {
      detailUrl = `https://123av.com/cn/v/${encodeURIComponent(card.slug)}`;
      detailHtml = await loadDetail(detailUrl, searchUrl);
    }
  }
  if (!detailHtml) {
    try {
      const viaBrowser = await av123BrowserResolve(env, displayCode, slugGuess);
      if (viaBrowser.detailHtml) {
        detailHtml = viaBrowser.detailHtml;
        detailUrl = viaBrowser.detailUrl;
        card = viaBrowser.card ?? card;
        browserStreamRaw = viaBrowser.streamRaw;
      }
    } catch (error) {
      console.warn(`[av123] binding resolve failed code=${displayCode} err=${javErrText(error).slice(0, 180)}`);
    }
  }
  if (!detailHtml) {
    try {
      const viaRest = await av123ResolveViaRestRender(env, displayCode, slugGuess);
      if (viaRest.detailHtml) {
        detailHtml = viaRest.detailHtml;
        detailUrl = viaRest.detailUrl;
        card = viaRest.card ?? card;
      }
    } catch (error) {
      console.warn(`[av123] rest resolve failed code=${displayCode} err=${javErrText(error).slice(0, 180)}`);
    }
  }
  if (!detailHtml) return null;
  const episodes = parse123avEpisodes(detailHtml);
  const h1 = cleanHtmlText(firstMatch("<h1[^>]*>([\\s\\S]*?)</h1>", detailHtml));
  const ogTitle = cleanHtmlText(firstMatch("<meta[^>]*property=\"og:title\"[^>]*content=\"([^\"]*)\"", detailHtml));
  const rawTitle = h1 || ogTitle || card?.title || displayCode;
  const stripped = stripLeadingJavCode(displayCode, rawTitle);
  const title = stripped.replace(/^[\s—–·:：/|_-]+/, "").trim();
  const bgCover = firstMatch("background-image\\s*:\\s*url\\(['\"]?([^'\")]+)['\"]?\\)", detailHtml);
  const ogImage = firstMatch("<meta[^>]*property=\"og:image\"[^>]*content=\"([^\"]*)\"", detailHtml);
  const posterMatch = /poster=([^&"'<>\s]+)/i.exec(detailHtml);
  let posterCover = "";
  if (posterMatch) {
    try {
      posterCover = decodeURIComponent(posterMatch[1].replace(/\\\//g, "/").replace(/&amp;/g, "&"));
    } catch {
      posterCover = "";
    }
  }
  const icdnCoverMatch = /https:\\?\/\\?\/icdn\.123av\.me\\?\/[^"'<>\s]+?cover\.jpg[^"'<>\s]*/i.exec(detailHtml);
  const icdnCover = icdnCoverMatch ? icdnCoverMatch[0].replace(/\\\//g, "/") : "";
  const ogIsLogo = /logo-square\.png/i.test(ogImage);
  const coverUrl = card?.cover
    || (bgCover ? absoluteUrl(decodeHtmlEntities(bgCover), detailUrl) : "")
    || (posterCover ? absoluteUrl(decodeHtmlEntities(posterCover), detailUrl) : "")
    || (icdnCover ? absoluteUrl(decodeHtmlEntities(icdnCover), detailUrl) : "")
    || (ogImage && !ogIsLogo ? absoluteUrl(decodeHtmlEntities(ogImage), detailUrl) : "");
  const episodeUrl = episodes[0] || "";
  const payload: Record<string, unknown> = {
    provider: "123av",
    slug: card?.slug || slugGuess || "",
    url: detailUrl,
    search_url: card ? searchUrl : "",
    episodes_count: episodes.length,
    embed_url: episodeUrl,
    fetched_at: ts,
  };
  if (!episodeUrl) throw new Error("123AV_NO_EPISODE");
  const embedOrigin = new URL(episodeUrl).origin;
  const streamEndpoint = streamEndpoint123av(episodeUrl);
  payload.stream_endpoint = streamEndpoint;
  const streamHeaders = {
    "user-agent": IPHONE_UA,
    "referer": embedOrigin + "/",
    "origin": embedOrigin,
    "accept": "application/json,text/plain,*/*",
  };
  let streamRaw = browserStreamRaw;
  let streamBlocked = false;
  if (!streamRaw) try {
    const direct = await fetchText(streamEndpoint, { timeoutMs: 18_000, headers: streamHeaders });
    if (direct.status >= 200 && direct.status < 300 && !looksLikeChallengeResponse(direct.status, direct.headers, direct.text)) {
      streamRaw = direct.text;
    } else {
      streamBlocked = true;
    }
  } catch {
    streamBlocked = true;
  }
  if (!streamRaw && streamBlocked) {
    try {
      streamRaw = await browserRenderHtmlAv123(env, streamEndpoint, 35_000);
    } catch {
      streamRaw = "";
    }
    if (!streamRaw) {
      try {
        streamRaw = await browserFetchJsonAv123(env, episodeUrl, streamEndpoint, streamHeaders, 35_000);
      } catch (error) {
        console.warn(`[av123] stream browser fetch failed code=${displayCode} err=${javErrText(error).slice(0, 180)}`);
        streamRaw = "";
      }
    }
  }
  const streamPayload = parseJsonLoose(streamRaw);
  if (!isRecord(streamPayload)) throw new Error("123AV_STREAM_INVALID");
  const media = isRecord(streamPayload.media) ? streamPayload.media : streamPayload;
  const rawPlaylistUrl = typeof media.stream === "string" ? media.stream : "";
  if (!rawPlaylistUrl) throw new Error("123AV_STREAM_MISSING");
  const playlistUrl = absoluteUrl(rawPlaylistUrl, streamEndpoint);
  payload.playlist_url = playlistUrl;
  const playlistHeaders = {
    "user-agent": IPHONE_UA,
    "referer": embedOrigin + "/",
    "origin": embedOrigin,
    "accept": "*/*",
  };
  let variants: { url: string; quality: string; resolution: string; bandwidth: number | null }[] = [];
  let playlistError = "";
  try {
    const playlistResponse = await fetchText(playlistUrl, { timeoutMs: 18_000, headers: playlistHeaders });
    if (playlistResponse.status >= 200 && playlistResponse.status < 300) {
      variants = parseHlsVariants(playlistResponse.text, playlistResponse.url || playlistUrl);
    } else {
      playlistError = `HTTP ${playlistResponse.status}`;
      payload.playlist_http_status = playlistResponse.status;
    }
  } catch (error) {
    playlistError = javErrText(error);
  }
  if (!variants.length) {
    variants = [{ url: playlistUrl, quality: "自动", resolution: "", bandwidth: null }];
    payload.playlist_fallback = playlistUrl.slice(0, 200);
  }
  if (playlistError) payload.playlist_error = playlistError.slice(0, 200);
  const best = variants[0];
  payload.play_url = best.url;
  payload.playback = {
    provider: "123av",
    url: best.url,
    quality: best.quality,
    headers: {
      "Referer": embedOrigin + "/",
      "Origin": embedOrigin,
    },
    playlist_url: playlistUrl,
    embed_url: episodeUrl,
    stream_endpoint: streamEndpoint,
    streams: variants.map((variant) => ({
      url: variant.url,
      quality: variant.quality,
      resolution: variant.resolution,
      bandwidth: variant.bandwidth,
    })),
  };
  return javWorkRowFromFields({
    code: displayCode,
    title: title || rawTitle || displayCode,
    actresses: [],
    genres: [],
    studio: "",
    release_date: "",
    cover_url: coverUrl,
    stills: [],
    source_id: "123av",
    payload,
    ts,
  });
}

async function fetchJavBySource(
  source: JavOnlineSource,
  code: string,
  ts: number,
  env: Bindings,
): Promise<JavWorkRow | null> {
  if (source === "javranking") return fetchJavrankingJav(code, ts, env);
  if (source === "dmm") return fetchDmmJav(code, ts);
  if (source === "javbus") return fetchJavbusJav(code, ts, env);
  if (source === "javdb") return fetchJavdbJav(code, ts, env);
  if (source === "javday") return fetchJavdayJav(code, ts, env);
  if (source === "jable") return fetchJableJav(code, ts, env);
  if (source === "javplaypro") return fetchJavplayproJav(code, ts, env);
  return fetch123avJav(code, ts, env);
}

async function fetchJavOnline(
  code: string,
  ts: number,
  env: Bindings,
  requestedSources: JavOnlineSource[],
  explicitSources: boolean,
): Promise<{
  row: JavWorkRow | null;
  rows: JavWorkRow[];
  errors: { source_id: string; error: string }[];
}> {
  const errors: { source_id: string; error: string }[] = [];
  const rows: JavWorkRow[] = [];
  const trySource = async (source: JavOnlineSource): Promise<JavWorkRow | null> => {
    try {
      const row = await fetchJavBySource(source, code, ts, env);
      if (row) {
        rows.push(row);
        return row;
      }
      errors.push({ source_id: source, error: "not found" });
    } catch (error) {
      errors.push({ source_id: source, error: javErrText(error) });
    }
    return null;
  };
  const sources = requestedSources.length ? requestedSources : [...JAV_ACTIVE_SOURCE_IDS];
  if (explicitSources) {
    await Promise.all(sources.map((source) => trySource(source)));
  } else {
    // 元数据仅取 JavRanking；其余播放源独立抓取，不参与主元数据回退。
    for (const source of sources.filter(isJavMetadataSource)) {
      const row = await trySource(source);
      if (row) break;
    }
    await Promise.all(sources.filter(isJavPlaybackSource).map((source) => trySource(source)));
  }
  const sourceOrder = new Map<string, number>(JAV_ONLINE_SOURCE_IDS.map((source, index) => [source, index]));
  rows.sort((left, right) => (sourceOrder.get(left.source_id) ?? 99) - (sourceOrder.get(right.source_id) ?? 99));
  errors.sort((left, right) => (sourceOrder.get(left.source_id) ?? 99) - (sourceOrder.get(right.source_id) ?? 99));
  // 主元数据只能是 JavRanking，播放源命中不能顶替主行。
  const primary = rows.find((row) => row.source_id === "javranking") || null;
  return { row: primary, rows, errors };
}

const JAV_SOURCE_HEADERS: Record<string, string> = {
  "user-agent": BROWSER_UA,
  "accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
  "accept-language": "zh-CN,zh;q=0.9,ja;q=0.6,en;q=0.5",
};

async function fetchHtmlWithChallengeFallback(
  env: Bindings,
  url: string,
  sourceLabel: string,
  timeoutMs = 15_000,
  extraHeaders: Record<string, string> = {},
): Promise<string> {
  let result: FetchTextResult;
  try {
    result = await fetchText(url, {
      timeoutMs,
      headers: { ...JAV_SOURCE_HEADERS, referer: new URL(url).origin + "/", ...extraHeaders },
    });
  } catch {
    return await browserRenderHtml(env, url);
  }
  if (result.status >= 200 && result.status < 300 && !looksLikeChallengeResponse(result.status, result.headers, result.text)) {
    return result.text;
  }
  if (looksLikeChallengeResponse(result.status, result.headers, result.text)) {
    return await browserRenderHtml(env, url);
  }
  throw new Error(`${sourceLabel}_HTTP_${result.status}`);
}

function javdbPanelBlock(html: string, label: string): string {
  const blockRe = /<div\b[^>]*class="[^"]*\bpanel-block\b[^"]*"[^>]*>([\s\S]*?)<\/div>/gi;
  for (let match = blockRe.exec(html); match; match = blockRe.exec(html)) {
    const block = match[1];
    const strong = firstMatch("<strong>([\\s\\S]*?)</strong>", block);
    const key = cleanHtmlText(strong).replace(/[:：]\s*$/, "").trim();
    if (key === label) return block;
  }
  return "";
}

function javdbPanelText(html: string, label: string): string {
  const block = javdbPanelBlock(html, label);
  if (!block) return "";
  const text = cleanHtmlText(block);
  return text.replace(new RegExp(`^${label}\\s*[:：]\\s*`), "").trim();
}

function javdbPanelLinks(html: string, label: string): string[] {
  const block = javdbPanelBlock(html, label);
  if (!block) return [];
  const output: string[] = [];
  const linkRe = /<a\b[^>]*>([\s\S]*?)<\/a>/gi;
  for (let match = linkRe.exec(block); match; match = linkRe.exec(block)) {
    const name = cleanHtmlText(match[1]).slice(0, 80);
    if (!name || /^(更多|展開|展开|\+|\.\.\.|…)$/i.test(name)) continue;
    if (!output.includes(name)) output.push(name);
    if (output.length >= 50) break;
  }
  return output;
}

function findJavdbSearchHref(html: string, code: string): string {
  const patterns = [
    /<a\b[^>]*class="[^"]*\bbox\b[^"]*"[^>]*href="([^"]+)"[^>]*>([\s\S]*?)<\/a>/gi,
    /<a\b[^>]*href="([^"]+)"[^>]*class="[^"]*\bbox\b[^"]*"[^>]*>([\s\S]*?)<\/a>/gi,
  ];
  for (const pattern of patterns) {
    for (let match = pattern.exec(html); match; match = pattern.exec(html)) {
      const href = decodeHtmlEntities(match[1]).trim();
      if (!/^\/v\/[A-Za-z0-9]+/.test(href)) continue;
      const text = cleanHtmlText(match[2]);
      const candidate = firstMatch("([A-Za-z]{2,10}-[0-9]{2,6})", text.toUpperCase());
      if (candidate && sameJavCode(code, candidate)) return href.split("?")[0];
    }
  }
  return "";
}

async function fetchJavdbJav(code: string, ts: number, env: Bindings): Promise<JavWorkRow | null> {
  const searchUrl = `https://javdb.com/search?q=${encodeURIComponent(code)}&f=all`;
  const searchHtml = await fetchHtmlWithChallengeFallback(env, searchUrl, "JAVDB");
  const href = findJavdbSearchHref(searchHtml, code);
  if (!href) return null;
  const detailUrl = `https://javdb.com${href}?locale=zh`;
  const html = await fetchHtmlWithChallengeFallback(env, detailUrl, "JAVDB");
  const panelCode = javdbPanelText(html, "番號") || javdbPanelText(html, "番号");
  const foundCode = firstMatch("([A-Za-z]{2,10}-[0-9]{2,6})", panelCode.toUpperCase());
  if (foundCode && !sameJavCode(code, foundCode)) return null;
  let title = cleanHtmlText(firstMatch('<h2[^>]*class="[^"]*title[^"]*"[^>]*>([\\s\\S]*?)</h2>', html));
  if (!title) title = cleanHtmlText(firstMatch('<h2[^>]*class="[^"]*origin-title[^"]*"[^>]*>([\\s\\S]*?)</h2>', html));
  title = stripLeadingJavCode(foundCode || code, title);
  const releaseDate = firstMatch("(\\d{4}-\\d{2}-\\d{2})", javdbPanelText(html, "日期"));
  const studio = javdbPanelText(html, "片商").slice(0, 200);
  const genres = javdbPanelLinks(html, "類別");
  const actresses = javdbPanelLinks(html, "演員");
  let cover = extractImgAttrByClass(html, "video-cover", "src");
  if (!cover) cover = extractImgAttrByClass(html, "video-cover", "data-src");
  const base = "https://javdb.com/";
  cover = absoluteUrl(cover, base).slice(0, 1000);
  const stills: string[] = [];
  const tileRe = /<a\b[^>]*href="([^"]+\/samples\/[^"]+)"[^>]*>/gi;
  for (let match = tileRe.exec(html); match; match = tileRe.exec(html)) {
    const url = absoluteUrl(decodeHtmlEntities(match[1]), base);
    if (url && !stills.includes(url) && url.length <= 1000) stills.push(url);
    if (stills.length >= 30) break;
  }
  const payload = parsePayload({
    provider: "javdb",
    url: detailUrl,
    fetched_at: ts,
  });
  return {
    code: parseCode(foundCode || code),
    title: title.slice(0, 300),
    actresses_json: JSON.stringify(actresses),
    genres_json: JSON.stringify(genres),
    studio,
    release_date: isoDate(releaseDate),
    cover_url: cover,
    stills_json: JSON.stringify(stills),
    source_id: "javdb",
    payload_json: payload.json,
    expires_at: null,
    created_at: ts,
    updated_at: ts,
  };
}

function javExtractCodeCandidate(text: string): string {
  const upper = (text || "").toUpperCase();
  const fc2 = /\b(FC2[-_ ]?PPV[-_ ]?\d{5,8}|FC2[-_ ]?\d{5,8})\b/i.exec(upper);
  if (fc2) return fc2[1].replace(/[_\s]+/g, "-");
  const standard = /\b([A-Z]{2,10}[-_ ]\d{2,7})\b/i.exec(upper);
  return standard ? standard[1].replace(/[_\s]+/g, "-") : "";
}

function javIsPreviewOrAdMediaUrl(rawUrl: string): boolean {
  const lower = rawUrl.toLowerCase();
  if (!/^https?:\/\//i.test(rawUrl)) return true;
  if (lower.includes("line=") || lower.includes("preview")) return true;
  try {
    const parsed = new URL(rawUrl);
    const ext = parsed.pathname.toLowerCase().split(".").pop() || "";
    return !(ext === "m3u8" || ext === "mp4" || parsed.pathname.toLowerCase().includes("/hls/"));
  } catch {
    return true;
  }
}

function extractJavdayPlaybackUrl(html: string, detailUrl: string): string {
  if (!html) return "";
  const candidates: string[] = [];
  const jdPlay = /window\.__JD_PLAY\s*=\s*\{[\s\S]{0,800}?\burl\s*:\s*["']([^"']+)["']/i.exec(html);
  if (jdPlay) candidates.push(jdPlay[1]);
  const episodeTagRe = /<(?:button|a|li|span)\b[^>]*class=["'][^"']*episode-btn[^"']*["'][^>]*>/gi;
  let tagMatch: RegExpExecArray | null;
  while ((tagMatch = episodeTagRe.exec(html)) !== null) {
    for (const attr of ["data-url", "data-src", "data-m3u8", "href"]) {
      const value = extractAttrValue(tagMatch[0], attr);
      if (value) candidates.push(value);
    }
  }
  const mediaTagRe = /<(?:video|source)\b[^>]*>/gi;
  while ((tagMatch = mediaTagRe.exec(html)) !== null) {
    for (const attr of ["src", "data-src", "data-url", "data-video", "data-m3u8", "data-mp4"]) {
      const value = extractAttrValue(tagMatch[0], attr);
      if (value) candidates.push(value);
    }
  }
  const normalized = html.replace(/\\\//g, "/").replace(/\\u002F/gi, "/");
  const directRe = /https?:\/\/[^\s"'<>\\]+?\.(?:m3u8|mp4)(?:\?[^\s"'<>\\]*)?/gi;
  let directMatch: RegExpExecArray | null;
  while ((directMatch = directRe.exec(normalized)) !== null) candidates.push(directMatch[0]);
  for (const raw of candidates) {
    const decoded = decodeHtmlEntities(raw).trim().replace(/\\\//g, "/");
    if (!decoded) continue;
    const absolute = absoluteUrl(decoded, detailUrl);
    if (!absolute || javIsPreviewOrAdMediaUrl(absolute)) continue;
    return absolute;
  }
  return "";
}

function findJavdayCard(html: string, code: string): { href: string; title: string; cover: string } | null {
  const patterns = [
    /<a\b[^>]*class="[^"]*\bvideoBox\b[^"]*"[^>]*href="([^"]+)"[^>]*>([\s\S]*?)<\/a>/gi,
    /<a\b[^>]*href="([^"]+)"[^>]*class="[^"]*\bvideoBox\b[^"]*"[^>]*>([\s\S]*?)<\/a>/gi,
  ];
  for (const pattern of patterns) {
    for (let match = pattern.exec(html); match; match = pattern.exec(html)) {
      const href = decodeHtmlEntities(match[1]).trim();
      if (!/\/videos\/\d+/.test(href)) continue;
      const inner = match[2];
      const innerText = cleanHtmlText(inner);
      const candidate = javExtractCodeCandidate(innerText) || firstMatch("([A-Za-z]{2,10}-[0-9]{2,6})", innerText.toUpperCase());
      if (!candidate || !sameJavCode(code, candidate)) continue;
      const title = cleanHtmlText(firstMatch('<span[^>]*class="[^"]*\btitle\b[^"]*"[^>]*>([\\s\\S]*?)</span>', inner)) || innerText;
      const style = firstMatch('<div[^>]*class="[^"]*videoBox-cover[^"]*"[^>]*style="([^"]*)"', inner)
        || firstMatch('<div[^>]*style="([^"]*background-image[^"]*)"[^>]*class="[^"]*videoBox-cover', inner);
      const coverMatch = /url\((['"]?)(.*?)\1\)/i.exec(style);
      return {
        href: absoluteUrl(href, "https://www.javday.one/"),
        title,
        cover: coverMatch ? decodeHtmlEntities(coverMatch[2]).trim() : "",
      };
    }
  }
  return null;
}

function jsonLdVideoObject(html: string): Record<string, unknown> | null {
  const scriptRe = /<script\b[^>]*type=["']application\/ld\+json["'][^>]*>([\s\S]*?)<\/script>/gi;
  for (let match = scriptRe.exec(html); match; match = scriptRe.exec(html)) {
    let parsed: unknown;
    try {
      parsed = JSON.parse(match[1]);
    } catch {
      continue;
    }
    const queue: unknown[] = [parsed];
    let guard = 0;
    while (queue.length > 0 && guard < 200) {
      guard += 1;
      const item = queue.shift();
      if (Array.isArray(item)) {
        for (const child of item) queue.push(child);
        continue;
      }
      if (!isRecord(item)) continue;
      const graph = item["@graph"];
      if (Array.isArray(graph)) for (const child of graph) queue.push(child);
      const type = Array.isArray(item["@type"]) ? item["@type"].join(",") : String(item["@type"] ?? "");
      if (/VideoObject/i.test(type) || typeof item.thumbnailUrl === "string") {
        if (typeof item.name === "string" || typeof item.thumbnailUrl === "string") return item;
      }
      for (const key of ["video", "mainEntity", "itemListElement"]) {
        if (item[key]) queue.push(item[key]);
      }
    }
  }
  return null;
}

function jsonLdNames(value: unknown): string[] {
  const output: string[] = [];
  const queue: unknown[] = Array.isArray(value) ? [...value] : [value];
  let guard = 0;
  while (queue.length > 0 && guard < 60) {
    guard += 1;
    const item = queue.shift();
    if (typeof item === "string") {
      const name = cleanHtmlText(item).slice(0, 80);
      if (name && !output.includes(name)) output.push(name);
    } else if (isRecord(item)) {
      if (typeof item.name === "string") queue.push(item.name);
      if (Array.isArray(item.actor)) for (const actor of item.actor) queue.push(actor);
    }
    if (output.length >= 50) break;
  }
  return output;
}

async function fetchJavdayJav(code: string, ts: number, env: Bindings): Promise<JavWorkRow | null> {
  const searchUrl = `https://www.javday.one/search/wd/${encodeURIComponent(code.toUpperCase())}/`;
  const searchHtml = await fetchHtmlWithChallengeFallback(env, searchUrl, "JAVDAY");
  const card = findJavdayCard(searchHtml, code);
  if (!card) return null;
  let detailHtml = "";
  let detailError = "";
  try {
    detailHtml = await fetchHtmlWithChallengeFallback(env, card.href, "JAVDAY");
  } catch (error) {
    detailError = error instanceof Error ? error.message : "detail failed";
  }
  const ld = detailHtml ? jsonLdVideoObject(detailHtml) : null;
  const h1 = detailHtml ? cleanHtmlText(firstMatch("<h1[^>]*>([\\s\\S]*?)</h1>", detailHtml)) : "";
  const ldName = ld && typeof ld.name === "string" ? cleanHtmlText(ld.name) : "";
  const detailTitle = ldName || h1;
  const detailCandidate = javExtractCodeCandidate(detailTitle) || firstMatch("([A-Za-z]{2,10}-[0-9]{2,6})", detailTitle.toUpperCase());
  if (detailCandidate && !sameJavCode(code, detailCandidate)) return null;
  const title = stripLeadingJavCode(detailCandidate || code, detailTitle || card.title);
  const ldCover = ld && typeof ld.thumbnailUrl === "string" ? ld.thumbnailUrl.trim() : "";
  const cover = absoluteUrl(ldCover || card.cover, card.href).slice(0, 1000);
  const actresses = ld ? jsonLdNames(ld.actor) : [];
  const genres = ld ? jsonLdNames(ld.genre ?? ld.keywords) : [];
  const description = ld && typeof ld.description === "string" ? cleanHtmlText(ld.description).slice(0, 2000) : "";
  const playUrl = detailHtml ? extractJavdayPlaybackUrl(detailHtml, card.href) : "";
  const payloadInput: Record<string, unknown> = {
    provider: "javday",
    url: card.href,
    search_url: searchUrl,
    upload_date_raw: ld && typeof ld.uploadDate === "string" ? ld.uploadDate.slice(0, 40) : "",
    description,
    detail_error: detailError.slice(0, 200),
    fetched_at: ts,
  };
  if (playUrl) {
    payloadInput.play_url = playUrl;
    payloadInput.playback = {
      provider: "javday",
      url: playUrl,
      kind: "m3u8",
      quality: "自动",
      headers: { "Referer": "https://www.javday.one/", "Origin": "https://www.javday.one" },
    };
  }
  const payload = parsePayload(payloadInput);
  return {
    code: parseCode(detailCandidate || code),
    title: title.slice(0, 300),
    actresses_json: JSON.stringify(actresses),
    genres_json: JSON.stringify(genres),
    studio: "",
    release_date: "",
    cover_url: cover,
    stills_json: "[]",
    source_id: "javday",
    payload_json: payload.json,
    expires_at: null,
    created_at: ts,
    updated_at: ts,
  };
}

function findJableCard(html: string, code: string): { href: string; title: string; cover: string } | null {
  const chunks = html.split(/<div\b[^>]*class="[^"]*\bvideo-img-box\b[^"]*"/i).slice(1);
  for (const chunk of chunks) {
    const href = firstMatch('href="(https?://[^"]*\\/videos\\/[^"]+)"', chunk)
      || firstMatch('href="(/videos/[^"]+)"', chunk);
    if (!href) continue;
    const absoluteHref = absoluteUrl(href, "https://jable.tv/");
    const rawTitle = cleanHtmlText(firstMatch('<h6\\b[^>]*class="[^"]*\\btitle\\b[^"]*"[^>]*>([\\s\\S]*?)</h6>', chunk))
      || cleanHtmlText(firstMatch('<h5\\b[^>]*class="[^"]*\\btitle\\b[^"]*"[^>]*>([\\s\\S]*?)</h5>', chunk));
    const normalText = `${rawTitle} ${cleanHtmlText(chunk.slice(0, 2500))}`;
    const candidate = javExtractCodeCandidate(normalText)
      || firstMatch("([A-Za-z]{2,10}-[0-9]{2,6})", normalText.toUpperCase())
      || firstMatch("/videos/([A-Za-z0-9]+-[0-9]+)", absoluteHref);
    if (!candidate || !sameJavCode(code, candidate)) continue;
    const cover = extractFirstImgAttr(chunk, ["data-src", "data-original", "src"]);
    if (!absoluteHref) continue;
    return {
      href: absoluteHref,
      title: rawTitle || normalText.slice(0, 300),
      cover: cover ? absoluteUrl(cover, "https://jable.tv/").slice(0, 1000) : "",
    };
  }
  return null;
}

function extractJableHlsUrl(html: string): string {
  if (!html) return "";
  const normalized = html.replace(/\\\//g, "/").replace(/\\u002F/gi, "/");
  const patterns = [
    /(?:var|let|const)?\s*hlsUrl\s*=\s*['"]([^'"]+\.m3u8[^'"]*)['"]/i,
    /['"]hlsUrl['"]\s*:\s*['"]([^'"]+\.m3u8[^'"]*)['"]/i,
    /<source[^>]+src=['"]([^'"]+\.(?:m3u8|mp4)[^'"]*)['"]/i,
    /(https?:\/\/[^"'\s<>]+\.m3u8[^"'\s<>]*)/i,
    /(https?:\/\/[^"'\s<>]+\.mp4[^"'\s<>]*)/i,
  ];
  for (const pattern of patterns) {
    const match = pattern.exec(normalized);
    if (!match || !match[1]) continue;
    let raw = decodeHtmlEntities(match[1]).trim().replace(/\\\//g, "/");
    if (raw.startsWith("//")) raw = `https:${raw}`;
    const absolute = absoluteUrl(raw, "https://jable.tv/");
    if (!absolute || javIsPreviewOrAdMediaUrl(absolute)) continue;
    return absolute;
  }
  return "";
}

async function fetchJableDetailHtml(env: Bindings, url: string): Promise<string> {
  try {
    const direct = await fetchText(url, {
      timeoutMs: 15_000,
      headers: { ...JAV_SOURCE_HEADERS, referer: "https://jable.tv/" },
    });
    if (direct.status >= 200 && direct.status < 300 && !looksLikeChallengeResponse(direct.status, direct.headers, direct.text) && /hlsUrl|\.m3u8/i.test(direct.text)) {
      return direct.text;
    }
    if (direct.status === 404) return "";
  } catch {
    // fall through to browser rendering
  }
  try {
    return await browserRenderHtml(env, url, 50_000);
  } catch {
    return "";
  }
}

async function fetchJableJav(code: string, ts: number, env: Bindings): Promise<JavWorkRow | null> {
  const searchUrl = `https://jable.tv/search/${encodeURIComponent(code.toLowerCase())}/`;
  const direct = await fetchText(searchUrl, {
    timeoutMs: 15_000,
    headers: { ...JAV_SOURCE_HEADERS, referer: "https://jable.tv/" },
  });
  let html = "";
  if (direct.status >= 200 && direct.status < 300 && !looksLikeChallengeResponse(direct.status, direct.headers, direct.text) && direct.text.includes("video-img-box")) {
    html = direct.text;
  } else if (direct.status >= 400 && direct.status !== 403 && direct.status !== 429 && direct.status !== 451 && direct.status !== 503) {
    if (direct.status === 404) return null;
    throw new Error(`JABLE_HTTP_${direct.status}`);
  } else {
    html = await browserRenderHtml(env, searchUrl);
  }
  const card = findJableCard(html, code);
  if (!card) return null;
  const candidate = javExtractCodeCandidate(card.title)
    || firstMatch("([A-Za-z]{2,10}-[0-9]{2,6})", card.title.toUpperCase())
    || firstMatch("/videos/([A-Za-z0-9]+-[0-9]+)", card.href);
  const title = stripLeadingJavCode(candidate || code, card.title);
  const detailHtml = await fetchJableDetailHtml(env, card.href);
  const playUrl = extractJableHlsUrl(detailHtml);
  const payloadInput: Record<string, unknown> = {
    provider: "jable",
    url: card.href,
    search_url: searchUrl,
    renderer: "search-card",
    detail_fetched: Boolean(detailHtml),
    fetched_at: ts,
  };
  if (playUrl) {
    payloadInput.play_url = playUrl;
    payloadInput.playback = {
      provider: "jable",
      url: playUrl,
      kind: "m3u8",
      quality: "自动",
      headers: { "Referer": card.href, "Origin": "https://jable.tv" },
    };
  }
  const payload = parsePayload(payloadInput);
  return {
    code: parseCode(candidate || code),
    title: title.slice(0, 300),
    actresses_json: "[]",
    genres_json: "[]",
    studio: "",
    release_date: "",
    cover_url: card.cover,
    stills_json: "[]",
    source_id: "jable",
    payload_json: payload.json,
    expires_at: null,
    created_at: ts,
    updated_at: ts,
  };
}


function serializeJavQueueRow(row: JavSyncQueueRow) {
  return {
    code: row.code,
    status: row.status,
    attempts: row.attempts,
    last_error: row.last_error,
    source_id: row.source_id,
    cover_url: row.cover_url,
    created_at: row.created_at,
    updated_at: row.updated_at,
    synced_at: row.synced_at,
  };
}

async function javQueueStats(db: D1Database): Promise<{ pending: number; done: number; failed: number; total: number }> {
  const row = await db.prepare(
    `SELECT
       COALESCE(SUM(CASE WHEN status = 'pending' THEN 1 ELSE 0 END), 0) AS pending,
       COALESCE(SUM(CASE WHEN status = 'done' THEN 1 ELSE 0 END), 0) AS done,
       COALESCE(SUM(CASE WHEN status = 'failed' THEN 1 ELSE 0 END), 0) AS failed,
       COUNT(*) AS total
     FROM jav_sync_queue`,
  ).first<{ pending: number; done: number; failed: number; total: number }>();
  return {
    pending: Number(row?.pending ?? 0),
    done: Number(row?.done ?? 0),
    failed: Number(row?.failed ?? 0),
    total: Number(row?.total ?? 0),
  };
}

async function processJavQueue(env: Bindings, requestedLimit = 5): Promise<{
  processed: number;
  succeeded: number;
  failed: number;
  items: { code: string; ok: boolean; source_id: string; cover_url: string; error: string }[];
  stats: { pending: number; done: number; failed: number; total: number };
}> {
  const limit = Math.min(Math.max(Math.trunc(Number(requestedLimit) || 5), 1), 10);
  // “Too many subrequests”属于单次 Worker 调用的瞬时子请求超限，不是番号不存在；自动重排为待同步再处理。
  await env.DB.prepare(
    `UPDATE jav_sync_queue SET status = 'pending', attempts = 0, last_error = '', updated_at = ?
     WHERE status = 'failed' AND last_error LIKE '%Too many subrequests%'`,
  ).bind(now()).run();
  const result = await env.DB.prepare(
    `SELECT * FROM jav_sync_queue
     WHERE status = 'pending' OR (status = 'failed' AND attempts < 2)
     ORDER BY CASE status WHEN 'pending' THEN 0 ELSE 1 END, attempts ASC, created_at ASC
     LIMIT ?`,
  ).bind(limit).all<JavSyncQueueRow>();
  const rows = result.results ?? [];
  const outcome: { code: string; ok: boolean; source_id: string; cover_url: string; error: string }[] = [];
  for (const row of rows) {
    const ts = now();
    const attempts = row.attempts + 1;
    try {
      // 自动队列只同步 JavRanking 元数据（展示信息、分类、封面、剧照）；未收录即失败，不回退其他站。
      // 播放线路与元数据解耦，由详情页按需解析 JavPlayPro / 123AV / JavDay / Jable。
      const fetched = await fetchJavOnline(row.code, ts, env, ["javranking"], true);
      for (const work of fetched.rows) {
        await javWorkSourceUpsertStatement(env.DB, javWorkSourceFromRow(work)).run();
      }
      if (fetched.row) {
        await javWorkUpsertStatement(env.DB, fetched.row).run();
        await env.DB.prepare(
          `UPDATE jav_sync_queue
           SET status = 'done', attempts = ?, last_error = '', source_id = ?, cover_url = ?, updated_at = ?, synced_at = ?
           WHERE code = ?`,
        ).bind(attempts, fetched.row.source_id, fetched.row.cover_url, ts, ts, row.code).run();
        outcome.push({
          code: row.code,
          ok: true,
          source_id: fetched.row.source_id,
          cover_url: fetched.row.cover_url,
          error: "",
        });
      } else {
        const error = fetched.errors.map((entry) => `${entry.source_id}: ${entry.error}`).join("; ").slice(0, 300) || "NOT_FOUND";
        await env.DB.prepare(
          `UPDATE jav_sync_queue SET status = 'failed', attempts = ?, last_error = ?, updated_at = ? WHERE code = ?`,
        ).bind(attempts, error, ts, row.code).run();
        outcome.push({ code: row.code, ok: false, source_id: "", cover_url: "", error });
      }
    } catch (error) {
      const message = error instanceof Error ? error.message.slice(0, 300) : "QUEUE_FETCH_FAILED";
      await env.DB.prepare(
        `UPDATE jav_sync_queue SET status = 'failed', attempts = ?, last_error = ?, updated_at = ? WHERE code = ?`,
      ).bind(attempts, message, ts, row.code).run();
      outcome.push({ code: row.code, ok: false, source_id: "", cover_url: "", error: message });
    }
  }
  const stats = await javQueueStats(env.DB);
  return {
    processed: outcome.length,
    succeeded: outcome.filter((entry) => entry.ok).length,
    failed: outcome.filter((entry) => !entry.ok).length,
    items: outcome,
    stats,
  };
}

app.get("/api/jav/works", async (c) => {
  const where: string[] = [];
  const binds: unknown[] = [];
  const q = (c.req.query("q") ?? "").trim();
  const actress = (c.req.query("actress") ?? "").trim();
  const genre = (c.req.query("genre") ?? "").trim();
  if (q) {
    const term = likeTerm(q);
    where.push("(code LIKE ? ESCAPE '\\' OR title LIKE ? ESCAPE '\\')");
    binds.push(term, term);
  }
  if (actress) {
    where.push("actresses_json LIKE ? ESCAPE '\\'");
    binds.push(likeTerm(actress));
  }
  if (genre) {
    where.push("genres_json LIKE ? ESCAPE '\\'");
    binds.push(likeTerm(genre));
  }
  const limit = parseLimit(c.req.query("limit"), 20, 100);
  const offset = parseOffset(c.req.query("offset"));
  const whereSql = where.length ? `WHERE ${where.join(" AND ")}` : "";
  const totalRow = await c.env.DB.prepare(
    `SELECT COUNT(*) AS count FROM jav_works ${whereSql}`,
  ).bind(...binds).first<{ count: number }>();
  const result = await c.env.DB.prepare(
    `SELECT * FROM jav_works ${whereSql} ORDER BY updated_at DESC, code ASC LIMIT ? OFFSET ?`,
  ).bind(...binds, limit, offset).all<JavWorkRow>();
  const rows = result.results ?? [];
  const [sourceMap, kvSnapshotMap] = await Promise.all([
    loadJavWorkSources(c.env.DB, rows.map((row) => row.code)),
    loadJavKvSnapshotsBatched(c.env, rows.map((row) => row.code)),
  ]);
  const origin = new URL(c.req.url).origin;
  const items = await Promise.all(rows.map(async (row) => {
    const merged = await mergeJavStateWithKv(
      c.env,
      row.code,
      row,
      sourceMap.get(row.code) ?? [],
      kvSnapshotMap.get(row.code) ?? null,
    );
    return serializeJavWork(merged.row || row, merged.sources, origin, c.env);
  }));
  return c.json({
    ok: true,
    items,
    total: totalRow?.count ?? 0,
    limit,
    offset,
  });
});

app.get("/api/jav/relay", async (c) => {
  const rawPath = (c.req.query("path") ?? "").trim();
  if (!rawPath || rawPath.length > 600 || rawPath.startsWith("//") || rawPath.includes("\\") || rawPath.includes("..")) {
    throw new HttpError(400, "INVALID_PATH");
  }
  let target: URL;
  try {
    target = new URL(rawPath, "https://javranking.cc");
  } catch {
    throw new HttpError(400, "INVALID_PATH");
  }
  if (target.origin !== "https://javranking.cc" || !target.pathname.startsWith("/zh-hans/")) {
    throw new HttpError(400, "INVALID_PATH");
  }
  const isIndex = target.pathname.includes("search-index.json");
  let response: FetchTextResult;
  try {
    response = await fetchText(target.toString(), {
      timeoutMs: isIndex ? 90_000 : 45_000,
      headers: {
        ...JAV_SOURCE_HEADERS,
        "accept": isIndex ? "application/json, text/plain, */*" : JAV_SOURCE_HEADERS.accept,
        "referer": "https://javranking.cc/zh-hans/",
      },
    });
  } catch {
    throw new HttpError(502, "JAV_UPSTREAM_UNREACHABLE");
  }
  if (response.status === 404) throw new HttpError(404, "JAV_UPSTREAM_NOT_FOUND");
  if (response.status < 200 || response.status >= 300) throw new HttpError(502, `JAV_UPSTREAM_HTTP_${response.status}`);
  if (/challenge-platform|just a moment|cf-browser-verification/i.test(response.text.slice(0, 5000))) {
    throw new HttpError(502, "JAV_UPSTREAM_CHALLENGE");
  }
  const contentType = isIndex || target.pathname.endsWith(".json")
    ? "application/json; charset=utf-8"
    : "text/html; charset=utf-8";
  return new Response(response.text, {
    status: 200,
    headers: {
      "content-type": contentType,
      "cache-control": isIndex ? "no-store" : "public, max-age=60",
      "x-mom-cloud-source": "javranking",
    },
  });
});

app.post("/api/admin/jav/av123/fc2/sync", async (c) => {
  const body = await readJson(c.req.raw);
  const pages = optionalInteger(body, "pages", 1, 30, 4);
  const rawStart = body.start_page ?? body.startPage;
  const startPage = rawStart === undefined || rawStart === null
    ? undefined
    : Math.min(5000, Math.max(1, Math.floor(Number(rawStart) || 1)));
  const rawAllowBrowser = body.allow_browser ?? body.allowBrowser;
  const allowBrowser = rawAllowBrowser === undefined ? true : rawAllowBrowser === true;
  const refreshHead = body.refresh_head !== false && body.refreshHead !== false;
  const origin = new URL(c.req.url).origin;
  const result = await syncAv123Fc2Pages(c.env, {
    pages,
    startPage,
    allowBrowser,
    origin,
    refreshHead,
  });
  scheduleCloudLog(c, {
    level: result.failed ? "warn" : "info",
    category: "av123_fc2_sync",
    path: c.req.path,
    method: c.req.method,
    status: 200,
    duration_ms: 0,
    code: result.failed ? "FC2_SYNC_PARTIAL" : "FC2_SYNC_OK",
    message: `FC2 列表同步 pages=${pages} start=${startPage ?? "auto"} allow_browser=${allowBrowser}`,
    meta: result,
  });
  return c.json({ ok: true, ...result });
});

app.get("/api/jav/av123/fc2", async (c) => {
  const rawPage = (c.req.query("page") ?? "1").trim();
  const page = Number(rawPage);
  if (!Number.isInteger(page) || page < 1 || page > 5000) throw new HttpError(400, "INVALID_PAGE");
  const origin = new URL(c.req.url).origin;
  const result = await loadAv123Fc2Page(c.env, page, origin, { allowNetwork: true, priority: "interactive" });
  c.header("x-mom-cache", result.source);
  if (result.payload.has_more) {
    const nextPage = page + 1;
    try {
      const ctx = c.executionCtx;
      if (ctx && typeof ctx.waitUntil === "function") {
        ctx.waitUntil((async () => {
          try {
            const existing = await av123KvGetJson<Av123Fc2CachedEntry>(c.env, `${AV123_FC2_PAGE_KV_PREFIX}${nextPage}`);
            if (existing?.payload && now() - existing.at < AV123_FC2_PAGE_FRESH_MS) return;
            await loadAv123Fc2Page(c.env, nextPage, origin, { allowNetwork: true, priority: "background" });
          } catch (error) {
            console.warn(`[av123] prefetch page=${nextPage} skipped: ${javErrText(error).slice(0, 160)}`);
          }
        })());
      }
    } catch {
      // 无 ExecutionContext 时跳过预取，不影响当前页响应。
    }
  }
  return c.json(result.payload);
});

async function fetchAv123ResolvePayload(env: Bindings, code: string, origin: string): Promise<Record<string, unknown>> {
  let row: JavWorkRow | null = null;
  try {
    row = await fetch123avJav(code, now(), env);
  } catch (error) {
    throw new HttpError(502, `AV123_RESOLVE_FAILED: ${javErrText(error).slice(0, 200)}`);
  }
  if (!row) throw new HttpError(404, `AV123_NOT_FOUND: 123AV 未找到 ${code}`);
  const payloadInfo = parseJsonAny(row.payload_json);
  const detailUrl = isRecord(payloadInfo) && typeof payloadInfo.url === "string" ? payloadInfo.url : "";
  const serialized = serializeJavWorkSource({
    code: row.code,
    source_id: row.source_id,
    title: row.title,
    cover_url: row.cover_url,
    release_date: row.release_date,
    payload_json: row.payload_json,
    updated_at: row.updated_at || now(),
  } as JavWorkSourceRow, origin, env);
  return {
    ok: true,
    item: {
      ...serialized,
      code: row.code,
      title: row.title,
      detail_url: detailUrl,
    },
  };
}

app.get("/api/jav/av123/resolve/:code", async (c) => {
  const code = parseCode(c.req.param("code"));
  const refresh = c.req.query("refresh") === "1" || c.req.query("refresh") === "true";
  const origin = new URL(c.req.url).origin;
  if (!refresh) {
    const memoryEntry = av123ResolveCache.get(code);
    if (memoryEntry && now() - memoryEntry.at < 300_000) {
      c.header("x-mom-cache", "memory");
      return c.json(memoryEntry.payload);
    }
    const kvEntry = await av123KvGetJson<{ at: number; payload: Record<string, unknown> }>(
      c.env,
      `${AV123_RESOLVE_KV_PREFIX}${code}`,
    );
    if (kvEntry?.payload) {
      av123ResolveCache.set(code, { at: now(), payload: kvEntry.payload });
      c.header("x-mom-cache", "kv");
      return c.json(kvEntry.payload);
    }
  }
  let running = av123ResolveInflight.get(code);
  if (!running) {
    running = (async () => {
      const payload = await fetchAv123ResolvePayload(c.env, code, origin);
      av123ResolveCache.set(code, { at: now(), payload });
      await av123KvPutJson(c.env, `${AV123_RESOLVE_KV_PREFIX}${code}`, { at: now(), payload }, AV123_RESOLVE_TTL_SECONDS);
      return payload;
    })();
    av123ResolveInflight.set(code, running);
    running.finally(() => {
      if (av123ResolveInflight.get(code) === running) av123ResolveInflight.delete(code);
    }).catch(() => undefined);
  }
  const payload = await running;
  c.header("x-mom-cache", "upstream");
  return c.json(payload);
});

// D1 每日读取额度耗尽期间的 JAV 解析应急通道：只做实时抓取与响应，不读写 D1。
async function emergencyResolveJavWork(
  env: Bindings,
  code: string,
  metadataOnly: boolean,
  singleSource: JavOnlineSource | null,
  ts: number,
  origin: string,
): Promise<Record<string, unknown>> {
  const requested: JavOnlineSource[] = metadataOnly
    ? ["javranking"]
    : (singleSource ? [singleSource] : [...JAV_PLAYBACK_SOURCE_IDS] as JavOnlineSource[]);
  // 应急播放缓存：与正常 D1 缓存的作用一致，避免同一番号反复触发云端浏览器渲染。
  if (!metadataOnly && singleSource && env.LTX_CACHE) {
    try {
      const cached = await env.LTX_CACHE.get(`jav:em:v1:${singleSource}:${code}`);
      if (cached) {
        const item = JSON.parse(cached);
        return { ok: true, fetched: true, cached: true, source_errors: [], item };
      }
    } catch { /* 缓存损坏时继续实时抓取 */ }
  }
  const result = await fetchJavOnline(code, ts, env, requested, true);
  const rows = result.rows;
  const rankingRow = rows.find((row) => row.source_id === "javranking") || null;
  const sourceErrors = result.errors.slice(0, 12);
  const playback: Record<string, unknown>[] = [];
  for (const row of rows.filter((item) => isKnownJavPlaybackSourceId(item.source_id))) {
    const info = extractJavPlayback(row.payload_json);
    if (!info.play_url && !info.playback) continue;
    playback.push({
      source_id: row.source_id,
      ...(info.play_url ? { play_url: info.play_url } : {}),
      ...(info.playback || {}),
    });
  }

  if (!rankingRow && playback.length === 0) {
    if (metadataOnly) {
      return {
        ok: true,
        fetched: false,
        source_errors: sourceErrors,
        item: {
          code,
          title: code,
          actresses: [],
          genres: [],
          studio: "",
          release_date: "",
          cover_url: "",
          stills: [],
          reviews: [],
          source_id: "javranking",
          primary_source: "javranking",
          sources: [],
          playback: [],
          payload: {},
        },
      };
    }
    return {
      ok: false,
      error: "JAV_NOT_FOUND",
      code,
      fetched: false,
      source_errors: sourceErrors,
      refresh_error: result.errors.map((entry) => `${entry.source_id}: ${entry.error}`).join("; ").slice(0, 300) || "PLAYBACK_NOT_FOUND",
    };
  }

  const primary = rankingRow || rows[0];
  const sourceRows = rows.map((row) => javWorkSourceFromRow(row));
  return {
    ok: true,
    fetched: true,
    source_errors: sourceErrors,
    item: serializeJavWork(primary, sourceRows, origin, env),
  };
}

app.get("/api/jav/resolve/:code", async (c) => {
  const code = parseCode(c.req.param("code"));
  const refresh = c.req.query("refresh") === "1" || c.req.query("refresh") === "true";
  const rawSourceParam = (c.req.query("source") || "").trim().toLowerCase();
  const metadataOnly = rawSourceParam === "metadata";
  const singlePlaybackSource: JavOnlineSource | null = (JAV_PLAYBACK_SOURCE_IDS as readonly string[]).includes(rawSourceParam)
    ? rawSourceParam as JavOnlineSource
    : null;
  const ts = now();
  const emergencyUntil = Date.parse(((c.env as unknown as { D1_EMERGENCY_UNTIL?: string }).D1_EMERGENCY_UNTIL || "").trim());
  if (Number.isFinite(emergencyUntil) && Date.now() < emergencyUntil) {
    return c.json(await emergencyResolveJavWork(c.env, code, metadataOnly, singlePlaybackSource, ts, new URL(c.req.url).origin));
  }
  let row: JavWorkRow | null = null;
  let sources: JavWorkSourceRow[] = [];
  let storageFallback = false;
  const sourceErrors: { source_id: string; error: string }[] = [];
  let fetched = false;
  let playbackRefreshed = false;
  let rankingRefreshed = false;
  let refreshError = "";

  const reload = async () => {
    const merged = await loadMergedJavWork(c.env, code);
    row = merged.row;
    sources = merged.sources;
  };
  await reload();
  const hasSourcePlayback = (source: JavWorkSourceRow): boolean => {
    if (!isKnownJavPlaybackSourceId(source.source_id)) return false;
    const info = extractJavPlayback(source.payload_json);
    return Boolean(info.play_url || info.playback);
  };
  const presentPlaybackIds = () => new Set(
    sources.filter(hasSourcePlayback).map((source) => source.source_id),
  );
  const saveRows = async (rows: JavWorkRow[]) => {
    const onlineRows = rows.filter((item) => (JAV_ONLINE_SOURCE_IDS as readonly string[]).includes(item.source_id));
    if (onlineRows.length === 0) return;
    await saveJavKvSnapshot(c.env, code, onlineRows, null);
    for (const item of onlineRows) {
      try {
        await javWorkSourceUpsertStatement(c.env.DB, javWorkSourceFromRow(item)).run();
      } catch (error) {
        if (javIsD1WriteLimitError(error)) {
          storageFallback = true;
          continue;
        }
        throw error;
      }
    }
  };
  const savePrimary = async (primaryRow: JavWorkRow) => {
    await saveJavKvSnapshot(c.env, code, [], primaryRow);
    try {
      await javWorkUpsertStatement(c.env.DB, primaryRow).run();
    } catch (error) {
      if (javIsD1WriteLimitError(error)) {
        storageFallback = true;
        return;
      }
      throw error;
    }
  };
  const promoteRankingSource = async (): Promise<boolean> => {
    const rankingSource = sources.find((source) => source.source_id === "javranking");
    if (!rankingSource) return false;
    if (row && row.source_id === "javranking"
      && row.title === rankingSource.title
      && row.genres_json === rankingSource.genres_json
      && row.cover_url === rankingSource.cover_url
      && row.stills_json === rankingSource.stills_json) {
      return false;
    }
    await savePrimary(javWorkRowFromSourceRow(rankingSource));
    return true;
  };

  if (!row) {
    try {
      // 元数据与播放源解耦：先只抓 JavRanking 主元数据（通常 1–2 秒返回），
      // 四个播放源由客户端各自按需请求 ?source=javplaypro / 123av / javday / jable，互不阻塞。
      const result = await fetchJavOnline(code, ts, c.env, ["javranking"], true);
      sourceErrors.push(...result.errors);
      await saveRows(result.rows);
      const rankingRow = result.rows.find((item) => item.source_id === "javranking") || null;
      const primaryRow = rankingRow || result.row;
      if (primaryRow) {
        await savePrimary(primaryRow);
        fetched = true;
      } else {
        refreshError = result.errors.map((entry) => `${entry.source_id}: ${entry.error}`).join("; ").slice(0, 300) || "NOT_FOUND";
      }
    } catch (error) {
      refreshError = javErrText(error);
    }
    await reload();
  }

  // JavRanking 为唯一主元数据源：旧 dmm/javbus 等主行补齐并提升为 JavRanking 主行。
  if (row) {
    let rankingSource = sources.find((source) => source.source_id === "javranking");
    const rankingGenresEmpty = rankingSource ? parseJsonArray(rankingSource.genres_json).length === 0 : true;
    const shouldFetchRanking = metadataOnly
      ? (refresh || !rankingSource || rankingGenresEmpty || javRankingPayloadNeedsMagnetRefresh(rankingSource))
      : (!rankingSource || rankingGenresEmpty || (!singlePlaybackSource && refresh) || javRankingPayloadNeedsMagnetRefresh(rankingSource));
    if (shouldFetchRanking) {
      try {
        const result = await fetchJavOnline(code, ts, c.env, ["javranking"], true);
        sourceErrors.push(...result.errors);
        await saveRows(result.rows);
        if (result.rows.some((item) => item.source_id === "javranking")) {
          rankingRefreshed = true;
          fetched = true;
        }
      } catch (error) {
        sourceErrors.push({ source_id: "javranking", error: javErrText(error).slice(0, 200) });
      }
      await reload();
      rankingSource = sources.find((source) => source.source_id === "javranking");
    }
    if (rankingSource) {
      const promoted = await promoteRankingSource();
      if (promoted) {
        fetched = true;
        await reload();
      }
    }
  }

  if (row && !metadataOnly) {
    const present = presentPlaybackIds();
    const missing = JAV_PLAYBACK_SOURCE_IDS.filter((sourceId) => !present.has(sourceId));
    const playbackSources = sources.filter((source) => isKnownJavPlaybackSourceId(source.source_id));
    const latestPlaybackAt = playbackSources.reduce((max, source) => Math.max(max, source.updated_at || 0), 0);
    const staleEnough = latestPlaybackAt === 0 || ts - latestPlaybackAt > 30 * 60 * 1000;
    if (singlePlaybackSource) {
      const singleSource = singlePlaybackSource;
      const existingSource = playbackSources.find((source) => source.source_id === singleSource);
      const existingFresh = Boolean(existingSource && hasSourcePlayback(existingSource) && (!refresh || ts - (existingSource.updated_at || 0) <= 15_000));
      if (!existingFresh) {
        try {
          const result = await fetchJavOnline(code, ts, c.env, [singleSource], true);
          sourceErrors.push(...result.errors);
          await saveRows(result.rows);
          playbackRefreshed = result.rows.some((item) => item.source_id === singleSource && hasSourcePlayback(item));
          if (!playbackRefreshed) {
            refreshError = result.errors.map((entry) => `${entry.source_id}: ${entry.error}`).join("; ").slice(0, 300) || "PLAYBACK_NOT_FOUND";
          }
        } catch (error) {
          refreshError = javErrText(error);
        }
        await reload();
      }
    } else {
      const shouldRefreshPlayback = refresh
        ? ts - latestPlaybackAt > 15_000
        : present.size === 0 || (missing.length > 0 && staleEnough);
      if (shouldRefreshPlayback) {
        const requested: JavOnlineSource[] = refresh ? [...JAV_PLAYBACK_SOURCE_IDS] : [...missing];
        if (requested.length > 0) {
          try {
            const result = await fetchJavOnline(code, ts, c.env, requested, true);
            sourceErrors.push(...result.errors);
            await saveRows(result.rows);
            playbackRefreshed = result.rows.some((item) => isKnownJavPlaybackSourceId(item.source_id));
            if (refresh && !playbackRefreshed) {
              refreshError = result.errors.map((entry) => `${entry.source_id}: ${entry.error}`).join("; ").slice(0, 300) || "PLAYBACK_NOT_FOUND";
            }
          } catch (error) {
            refreshError = javErrText(error);
          }
          await reload();
        }
      }
    }
  }

  if (!row) {
    return c.json({
      ok: false,
      error: "JAV_NOT_FOUND",
      code,
      fetched: false,
      source_errors: sourceErrors.slice(0, 12),
      refresh_error: refreshError.slice(0, 300),
    }, 404);
  }
  return c.json({
    ok: true,
    fetched,
    ranking_refreshed: rankingRefreshed,
    playback_refreshed: playbackRefreshed,
    ...(storageFallback ? { storage_fallback: "kv" } : {}),
    ...(refreshError ? { refresh_error: refreshError.slice(0, 300) } : {}),
    source_errors: sourceErrors.slice(0, 12),
    item: serializeJavWork(row, sources, new URL(c.req.url).origin, c.env),
  });
});

app.get("/api/jav/works/:code", async (c) => {
  const code = parseCode(c.req.param("code"));
  const merged = await loadMergedJavWork(c.env, code);
  if (!merged.row) throw new HttpError(404, "JAV_WORK_NOT_FOUND");
  return c.json({ ok: true, item: serializeJavWork(merged.row, merged.sources, new URL(c.req.url).origin, c.env) });
});

app.get("/api/jav/actresses", async (c) => {
  const where: string[] = [];
  const binds: unknown[] = [];
  const q = (c.req.query("q") ?? "").trim();
  if (q) {
    const term = likeTerm(q);
    where.push("(name LIKE ? ESCAPE '\\' OR name_ja LIKE ? ESCAPE '\\')");
    binds.push(term, term);
  }
  const limit = parseLimit(c.req.query("limit"), 30, 100);
  const offset = parseOffset(c.req.query("offset"));
  const whereSql = where.length ? `WHERE ${where.join(" AND ")}` : "";
  const totalRow = await c.env.DB.prepare(
    `SELECT COUNT(*) AS count FROM jav_actresses ${whereSql}`,
  ).bind(...binds).first<{ count: number }>();
  const result = await c.env.DB.prepare(
    `SELECT * FROM jav_actresses ${whereSql} ORDER BY updated_at DESC, name ASC LIMIT ? OFFSET ?`,
  ).bind(...binds, limit, offset).all<JavActressRow>();
  return c.json({
    ok: true,
    items: (result.results ?? []).map(serializeJavActress),
    total: totalRow?.count ?? 0,
    limit,
    offset,
  });
});

app.get("/api/jav/stats", async (c) => {
  const works = await c.env.DB.prepare("SELECT COUNT(*) AS count, MAX(updated_at) AS last_updated FROM jav_works")
    .first<{ count: number; last_updated: number | null }>();
  const actresses = await c.env.DB.prepare("SELECT COUNT(*) AS count FROM jav_actresses")
    .first<{ count: number }>();
  return c.json({
    ok: true,
    works: works?.count ?? 0,
    actresses: actresses?.count ?? 0,
    last_updated: works?.last_updated ?? null,
  });
});

app.post("/api/admin/jav/works", async (c) => {
  const body = await readJson(c.req.raw);
  const ts = now();
  const row = parseJavWorkInput(body, ts);
  await javWorkUpsertStatement(c.env.DB, row).run();
  await javWorkSourceUpsertStatement(c.env.DB, javWorkSourceFromRow(row)).run();
  const saved = await c.env.DB.prepare("SELECT * FROM jav_works WHERE code = ?").bind(row.code).first<JavWorkRow>();
  const sourceMap = await loadJavWorkSources(c.env.DB, [row.code]);
  return c.json({ ok: true, item: saved ? serializeJavWork(saved, sourceMap.get(row.code) ?? [], new URL(c.req.url).origin, c.env) : null }, 201);
});

app.post("/api/admin/jav/works/bulk", async (c) => {
  const body = await readJson(c.req.raw);
  const rawItems = body.items;
  if (!Array.isArray(rawItems) || rawItems.length < 1 || rawItems.length > 200) {
    throw new HttpError(400, "INVALID_ITEMS");
  }
  const ts = now();
  const dedup = new Map<string, JavWorkRow>();
  for (const raw of rawItems) {
    const row = parseJavWorkInput(raw, ts);
    dedup.set(row.code, row);
  }
  const statements: D1PreparedStatement[] = [];
  for (const row of dedup.values()) {
    statements.push(javWorkUpsertStatement(c.env.DB, row));
    statements.push(javWorkSourceUpsertStatement(c.env.DB, javWorkSourceFromRow(row)));
  }
  await runBatched(c.env.DB, statements);
  return c.json({ ok: true, saved: dedup.size, codes: Array.from(dedup.keys()) }, 201);
});

app.post("/api/admin/jav/fetch", async (c) => {
  const body = await readJson(c.req.raw);
  const rawList: string[] = [];
  if (typeof body.code === "string" && body.code.trim()) rawList.push(body.code.trim());
  if (Array.isArray(body.codes)) {
    for (const entry of body.codes) {
      if (typeof entry === "string" && entry.trim()) rawList.push(entry.trim());
    }
  }
  if (rawList.length === 0) throw new HttpError(400, "MISSING_CODES");
  if (rawList.length > 10) throw new HttpError(400, "TOO_MANY_CODES");
  let requestedSources: JavOnlineSource[] = [...JAV_ACTIVE_SOURCE_IDS];
  let explicitSources = false;
  if (body.sources !== undefined && body.sources !== null) {
    if (!Array.isArray(body.sources)) throw new HttpError(400, "INVALID_SOURCES");
    const rawSources = body.sources
      .filter((entry): entry is string => typeof entry === "string")
      .map((entry) => entry.trim().toLowerCase())
      .filter(Boolean);
    if (rawSources.length === 0) throw new HttpError(400, "INVALID_SOURCES");
    for (const source of rawSources) {
      if (!isJavOnlineSource(source)) throw new HttpError(400, "INVALID_SOURCES");
    }
    requestedSources = Array.from(new Set(rawSources)).filter(isJavOnlineSource);
    explicitSources = true;
  }
  const codes = Array.from(new Set(rawList.map(parseCode)));
  const ts = now();
  const saved: JavWorkRow[] = [];
  const failed: { code: string; error: string }[] = [];
  const sourceErrors: { code: string; source_id: string; error: string }[] = [];
  let sourceHits = 0;
  for (const code of codes) {
    try {
      const result = await fetchJavOnline(code, ts, c.env, requestedSources, explicitSources);
      await saveJavKvSnapshot(c.env, code, result.rows, null);
      for (const row of result.rows) {
        sourceHits += 1;
        try {
          await javWorkSourceUpsertStatement(c.env.DB, javWorkSourceFromRow(row)).run();
        } catch (error) {
          if (!javIsD1WriteLimitError(error)) throw error;
        }
      }
      const rankingRow = result.rows.find((row) => row.source_id === "javranking") || null;
      const existingMerged = await loadMergedJavWork(c.env, code);
      const existingRow = existingMerged.row;
      // 只有 JavRanking 能作为主元数据入库；播放源只写来源表，不能顶替主行。
      const primaryRow = rankingRow;
      if (primaryRow) {
        await saveJavKvSnapshot(c.env, code, [], primaryRow);
        try {
          await javWorkUpsertStatement(c.env.DB, primaryRow).run();
        } catch (error) {
          if (!javIsD1WriteLimitError(error)) throw error;
        }
        const mergedForSaved = await loadMergedJavWork(c.env, code);
        saved.push(mergedForSaved.row || primaryRow);
      } else if (existingRow) {
        await saveJavKvSnapshot(c.env, code, [], existingRow);
        const mergedForSaved = await loadMergedJavWork(c.env, code);
        saved.push(mergedForSaved.row || existingRow);
      } else {
        failed.push({
          code,
          error: result.errors.map((entry) => `${entry.source_id}: ${entry.error}`).join("; ").slice(0, 300) || "NOT_FOUND",
        });
      }
      for (const entry of result.errors) {
        sourceErrors.push({ code, source_id: entry.source_id, error: entry.error.slice(0, 200) });
      }
    } catch (error) {
      failed.push({ code, error: error instanceof Error ? error.message.slice(0, 300) : "FETCH_FAILED" });
    }
  }
  const origin = new URL(c.req.url).origin;
  const items = await Promise.all(saved.map(async (row) => {
    const merged = await loadMergedJavWork(c.env, row.code);
    return serializeJavWork(merged.row || row, merged.sources, origin, c.env);
  }));
  return c.json({
    ok: true,
    requested: codes.length,
    fetched: saved.length,
    source_hits: sourceHits,
    failed,
    source_errors: sourceErrors,
    items,
  });
});


app.get("/api/admin/jav/queue", async (c) => {
  const limit = parseLimit(c.req.query("limit"), 50, 200);
  const status = (c.req.query("status") ?? "").trim();
  const bind: unknown[] = [];
  let where = "";
  if (status) {
    if (!["pending", "done", "failed"].includes(status)) throw new HttpError(400, "INVALID_STATUS");
    where = "WHERE status = ?";
    bind.push(status);
  }
  const result = await c.env.DB.prepare(
    `SELECT * FROM jav_sync_queue ${where}
     ORDER BY CASE status WHEN 'pending' THEN 0 WHEN 'failed' THEN 1 ELSE 2 END, updated_at DESC, code ASC
     LIMIT ?`,
  ).bind(...bind, limit).all<JavSyncQueueRow>();
  return c.json({
    ok: true,
    stats: await javQueueStats(c.env.DB),
    items: (result.results ?? []).map(serializeJavQueueRow),
  });
});

app.post("/api/admin/jav/queue", async (c) => {
  const body = await readJson(c.req.raw);
  const rawList: string[] = [];
  const fromLtx = body.from_ltx === true || body.fromLtx === true;
  if (fromLtx) {
    const limit = Math.min(Math.max(Math.trunc(Number(body.limit) || 100), 1), 500);
    const ltx = await c.env.DB.prepare(
      "SELECT DISTINCT code FROM ltx_items WHERE active = 1 AND code <> '' ORDER BY updated_at DESC LIMIT ?",
    ).bind(limit).all<{ code: string }>();
    for (const row of ltx.results ?? []) {
      if (row.code) rawList.push(row.code);
    }
  }
  if (typeof body.code === "string" && body.code.trim()) rawList.push(body.code.trim());
  if (Array.isArray(body.codes)) {
    for (const entry of body.codes) {
      if (typeof entry === "string" && entry.trim()) rawList.push(entry.trim());
    }
  }
  if (rawList.length === 0) throw new HttpError(400, "MISSING_CODES");
  const codes = Array.from(new Set(rawList.map(parseCode).filter(Boolean)));
  if (codes.length === 0) throw new HttpError(400, "MISSING_CODES");
  if (codes.length > 500) throw new HttpError(400, "TOO_MANY_CODES");
  const ts = now();
  const statements = codes.map((code) =>
    c.env.DB.prepare(
      `INSERT INTO jav_sync_queue (code, status, attempts, last_error, source_id, cover_url, created_at, updated_at, synced_at)
       VALUES (?, 'pending', 0, '', '', '', ?, ?, NULL)
       ON CONFLICT(code) DO UPDATE SET
         status = CASE WHEN jav_sync_queue.status = 'done' THEN 'done' ELSE 'pending' END,
         attempts = CASE WHEN jav_sync_queue.status = 'done' THEN jav_sync_queue.attempts ELSE 0 END,
         last_error = CASE WHEN jav_sync_queue.status = 'done' THEN jav_sync_queue.last_error ELSE '' END,
         updated_at = excluded.updated_at`,
    ).bind(code, ts, ts),
  );
  await runBatched(c.env.DB, statements);
  return c.json({ ok: true, queued: codes.length, codes, stats: await javQueueStats(c.env.DB) }, 201);
});

app.post("/api/admin/jav/queue/process", async (c) => {
  const body = await readJson(c.req.raw);
  const rawLimit = body.limit;
  const limit = typeof rawLimit === "number" || typeof rawLimit === "string" ? Number(rawLimit) : 5;
  const result = await processJavQueue(c.env, Number.isFinite(limit) ? limit : 5);
  return c.json({ ok: true, ...result });
});

app.post("/api/admin/jav/queue/retry-failed", async (c) => {
  const ts = now();
  const result = await c.env.DB.prepare(
    "UPDATE jav_sync_queue SET status = 'pending', attempts = 0, last_error = '', updated_at = ? WHERE status = 'failed'",
  ).bind(ts).run();
  return c.json({ ok: true, retried: result.meta?.changes ?? 0, stats: await javQueueStats(c.env.DB) });
});

app.delete("/api/admin/jav/queue/:code", async (c) => {
  const code = parseCode(c.req.param("code"));
  await c.env.DB.prepare("DELETE FROM jav_sync_queue WHERE code = ?").bind(code).run();
  return c.json({ ok: true });
});

app.delete("/api/admin/jav/works/:code", async (c) => {
  const code = parseCode(c.req.param("code"));
  await c.env.DB.prepare("DELETE FROM jav_works WHERE code = ?").bind(code).run();
  await c.env.DB.prepare("DELETE FROM jav_work_sources WHERE code = ?").bind(code).run();
  return c.json({ ok: true });
});

app.put("/api/admin/jav/actresses/:name", async (c) => {
  const name = c.req.param("name").trim();
  if (!name || name.length > 80) throw new HttpError(400, "INVALID_NAME");
  const body = await readJson(c.req.raw);
  const nameJa = optionalString(body, "name_ja", 80);
  const avatarUrl = optionalString(body, "avatar_url", 1000);
  const profile = parsePayload(body.profile);
  const ts = now();
  await c.env.DB.prepare(
    `INSERT INTO jav_actresses (name, name_ja, avatar_url, profile_json, updated_at)
     VALUES (?, ?, ?, ?, ?)
     ON CONFLICT(name) DO UPDATE SET
       name_ja = excluded.name_ja,
       avatar_url = excluded.avatar_url,
       profile_json = excluded.profile_json,
       updated_at = excluded.updated_at`,
  ).bind(name, nameJa, avatarUrl, profile.json, ts).run();
  const row = await c.env.DB.prepare("SELECT * FROM jav_actresses WHERE name = ?").bind(name).first<JavActressRow>();
  return c.json({ ok: true, item: row ? serializeJavActress(row) : null });
});

app.delete("/api/admin/jav/actresses/:name", async (c) => {
  const name = c.req.param("name").trim();
  if (!name || name.length > 80) throw new HttpError(400, "INVALID_NAME");
  await c.env.DB.prepare("DELETE FROM jav_actresses WHERE name = ?").bind(name).run();
  return c.json({ ok: true });
});

// ---- Cover edge cache ----

const LTX_PUBLIC_ORIGIN_DEFAULT = "https://huzhongsha.ccwu.cc";
const COVER_PROXY_HOST_SUFFIXES = [
  "jdbstatic.com",
  "dmm.co.jp",
  "dmm.com",
  "javfree.me",
  "javbus.com",
  "javstore.net",
  "javday.one",
  "jable.tv",
  "123av.com",
  "123av.me",
  "javlibrary.com",
  "javplaypro.cc",
  "javranking.cc",
  "avsox.click",
  "javdb.com",
  "javdb.org",
  "ltxlib.dpdns.org",
  "javten.com",
  "avbase.net",
  "stashdb.org",
  "theporndb.net",
  "vixen.com",
  "prestige-av.com",
  "mgstage.com",
  "faleno.jp",
  "dahlia-av.jp",
  "s1s1s1.com",
  "fc2.com",
  "k-mib.com",
  "1pondo.tv",
  "r18.dev",
  "javarchive.com",
];

function isAllowedCoverUrl(raw: string): boolean {
  try {
    const parsed = new URL(raw);
    if (parsed.protocol !== "https:") return false;
    if (parsed.username || parsed.password) return false;
    const host = parsed.hostname.toLowerCase();
    return COVER_PROXY_HOST_SUFFIXES.some((suffix) => host === suffix || host.endsWith(`.${suffix}`));
  } catch {
    return false;
  }
}

function coverProxyUrl(raw: string | null | undefined, origin = "", fallback = ""): string {
  const source = (raw ?? "").trim();
  if (!source) return "";
  if (/\/api\/cover\?url=/i.test(source)) return source;
  if (!isAllowedCoverUrl(source)) return source;
  const base = (origin || LTX_PUBLIC_ORIGIN_DEFAULT).replace(/\/+$/, "");
  // v=2 让客户端与边缘缓存绕过历史上缓存的 DMM NOW PRINTING 占位图。
  let url = `${base}/api/cover?url=${encodeURIComponent(source)}&v=2`;
  const fallbackSource = (fallback ?? "").trim();
  if (fallbackSource && fallbackSource !== source && isAllowedCoverUrl(fallbackSource) && fallbackSource.length <= 1500) {
    url += `&fallback=${encodeURIComponent(fallbackSource)}`;
  }
  return url;
}

const DMM_COVER_PLACEHOLDER_SHA256 = new Set([
  // DMM pics.dmm.co.jp/digital/video/... 的 NOW PRINTING 灰底占位图（590x800 JPEG，19378 字节）。
  "ecb1841dd147c6b7e0b092ea390a17ebee3ab0965f5e88a610965769214f5a75",
]);

function dmmCoverCandidateUrls(source: string): string[] {
  let parsed: URL;
  try {
    parsed = new URL(source);
  } catch {
    return [source];
  }
  if (parsed.hostname.toLowerCase() !== "pics.dmm.co.jp") return [source];
  const parts = parsed.pathname.split("/").filter(Boolean);
  if (parts.length !== 4 || parts[0] !== "digital" || parts[1] !== "video") return [source];
  const dir = parts[2].toLowerCase();
  const file = parts[3];
  if (!/^[a-z0-9]+$/.test(dir) || !file.toLowerCase().startsWith(dir) || !/\.jpe?g$/i.test(file)) return [source];
  const suffix = file.slice(dir.length);
  if (!suffix || !/^(?:pl|ps|-[0-9]+)\.jpe?g$/i.test(suffix)) return [source];
  let base = dir;
  if (/^118[a-z]/.test(dir)) base = dir.slice(3);
  else if (/^1[a-z]/.test(dir)) base = dir.slice(1);
  const ids = Array.from(new Set([dir, `1${base}`, `118${base}`, base])).filter((id) => /^[a-z0-9]+$/.test(id));
  return ids.map((id) => `${parsed.origin}/digital/video/${id}/${id}${suffix}`);
}

async function coverBodySha256(body: ArrayBuffer): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", body);
  return Array.from(new Uint8Array(digest)).map((b) => b.toString(16).padStart(2, "0")).join("");
}

async function fetchCoverCandidate(url: string): Promise<{ body: ArrayBuffer; contentType: string } | null> {
  let upstream: Response;
  try {
    upstream = await fetch(url, {
      method: "GET",
      headers: {
        "user-agent": BROWSER_UA,
        "accept": "image/avif,image/webp,image/apng,image/*,*/*;q=0.8",
        "accept-language": "zh-CN,zh;q=0.9,ja;q=0.6,en;q=0.5",
        "referer": new URL(url).origin + "/",
      },
      cf: {
        cacheEverything: true,
        cacheTtl: 604800,
        cacheTtlByStatus: { "200-299": 604800, "404": 60, "500-599": 30 },
      },
    } as RequestInit);
  } catch {
    return null;
  }
  if (!upstream.ok) return null;
  const contentType = (upstream.headers.get("content-type") ?? "image/jpeg").split(";")[0].trim().toLowerCase();
  if (!contentType.startsWith("image/")) return null;
  const body = await upstream.arrayBuffer();
  if (body.byteLength === 0) return null;
  return { body, contentType };
}

function dmmCoverCode(source: string): string {
  try {
    const parsed = new URL(source);
    if (parsed.hostname.toLowerCase() !== "pics.dmm.co.jp") return "";
    const parts = parsed.pathname.split("/").filter(Boolean);
    if (parts.length !== 4 || parts[0] !== "digital" || parts[1] !== "video") return "";
    let dir = parts[2].toLowerCase();
    if (/^118[a-z]/.test(dir)) dir = dir.slice(3);
    else if (/^1[a-z]/.test(dir)) dir = dir.slice(1);
    const match = /^([a-z]+)0*(\d+)$/.exec(dir);
    if (!match) return "";
    const number = match[2];
    const padded = number.length < 3 ? number.padStart(3, "0") : number;
    return `${match[1].toUpperCase()}-${padded}`;
  } catch {
    return "";
  }
}

async function serveCoverProxy(requestUrl: string, executionCtx: any): Promise<Response> {
  let source = "";
  let fallback = "";
  try {
    const requestParams = new URL(requestUrl).searchParams;
    source = requestParams.get("url")?.trim() ?? "";
    fallback = requestParams.get("fallback")?.trim() ?? "";
  } catch {
    source = "";
  }
  if (!source || source.length > 1500) throw new HttpError(400, "INVALID_COVER_URL");
  if (!isAllowedCoverUrl(source)) throw new HttpError(400, "COVER_HOST_NOT_ALLOWED");
  const fallbackAllowed = Boolean(fallback && fallback.length <= 1500 && fallback !== source && isAllowedCoverUrl(fallback));

  // v2 缓存键：历史版本会把 DMM NOW PRINTING 占位图按原 URL 缓存 7 天，升级后必须换键。
  const cacheVariant = fallbackAllowed ? `${encodeURIComponent(source)}__fb__${encodeURIComponent(fallback)}` : encodeURIComponent(source);
  const cacheKey = new Request(`${MOM_CLOUD_EDGE_CACHE_BASE}/cover-v2/${cacheVariant}`, { method: "GET" });
  const edgeCache = typeof caches !== "undefined" && (caches as unknown as { default?: Cache }).default
    ? (caches as unknown as { default: Cache }).default
    : null;
  if (edgeCache) {
    try {
      const hit = await edgeCache.match(cacheKey);
      if (hit) return hit;
    } catch {
      // 缓存读取失败时回源
    }
  }

  const candidates = dmmCoverCandidateUrls(source);
  let chosen: { body: ArrayBuffer; contentType: string } | null = null;
  let placeholderFallback: { body: ArrayBuffer; contentType: string } | null = null;
  for (const candidate of candidates) {
    const fetched = await fetchCoverCandidate(candidate);
    if (!fetched) continue;
    let placeholder = false;
    if (candidate.includes("pics.dmm.co.jp/")) {
      try {
        placeholder = DMM_COVER_PLACEHOLDER_SHA256.has(await coverBodySha256(fetched.body));
      } catch {
        placeholder = false;
      }
    }
    if (!placeholder) {
      chosen = fetched;
      break;
    }
    if (!placeholderFallback) placeholderFallback = fetched;
  }
  let usedFallback = false;
  if (!chosen && fallbackAllowed) {
    const fetchedFallback = await fetchCoverCandidate(fallback);
    if (fetchedFallback) {
      let fallbackPlaceholder = false;
      try {
        fallbackPlaceholder = DMM_COVER_PLACEHOLDER_SHA256.has(await coverBodySha256(fetchedFallback.body));
      } catch {
        fallbackPlaceholder = false;
      }
      if (!fallbackPlaceholder) {
        chosen = fetchedFallback;
        usedFallback = true;
      }
    }
  }
  if (!chosen) chosen = placeholderFallback;
  if (!chosen) throw new HttpError(502, "COVER_SOURCE_UNREACHABLE");

  const headers = new Headers({
    "content-type": chosen.contentType,
    "content-length": String(chosen.body.byteLength),
    "cache-control": "public, max-age=604800, immutable",
    "access-control-allow-origin": "*",
    "x-mom-cover-cache": usedFallback ? "edge-proxy-v2-fallback" : "edge-proxy-v2",
  });
  const response = new Response(chosen.body, { status: 200, headers });
  if (edgeCache) {
    try {
      const put = edgeCache.put(cacheKey, response.clone());
      if (executionCtx) executionCtx.waitUntil(put.catch(() => undefined));
      else void put.catch(() => undefined);
    } catch {
      // 忽略缓存写入失败
    }
  }
  return response;
}

// ---- LTX gated protocol (P-256 ECDH + HKDF-SHA256 + AES-256-GCM) ----

const LTX_GATE_UA_DEFAULT =
  "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/146.0.0.0 Safari/537.36";

function b64uEncode(bytes: Uint8Array): string {
  let binary = "";
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    binary += String.fromCharCode(...bytes.subarray(i, i + chunk));
  }
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

function b64uDecode(value: string): Uint8Array {
  const normalized = value.replace(/-/g, "+").replace(/_/g, "/");
  const padded = normalized + "=".repeat((4 - (normalized.length % 4)) % 4);
  const binary = atob(padded);
  const out = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) out[i] = binary.charCodeAt(i);
  return out;
}

function parseCookieHeader(header: string): Record<string, string> {
  const jar: Record<string, string> = {};
  for (const part of header.split(";")) {
    const idx = part.indexOf("=");
    if (idx <= 0) continue;
    const key = part.slice(0, idx).trim();
    const value = part.slice(idx + 1).trim();
    if (key && value) jar[key] = value;
  }
  return jar;
}

function serializeCookieHeader(jar: Record<string, string>): string {
  return Object.entries(jar).map(([k, v]) => `${k}=${v}`).join("; ");
}

function absorbSetCookies(jar: Record<string, string>, response: Response): void {
  const headers = response.headers as unknown as { getSetCookie?: () => string[] };
  const list = typeof headers.getSetCookie === "function"
    ? headers.getSetCookie()
    : (() => {
      const raw = response.headers.get("set-cookie");
      return raw ? [raw] : [];
    })();
  for (const raw of list) {
    const first = raw.split(";")[0] ?? "";
    const idx = first.indexOf("=");
    if (idx <= 0) continue;
    const name = first.slice(0, idx).trim();
    const value = first.slice(idx + 1).trim();
    if (!name || !value) continue;
    const pathMatch = /Path=([^;]+)/i.exec(raw);
    if (name === "ltx_crypto" && pathMatch && !pathMatch[1].includes("/api")) continue;
    jar[name] = value;
  }
}


// ---- LTX account pool (v0.12.2) ----
// D1 保存 710 个账号（仅 ltx_u / ltx_pass Cookie，不保存密码和绑定出口 IP 的 cf_clearance）。
// 每次领取/详情请求按 last_used_at 最久未用优先选择一个可用账号；额度耗尽、过期、限流会落标记并自动换下一个账号。

const LTX_POOL_DEFAULT_DAILY_LIMIT = 120;
const LTX_POOL_RATE_COOLDOWN_MS = 60_000;
const LTX_POOL_SYNC_BATCH_MAX = 200;

type LtxPoolQuotaRow = Pick<LtxPoolAccountRow, "status" | "quota_tier" | "quota_used" | "quota_limit" | "quota_remaining" | "quota_day" | "quota_reset_at" | "cooldown_until" | "enabled">;

type LtxPoolAccountRow = {
  id: string;
  seq: number;
  email: string;
  user_id: string;
  cookie_header: string;
  status: string;
  quota_tier: number | null;
  quota_used: number | null;
  quota_limit: number | null;
  quota_remaining: number | null;
  quota_day: string;
  quota_reset_at: number;
  cooldown_until: number;
  fail_count: number;
  total_claims: number;
  last_error: string;
  last_used_at: number;
  last_checked_at: number;
  enabled?: number;
  created_at?: number;
  updated_at?: number;
};

type LtxPoolOutcome = {
  quota: LtxClaimQuota | null;
  quotaEmpty: boolean;
  quotaExceeded: boolean;
  rateLimited: boolean;
  authFailed: boolean;
  claimedCount: number;
  error: string;
};

function ltxPoolEnabled(env: Bindings): boolean {
  return env.LTX_ACCOUNT_POOL_ENABLED === "1";
}

function ltxQuotaDay(ts = now()): string {
  return new Date(ts + 8 * 3600 * 1000).toISOString().slice(0, 10);
}

function nextLtxQuotaResetAt(ts = now()): number {
  const dayMs = 24 * 3600 * 1000;
  const offset = 8 * 3600 * 1000;
  return Math.floor((ts + offset) / dayMs) * dayMs + dayMs - offset;
}

function normalizeLtxPoolCookie(raw: string): string {
  const jar = parseCookieHeader(raw);
  delete jar.cf_clearance;
  delete jar.ltx_crypto;
  return serializeCookieHeader(jar);
}

function cookieHeaderFromUnknown(raw: unknown): string {
  if (typeof raw === "string") return raw;
  if (!Array.isArray(raw)) return "";
  const parts: string[] = [];
  for (const item of raw) {
    if (!isRecord(item)) continue;
    const name = typeof item.name === "string" ? item.name.trim() : "";
    const value = typeof item.value === "string" ? item.value : "";
    if (name && value) parts.push(`${name}=${value}`);
  }
  return parts.join("; ");
}

function ltxQuotaFromUnknown(raw: unknown): LtxClaimQuota | null {
  if (!isRecord(raw)) return null;
  const num = (value: unknown): number | undefined => (typeof value === "number" && Number.isFinite(value) ? value : undefined);
  const quota: LtxClaimQuota = {};
  const tier = num(raw.tier);
  if (tier !== undefined) quota.tier = tier;
  const used = num(raw.used);
  if (used !== undefined) quota.used = Math.max(0, used);
  const limit = num(raw.limit);
  if (limit !== undefined) quota.limit = Math.max(0, limit);
  let remaining = num(raw.remaining);
  if (remaining === undefined && limit !== undefined && used !== undefined) remaining = Math.max(0, limit - used);
  if (remaining !== undefined) quota.remaining = Math.max(0, remaining);
  if (typeof raw.day === "string" && raw.day.trim()) quota.day = raw.day.trim().slice(0, 32);
  const resetRaw = num(raw.resetAt);
  if (resetRaw !== undefined && resetRaw > 0) {
    quota.resetAt = resetRaw < 1_000_000_000_000 ? resetRaw * 1000 : resetRaw;
  }
  return Object.keys(quota).length > 0 ? quota : null;
}

function ltxPoolAccountQuota(row: LtxPoolAccountRow): LtxClaimQuota | null {
  const quota: LtxClaimQuota = {};
  if (typeof row.quota_tier === "number") quota.tier = row.quota_tier;
  if (typeof row.quota_used === "number") quota.used = row.quota_used;
  if (typeof row.quota_limit === "number") quota.limit = row.quota_limit;
  if (typeof row.quota_remaining === "number") quota.remaining = row.quota_remaining;
  if (row.quota_day) quota.day = row.quota_day;
  if (typeof row.quota_reset_at === "number" && row.quota_reset_at > 0) quota.resetAt = row.quota_reset_at;
  return Object.keys(quota).length > 0 ? quota : null;
}

function mergeLtxOutcomeQuota(out: LtxPoolOutcome, quota: LtxClaimQuota | null): void {
  if (!quota) return;
  if (!out.quota) {
    out.quota = { ...quota };
  } else {
    const prev = out.quota;
    out.quota = {
      ...prev,
      ...quota,
      resetAt: quota.resetAt ?? prev.resetAt,
      remaining: quota.remaining ?? prev.remaining,
      limit: quota.limit ?? prev.limit,
      used: quota.used ?? prev.used,
    };
  }
  if (typeof out.quota.remaining === "number" && out.quota.remaining <= 0) out.quotaEmpty = true;
}

function inspectLtxPoolErrorText(out: LtxPoolOutcome, raw: string): void {
  const text = raw.trim();
  if (!text) return;
  if (!out.error) out.error = text.slice(0, 160);
  if (/401|403|unauth|expired|session|登录|会话/i.test(text)) out.authFailed = true;
  if (/quota|limit|daily|exceeded|额度|配额/i.test(text)) out.quotaExceeded = true;
  else if (/rate|too many|429|频繁|稍后/i.test(text)) out.rateLimited = true;
}

function inspectLtxPoolEntry(out: LtxPoolOutcome, entry: unknown, isClaim: boolean): void {
  if (!isRecord(entry)) return;
  if (typeof entry.error === "string" && entry.error) inspectLtxPoolErrorText(out, entry.error);
  const status = typeof entry.status === "number" ? entry.status : 0;
  if (status === 401 || status === 403) out.authFailed = true;
  const data = isRecord(entry.data) ? entry.data : null;
  const quota = data ? ltxQuotaFromUnknown(data.quota) : null;
  if (quota) mergeLtxOutcomeQuota(out, quota);
  if (data && Array.isArray(data.results)) {
    for (const row of data.results) {
      if (isRecord(row) && typeof row.link === "string" && row.link.trim()) out.claimedCount += 1;
    }
  }
  if (data && typeof data.error === "string" && data.error.trim()) inspectLtxPoolErrorText(out, data.error);
  if (status === 429) {
    const quotaMessage = Boolean(data && typeof data.error === "string" && /quota|limit|daily|额度|配额/i.test(data.error));
    if (isClaim || quota || quotaMessage) out.quotaExceeded = true;
    else out.rateLimited = true;
  } else if (status >= 400) {
    if (!out.error) out.error = `HTTP_${status}`;
  }
}

function inspectLtxPoolOutcome(plan: LtxBrowserPlan, result: unknown): LtxPoolOutcome {
  const out: LtxPoolOutcome = {
    quota: null,
    quotaEmpty: false,
    quotaExceeded: false,
    rateLimited: false,
    authFailed: false,
    claimedCount: 0,
    error: "",
  };
  if (!isRecord(result)) return out;
  if (typeof result.error === "string" && result.error) inspectLtxPoolErrorText(out, result.error);
  if (typeof result.status === "number" && result.status >= 400) {
    if (result.status === 401 || result.status === 403) out.authFailed = true;
    else if (result.status === 429) out.rateLimited = true;
    else if (!out.error) out.error = `HTTP_${result.status}`;
  }
  const claimLike = plan.mode === "detail" || plan.mode === "exportFill" || plan.mode === "ops";
  if (isRecord(result.query)) inspectLtxPoolEntry(out, result.query, false);
  if (isRecord(result.claim)) inspectLtxPoolEntry(out, result.claim, true);
  if (Array.isArray(result.results)) {
    for (const entry of result.results) inspectLtxPoolEntry(out, entry, claimLike);
  }
  if (out.quota && typeof out.quota.remaining === "number" && out.quota.remaining <= 0) out.quotaEmpty = true;
  return out;
}

function ltxPoolEffectiveRemaining(row: LtxPoolQuotaRow, ts: number): number {
  const limit = typeof row.quota_limit === "number" && row.quota_limit > 0 ? row.quota_limit : LTX_POOL_DEFAULT_DAILY_LIMIT;
  if (row.status === "expired" || row.status === "invalid" || row.status === "disabled" || row.enabled === 0) return 0;
  if (row.status === "exhausted") {
    return row.quota_reset_at > 0 && row.quota_reset_at <= ts ? limit : 0;
  }
  if (row.quota_reset_at > 0 && row.quota_reset_at <= ts) return limit;
  if (typeof row.quota_remaining === "number") return Math.max(0, row.quota_remaining);
  return limit;
}

function summarizeLtxPoolRows(rows: LtxPoolQuotaRow[], ts: number): LtxClaimQuota & Record<string, unknown> {
  let total = rows.length;
  let usable = 0;
  let exhausted = 0;
  let expired = 0;
  let disabled = 0;
  let limit = 0;
  let remaining = 0;
  let nextReset = 0;
  let nextAvailable = 0;
  let maxTier = 0;
  for (const row of rows) {
    if (row.enabled === 0 || row.status === "disabled") { disabled += 1; continue; }
    if (row.status === "expired" || row.status === "invalid") { expired += 1; continue; }
    const rowLimit = typeof row.quota_limit === "number" && row.quota_limit > 0 ? row.quota_limit : LTX_POOL_DEFAULT_DAILY_LIMIT;
    limit += rowLimit;
    if (typeof row.quota_tier === "number" && row.quota_tier > maxTier) maxTier = row.quota_tier;
    const rem = ltxPoolEffectiveRemaining(row, ts);
    if (rem > 0 && row.cooldown_until <= ts) {
      usable += 1;
      remaining += rem;
    } else if (row.status === "rate_limited" && rem > 0 && row.cooldown_until > ts) {
      remaining += rem;
      if (!nextAvailable || row.cooldown_until < nextAvailable) nextAvailable = row.cooldown_until;
    } else {
      exhausted += 1;
      if (row.quota_reset_at > ts && (!nextReset || row.quota_reset_at < nextReset)) nextReset = row.quota_reset_at;
    }
  }
  const resetAt = nextAvailable && (!nextReset || nextAvailable < nextReset) ? nextAvailable : (nextReset || nextLtxQuotaResetAt(ts));
  return {
    tier: maxTier || 1,
    used: Math.max(0, limit - remaining),
    limit,
    remaining,
    day: ltxQuotaDay(ts),
    resetAt,
    pool: true,
    accounts_total: total,
    accounts_usable: usable,
    accounts_exhausted: exhausted,
    accounts_expired: expired,
    accounts_disabled: disabled,
    accounts_rate_limited: rows.filter((row) => row.enabled !== 0 && row.status === "rate_limited").length,
  };
}

async function getLtxPoolQuotaSummary(env: Bindings, ts = now()): Promise<LtxClaimQuota | null> {
  if (!ltxPoolEnabled(env)) return null;
  try {
    const res = await env.DB.prepare(
      `SELECT status, quota_tier, quota_used, quota_limit, quota_remaining, quota_day,
              quota_reset_at, cooldown_until, enabled
       FROM ltx_accounts`,
    ).all<LtxPoolQuotaRow>();
    const rows = res.results ?? [];
    if (rows.length === 0) return null;
    return summarizeLtxPoolRows(rows, ts);
  } catch (error) {
    console.warn("ltx pool quota summary skipped:", error instanceof Error ? error.message : String(error));
    return null;
  }
}

async function getLtxEffectiveQuota(
  env: Bindings,
  ts = now(),
  fallback: LtxClaimQuota | null = null,
): Promise<LtxClaimQuota | null> {
  if (ltxPoolEnabled(env)) {
    const pool = await getLtxPoolQuotaSummary(env, ts);
    if (pool) return pool;
  }
  if (fallback) return fallback;
  return getLtxClaimQuota(env.DB);
}

async function pickLtxPoolAccount(env: Bindings): Promise<LtxPoolAccountRow | null> {
  if (!ltxPoolEnabled(env)) return null;
  const ts = now();
  let row: LtxPoolAccountRow | null = null;
  try {
    row = await env.DB.prepare(
      `SELECT * FROM ltx_accounts
       WHERE enabled = 1
         AND status NOT IN ('invalid', 'expired', 'disabled')
         AND cooldown_until <= ?
         AND (
           status = 'active'
           OR status = 'rate_limited'
           OR (status = 'exhausted' AND quota_reset_at > 0 AND quota_reset_at <= ?)
         )
       ORDER BY CASE WHEN status = 'active' THEN 0 WHEN status = 'rate_limited' THEN 1 ELSE 2 END,
                last_used_at ASC, seq ASC
       LIMIT 1`,
    ).bind(ts, ts).first<LtxPoolAccountRow>();
  } catch (error) {
    console.warn("ltx pool pick skipped:", error instanceof Error ? error.message : String(error));
    return null;
  }
  if (!row) {
    // 表里完全没有账号时返回 null，让调用方回退 LTX_COOKIE；表里有账号但全部不可用则明确报错。
    try {
      const stats = await env.DB.prepare(
        `SELECT COUNT(*) AS total,
                SUM(CASE WHEN enabled = 1 AND status NOT IN ('expired', 'invalid', 'disabled') THEN 1 ELSE 0 END) AS healthy,
                SUM(CASE WHEN status = 'expired' OR status = 'invalid' THEN 1 ELSE 0 END) AS expired
         FROM ltx_accounts`,
      ).first<{ total: number; healthy: number | null; expired: number | null }>();
      const total = Number(stats?.total ?? 0);
      if (total === 0) return null;
      const healthy = Number(stats?.healthy ?? 0);
      const expired = Number(stats?.expired ?? 0);
      if (healthy <= 0 && expired >= total) throw new HttpError(503, "LTX_GATE_EXPIRED");
      throw new HttpError(429, "LTX_DAILY_QUOTA_EXCEEDED");
    } catch (error) {
      if (error instanceof HttpError) throw error;
      return null;
    }
  }
  const limit = typeof row.quota_limit === "number" && row.quota_limit > 0 ? row.quota_limit : LTX_POOL_DEFAULT_DAILY_LIMIT;
  const quotaExpired = row.quota_reset_at > 0 && row.quota_reset_at <= ts;
  const dayChanged = Boolean(row.quota_day) && row.quota_day !== ltxQuotaDay(ts) && row.quota_reset_at <= ts;
  try {
    if (row.status === "exhausted" || row.status === "rate_limited" || quotaExpired || dayChanged) {
      const resetAt = nextLtxQuotaResetAt(ts);
      const nextRemaining = quotaExpired || dayChanged || row.status === "exhausted" ? limit : (row.quota_remaining ?? limit);
      const nextUsed = quotaExpired || dayChanged || row.status === "exhausted" ? 0 : (row.quota_used ?? 0);
      const updated = await env.DB.prepare(
        `UPDATE ltx_accounts
         SET status = 'active', quota_limit = ?, quota_remaining = ?, quota_used = ?,
             quota_day = ?, quota_reset_at = ?, cooldown_until = 0,
             last_used_at = ?, last_checked_at = ?, updated_at = ?
         WHERE id = ?
         RETURNING *`,
      ).bind(limit, nextRemaining, nextUsed, ltxQuotaDay(ts), resetAt, ts, ts, ts, row.id).first<LtxPoolAccountRow>();
      if (updated) return updated;
    } else {
      const updated = await env.DB.prepare(
        `UPDATE ltx_accounts SET last_used_at = ?, last_checked_at = ?, updated_at = ? WHERE id = ? RETURNING *`,
      ).bind(ts, ts, ts, row.id).first<LtxPoolAccountRow>();
      if (updated) return updated;
    }
  } catch (error) {
    console.warn("ltx pool lease update skipped:", error instanceof Error ? error.message : String(error));
  }
  return row;
}

async function recordLtxPoolOutcome(env: Bindings, account: LtxPoolAccountRow, outcome: LtxPoolOutcome): Promise<void> {
  const ts = now();
  let status = account.status === "invalid" ? "active" : account.status;
  let quotaTier = account.quota_tier ?? outcome.quota?.tier ?? null;
  let quotaUsed = account.quota_used ?? null;
  let quotaLimit = account.quota_limit ?? outcome.quota?.limit ?? null;
  let quotaRemaining = account.quota_remaining ?? null;
  let quotaDay = account.quota_day || "";
  let quotaResetAt = account.quota_reset_at || 0;
  let cooldownUntil = 0;
  let failCount = account.fail_count || 0;
  let totalClaims = account.total_claims || 0;
  let lastError = account.last_error || "";

  if (outcome.quota) {
    if (typeof outcome.quota.tier === "number") quotaTier = outcome.quota.tier;
    if (typeof outcome.quota.used === "number") quotaUsed = outcome.quota.used;
    if (typeof outcome.quota.limit === "number") quotaLimit = outcome.quota.limit;
    if (typeof outcome.quota.remaining === "number") quotaRemaining = outcome.quota.remaining;
    if (outcome.quota.day) quotaDay = outcome.quota.day;
    if (outcome.quota.resetAt) quotaResetAt = outcome.quota.resetAt;
    else if (!quotaResetAt || quotaResetAt <= ts) quotaResetAt = nextLtxQuotaResetAt(ts);
  }
  if (outcome.claimedCount > 0) totalClaims += outcome.claimedCount;

  if (outcome.authFailed) {
    status = "expired";
    failCount += 1;
    lastError = "LTX_GATE_EXPIRED";
    if (!quotaResetAt) quotaResetAt = 0;
  } else if (outcome.quotaExceeded || outcome.quotaEmpty) {
    status = "exhausted";
    if (outcome.quotaExceeded) failCount += 1;
    if (typeof quotaLimit !== "number") quotaLimit = LTX_POOL_DEFAULT_DAILY_LIMIT;
    quotaRemaining = 0;
    quotaUsed = quotaLimit;
    if (!quotaResetAt || quotaResetAt <= ts) quotaResetAt = nextLtxQuotaResetAt(ts);
    quotaDay = quotaDay || ltxQuotaDay(ts);
    lastError = outcome.quotaExceeded ? "LTX_DAILY_QUOTA_EXCEEDED" : "";
  } else if (outcome.rateLimited) {
    status = "rate_limited";
    failCount += 1;
    cooldownUntil = ts + LTX_POOL_RATE_COOLDOWN_MS;
    lastError = "LTX_RATE_LIMITED";
  } else if (outcome.quota) {
    status = "active";
    failCount = 0;
    lastError = "";
    if (typeof quotaRemaining === "number" && quotaRemaining <= 0) {
      status = "exhausted";
      quotaUsed = quotaLimit ?? quotaUsed ?? LTX_POOL_DEFAULT_DAILY_LIMIT;
      if (!quotaResetAt || quotaResetAt <= ts) quotaResetAt = nextLtxQuotaResetAt(ts);
    }
  } else {
    // 请求成功但上游没有返回 quota，保持账号可用并清掉旧的瞬时错误。
    if (status === "active") {
      failCount = 0;
      lastError = "";
    }
  }

  try {
    await env.DB.prepare(
      `UPDATE ltx_accounts
       SET status = ?, quota_tier = ?, quota_used = ?, quota_limit = ?, quota_remaining = ?,
           quota_day = ?, quota_reset_at = ?, cooldown_until = ?, fail_count = ?,
           total_claims = ?, last_error = ?, last_checked_at = ?, updated_at = ?
       WHERE id = ?`,
    ).bind(
      status,
      quotaTier,
      quotaUsed,
      quotaLimit,
      quotaRemaining,
      quotaDay,
      quotaResetAt,
      cooldownUntil,
      failCount,
      totalClaims,
      lastError,
      ts,
      ts,
      account.id,
    ).run();
  } catch (error) {
    console.warn("ltx pool outcome persist skipped:", error instanceof Error ? error.message : String(error));
  }
}

type LtxGatedSession = {
  sid: string;
  key: CryptoKey;
  expiresAt: number;
  cookies: Record<string, string>;
};

const ltxGatedSessionCache = new Map<string, LtxGatedSession>();
const ltxGatedSessionPromises = new Map<string, Promise<LtxGatedSession>>();

async function establishLtxGatedSession(env: Bindings, cookieSource: string): Promise<LtxGatedSession> {
  const source = cookieSource.trim();
  if (!source) throw new HttpError(503, "LTX_GATE_NOT_CONFIGURED");
  const cached = ltxGatedSessionCache.get(source);
  if (cached && Date.now() < cached.expiresAt - 60_000) return cached;
  const pending = ltxGatedSessionPromises.get(source);
  if (pending) return pending;
  const promise = (async () => {
    const jar = parseCookieHeader(source);
    delete jar.ltx_crypto;
    const keyPair = (await crypto.subtle.generateKey(
      { name: "ECDH", namedCurve: "P-256" },
      true,
      ["deriveBits"],
    )) as CryptoKeyPair;
    const publicRaw = new Uint8Array(await (crypto.subtle as any).exportKey("raw", keyPair.publicKey));
    const response = await fetch(`${LTX_BASE_URL}/api/crypto/session`, {
      method: "POST",
      headers: {
        "user-agent": env.LTX_GATE_USER_AGENT?.trim() || LTX_GATE_UA_DEFAULT,
        "accept": "application/json, application/vnd.ltx.encrypted+json",
        "accept-language": "zh-CN,zh;q=0.9,ja;q=0.6,en;q=0.5",
        "content-type": "application/json",
        "origin": LTX_BASE_URL,
        "referer": `${LTX_BASE_URL}/`,
        "cookie": serializeCookieHeader(jar),
      },
      body: JSON.stringify({ v: 1, publicKey: b64uEncode(publicRaw) }),
    });
    absorbSetCookies(jar, response);
    if (!response.ok) {
      if (response.status === 401 || response.status === 403) throw new HttpError(503, "LTX_GATE_EXPIRED");
      if (response.status === 429) throw new HttpError(429, "LTX_RATE_LIMITED");
      throw new HttpError(502, `LTX_SESSION_HTTP_${response.status}`);
    }
    const data = await response.json() as Record<string, unknown>;
    const sid = typeof data.sid === "string" ? data.sid : "";
    const publicKey = typeof data.publicKey === "string" ? data.publicKey : "";
    const salt = typeof data.salt === "string" ? data.salt : "";
    if (!sid || !publicKey || !salt) throw new HttpError(502, "LTX_SESSION_INVALID");
    const rawExpires = typeof data.expiresAt === "number" ? data.expiresAt : 0;
    const expiresAt = rawExpires > 0 ? (rawExpires < 1_000_000_000_000 ? rawExpires * 1000 : rawExpires) : Date.now() + 30 * 60 * 1000;
    const peerKey = await crypto.subtle.importKey(
      "raw",
      b64uDecode(publicKey) as unknown as BufferSource,
      { name: "ECDH", namedCurve: "P-256" },
      false,
      [],
    );
    const shared = await crypto.subtle.deriveBits(
      { name: "ECDH", public: peerKey } as any,
      keyPair.privateKey,
      256,
    );
    const hkdfKey = await crypto.subtle.importKey("raw", shared, "HKDF", false, ["deriveBits"]);
    const keyBits = await crypto.subtle.deriveBits(
      {
        name: "HKDF",
        hash: "SHA-256",
        salt: b64uDecode(salt),
        info: new TextEncoder().encode(`ltx-api-response-v1:${sid}`),
      },
      hkdfKey,
      256,
    );
    const key = await crypto.subtle.importKey("raw", keyBits, { name: "AES-GCM" }, false, ["decrypt"]);
    const session: LtxGatedSession = { sid, key, expiresAt, cookies: jar };
    ltxGatedSessionCache.set(source, session);
    return session;
  })();
  ltxGatedSessionPromises.set(source, promise);
  try {
    return await promise;
  } finally {
    ltxGatedSessionPromises.delete(source);
  }
}

async function ltxGatedRequestOnce(
  env: Bindings,
  cookieSource: string,
  method: "GET" | "POST",
  pathWithQuery: string,
  bodyObj?: unknown,
  retryOnSession = true,
): Promise<Record<string, unknown>> {
  const session = await establishLtxGatedSession(env, cookieSource);
  const requestId = b64uEncode(crypto.getRandomValues(new Uint8Array(16)));
  const headers: Record<string, string> = {
    "user-agent": env.LTX_GATE_USER_AGENT?.trim() || LTX_GATE_UA_DEFAULT,
    "accept": "application/json, application/vnd.ltx.encrypted+json",
    "accept-language": "zh-CN,zh;q=0.9,ja;q=0.6,en;q=0.5",
    "origin": LTX_BASE_URL,
    "referer": `${LTX_BASE_URL}/`,
    "cookie": serializeCookieHeader(session.cookies),
    "X-LTX-Session": session.sid,
    "X-LTX-Request": requestId,
  };
  let bodyText: string | undefined;
  if (bodyObj !== undefined) {
    headers["content-type"] = "application/json";
    bodyText = JSON.stringify(bodyObj);
  }
  const response = await fetch(`${LTX_BASE_URL}${pathWithQuery}`, {
    method,
    headers,
    body: bodyText,
  });
  absorbSetCookies(session.cookies, response);
  if (response.status === 428 && retryOnSession) {
    ltxGatedSessionCache.delete(cookieSource);
    return ltxGatedRequestOnce(env, cookieSource, method, pathWithQuery, bodyObj, false);
  }
  if (response.status === 401 || response.status === 403) {
    ltxGatedSessionCache.delete(cookieSource);
    throw new HttpError(503, "LTX_GATE_EXPIRED");
  }
  if (response.status === 429) throw new HttpError(429, "LTX_RATE_LIMITED");
  if (!response.ok) throw new HttpError(502, `LTX_GATED_HTTP_${response.status}`);
  const contentType = (response.headers.get("content-type") ?? "").toLowerCase();
  if (!contentType.includes("application/vnd.ltx.encrypted+json")) {
    const parsed = await response.json().catch(() => null);
    if (!isRecord(parsed)) throw new HttpError(502, "LTX_GATED_BAD_JSON");
    return parsed;
  }
  const envelope = await response.json().catch(() => null);
  if (!isRecord(envelope)) throw new HttpError(502, "LTX_GATED_BAD_ENVELOPE");
  const iv = typeof envelope.iv === "string" ? b64uDecode(envelope.iv) : new Uint8Array();
  const combined = typeof envelope.body === "string" ? b64uDecode(envelope.body) : new Uint8Array();
  const encoding = typeof envelope.encoding === "string" ? envelope.encoding : "identity";
  const envelopeSid = typeof envelope.sid === "string" ? envelope.sid : session.sid;
  const envelopeRid = typeof envelope.rid === "string" ? envelope.rid : requestId;
  const aad = new TextEncoder().encode(JSON.stringify([
    "ltx-api-response-v1",
    envelopeSid,
    envelopeRid,
    method.toUpperCase(),
    pathWithQuery,
    response.status,
    encoding,
  ]));
  let plain: Uint8Array;
  try {
    plain = new Uint8Array(await crypto.subtle.decrypt(
      { name: "AES-GCM", iv, additionalData: aad, tagLength: 128 },
      session.key,
      combined,
    ));
  } catch {
    ltxGatedSessionCache.delete(cookieSource);
    if (retryOnSession) return ltxGatedRequestOnce(env, cookieSource, method, pathWithQuery, bodyObj, false);
    throw new HttpError(502, "LTX_GATED_DECRYPT_FAILED");
  }
  let output = plain;
  if (encoding === "gzip") {
    output = new Uint8Array(await new Response(
      new Blob([plain]).stream().pipeThrough(new DecompressionStream("gzip")),
    ).arrayBuffer());
  }
  const parsed = JSON.parse(new TextDecoder().decode(output)) as unknown;
  if (!isRecord(parsed)) throw new HttpError(502, "LTX_GATED_BAD_JSON");
  return parsed;
}

async function ltxGatedRequest(
  env: Bindings,
  method: "GET" | "POST",
  pathWithQuery: string,
  bodyObj?: unknown,
): Promise<Record<string, unknown>> {
  const isClaim = /\/resources\/claim\b/.test(pathWithQuery);
  const maxAttempts = ltxPoolEnabled(env) ? 6 : 1;
  let lastError: HttpError | null = null;
  for (let attempt = 0; attempt < maxAttempts; attempt += 1) {
    let account: LtxPoolAccountRow | null = null;
    let cookieSource = env.LTX_COOKIE?.trim() ?? "";
    if (ltxPoolEnabled(env)) {
      account = await pickLtxPoolAccount(env);
      if (account) cookieSource = account.cookie_header.trim();
      else if (!cookieSource) throw new HttpError(503, "LTX_GATE_NOT_CONFIGURED");
    }
    if (!cookieSource) throw new HttpError(503, "LTX_GATE_NOT_CONFIGURED");
    try {
      const data = await ltxGatedRequestOnce(env, cookieSource, method, pathWithQuery, bodyObj, true);
      if (account) {
        if (isClaim) {
          const outcome = inspectLtxPoolOutcome(
            { mode: "ops", ops: [{ method, path: pathWithQuery, body: bodyObj }] },
            { claim: { status: 200, data } },
          );
          await recordLtxPoolOutcome(env, account, outcome);
          if (outcome.authFailed || outcome.quotaExceeded || outcome.rateLimited) {
            lastError = outcome.authFailed
              ? new HttpError(503, "LTX_GATE_EXPIRED")
              : outcome.quotaExceeded
                ? new HttpError(429, "LTX_DAILY_QUOTA_EXCEEDED")
                : new HttpError(429, "LTX_RATE_LIMITED");
            continue;
          }
        } else if (typeof data.error === "string" && data.error) {
          const outcome = inspectLtxPoolOutcome({ mode: "ops", ops: [] }, { claim: { status: 200, data } });
          await recordLtxPoolOutcome(env, account, outcome);
          if (outcome.authFailed || outcome.rateLimited) {
            lastError = outcome.authFailed ? new HttpError(503, "LTX_GATE_EXPIRED") : new HttpError(429, "LTX_RATE_LIMITED");
            continue;
          }
        }
      }
      return data;
    } catch (error) {
      if (!(error instanceof HttpError) || !account) throw error;
      if (error.message === "LTX_GATE_EXPIRED") {
        await recordLtxPoolOutcome(env, account, {
          quota: null, quotaEmpty: false, quotaExceeded: false, rateLimited: false, authFailed: true, claimedCount: 0, error: "LTX_GATE_EXPIRED",
        });
        lastError = error;
        continue;
      }
      if (error.message === "LTX_RATE_LIMITED") {
        await recordLtxPoolOutcome(env, account, {
          quota: null, quotaEmpty: false, quotaExceeded: isClaim, rateLimited: !isClaim, authFailed: false, claimedCount: 0, error: "LTX_RATE_LIMITED",
        });
        lastError = isClaim ? new HttpError(429, "LTX_DAILY_QUOTA_EXCEEDED") : error;
        continue;
      }
      throw error;
    }
  }
  throw lastError ?? new HttpError(429, "LTX_DAILY_QUOTA_EXCEEDED");
}

// ---- LTX Browser Rendering gated executor ----
// Cloudflare Worker 直连 ltxlib 会被自定义域 WAF 拦截（cf_clearance 绑定出口 IP）。
// 用 Browser Rendering 的浏览器上下文携带 ltx_pass 过门并执行官方加密接口协议。

const LTX_BROWSER_MIN_LAUNCH_INTERVAL_MS = 20_000;
let ltxBrowserLastLaunchAt = 0;
let ltxBrowserChain: Promise<unknown> = Promise.resolve();
let ltxBrowserInteractivePending = 0;

type LtxBrowserPlan =
  | {
      mode: "items";
      startOffset: number;
      pageLimit: number;
      maxPages: number;
      knownCodes?: string[];
      queryEndpoint?: boolean;
      sortField?: string;
      sortDir?: "asc" | "desc";
    }
  | { mode: "ops"; ops: Array<{ method: "GET" | "POST"; path: string; body?: unknown }> }
  | { mode: "detail"; code: string; skipIds?: string[] }
  | { mode: "exportFill"; codes: string[] };

async function ltxBrowserEvaluateOnce(
  env: Bindings,
  plan: LtxBrowserPlan,
  cookieSource: string,
  options: { priority?: "interactive" | "background" } = {},
): Promise<any> {
  if (!env.BROWSER) throw new HttpError(503, "LTX_BROWSER_NOT_CONFIGURED");
  const jar = parseCookieHeader(cookieSource);
  if (!jar.ltx_pass) throw new HttpError(503, "LTX_GATE_NOT_CONFIGURED");
  const isBackground = options.priority === "background";
  if (isBackground) {
    // 后台 Cron 刷新礼让用户触发的详情/领取/目录请求，避免长分页任务长期占住 Puppeteer 队列。
    while (ltxBrowserInteractivePending > 0) {
      await new Promise((resolve) => setTimeout(resolve, 500));
    }
  } else {
    ltxBrowserInteractivePending += 1;
  }
  let release: () => void = () => undefined;
  const previous = ltxBrowserChain;
  ltxBrowserChain = new Promise<void>((resolve) => { release = resolve; });
  await previous.catch(() => undefined);
  try {
    // 浏览器实例是账号级并发额度：这里改为等待一个冷却窗口再启动，而不是直接返回 429。
    // 同时与 features.ts 的 Browser Rendering 内容队列共享账号级冷却窗口，避免两条链同时抢额度。
    const elapsed = Date.now() - ltxBrowserLastLaunchAt;
    if (elapsed < LTX_BROWSER_MIN_LAUNCH_INTERVAL_MS) {
      await new Promise((resolve) => setTimeout(resolve, LTX_BROWSER_MIN_LAUNCH_INTERVAL_MS - elapsed));
    }
    const accountWait = browserAccountReadyAt() + 4_000 - Date.now();
    if (accountWait > 0) {
      await new Promise((resolve) => setTimeout(resolve, accountWait));
    }
    ltxBrowserLastLaunchAt = Date.now();
    markBrowserAccountUse(ltxBrowserLastLaunchAt);
    reserveBrowserAccount(ltxBrowserLastLaunchAt + 8_000);
    let browser: any = null;
    let launchErrorText = "";
    for (let attempt = 0; attempt < 3; attempt += 1) {
      ltxBrowserLastLaunchAt = Date.now();
      try {
        browser = await puppeteer.launch(env.BROWSER);
        launchErrorText = "";
        break;
      } catch (error) {
        const message = error instanceof Error ? error.message : String(error);
        launchErrorText = message;
        if (attempt < 2 && /429|rate limit|too many/i.test(message)) {
          await new Promise((resolve) => setTimeout(resolve, 5000 * (attempt + 1)));
          continue;
        }
        break;
      }
    }
    if (!browser) {
      if (/429|rate limit|too many/i.test(launchErrorText)) throw new HttpError(429, "LTX_BROWSER_RATE_LIMITED");
      if (/time limit|daily|quota/i.test(launchErrorText)) throw new HttpError(429, "LTX_BROWSER_DAILY_LIMIT");
      throw new HttpError(502, "LTX_BROWSER_LAUNCH_FAILED");
    }
    try {
      const page = await browser.newPage();
      await page.setUserAgent(env.LTX_GATE_USER_AGENT?.trim() || LTX_GATE_UA_DEFAULT);
      await page.setExtraHTTPHeaders({ "accept-language": "zh-CN,zh;q=0.9,ja;q=0.6,en;q=0.5" });
      const poolCookies = [];
      for (const cookieName of ["ltx_pass", "ltx_u"]) {
        const value = jar[cookieName];
        if (!value) continue;
        poolCookies.push({
          name: cookieName,
          value,
          domain: "ltxlib.dpdns.org",
          path: "/",
          httpOnly: true,
          secure: true,
        });
      }
      await page.setCookie(...poolCookies);
      const nav = await page.goto(`${LTX_BASE_URL}/`, { waitUntil: "domcontentloaded", timeout: 30_000 });
      const navStatus = nav?.status?.() ?? 0;
      if (navStatus >= 400) throw new HttpError(502, `LTX_BROWSER_GATEWAY_${navStatus}`);
      const result = await page.evaluate(async (arg: any) => {
        const g: any = globalThis;
        const encoder = new TextEncoder();
        const decoder = new TextDecoder();
        const b64u = (bytes: Uint8Array): string => {
          let binary = "";
          for (let i = 0; i < bytes.length; i += 1) binary += String.fromCharCode(bytes[i]);
          return g.btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
        };
        const b64uDecode = (value: string): Uint8Array => {
          let normalized = value.replace(/-/g, "+").replace(/_/g, "/");
          normalized += "=".repeat((4 - (normalized.length % 4)) % 4);
          const binary = g.atob(normalized);
          const out = new Uint8Array(binary.length);
          for (let i = 0; i < binary.length; i += 1) out[i] = binary.charCodeAt(i);
          return out;
        };
        let genres: any = {};
        try {
          const initEl = g.document && g.document.getElementById ? g.document.getElementById("__LTX_INIT__") : null;
          const initText = initEl && initEl.textContent ? initEl.textContent : "";
          if (initText) {
            const parsedInit = JSON.parse(initText);
            if (parsedInit && parsedInit.firstPage && parsedInit.firstPage.genres) genres = parsedInit.firstPage.genres;
          }
        } catch {}
        let session: any = null;
        const establish = async () => {
          const keyPair = await g.crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, true, ["deriveBits"]);
          const publicRaw = new Uint8Array(await g.crypto.subtle.exportKey("raw", keyPair.publicKey));
          const response = await g.fetch("/api/crypto/session", {
            method: "POST",
            credentials: "same-origin",
            headers: {
              "accept": "application/json, application/vnd.ltx.encrypted+json",
              "content-type": "application/json",
            },
            body: JSON.stringify({ v: 1, publicKey: b64u(publicRaw) }),
          });
          if (!response.ok) throw new Error(`SESSION_HTTP_${response.status}`);
          const data = await response.json();
          const peer = await g.crypto.subtle.importKey("raw", b64uDecode(data.publicKey), { name: "ECDH", namedCurve: "P-256" }, false, []);
          const shared = await g.crypto.subtle.deriveBits({ name: "ECDH", public: peer }, keyPair.privateKey, 256);
          const baseKey = await g.crypto.subtle.importKey("raw", shared, "HKDF", false, ["deriveBits"]);
          const keyBits = await g.crypto.subtle.deriveBits({
            name: "HKDF",
            hash: "SHA-256",
            salt: b64uDecode(data.salt),
            info: encoder.encode(`ltx-api-response-v1:${data.sid}`),
          }, baseKey, 256);
          const aes = await g.crypto.subtle.importKey("raw", keyBits, { name: "AES-GCM" }, false, ["decrypt"]);
          session = { sid: data.sid, aes };
        };
        const request = async (method: string, path: string, bodyObj?: any): Promise<any> => {
          let attempt = 0;
          while (true) {
            if (!session) await establish();
            const rid = b64u(g.crypto.getRandomValues(new Uint8Array(16)));
            const headers: any = {
              "accept": "application/json, application/vnd.ltx.encrypted+json",
              "X-LTX-Session": session.sid,
              "X-LTX-Request": rid,
            };
            let body: string | undefined;
            if (bodyObj !== undefined) {
              headers["content-type"] = "application/json";
              body = JSON.stringify(bodyObj);
            }
            const response = await g.fetch(path, { method, headers, body, credentials: "same-origin" });
            if (response.status === 428 && attempt === 0) {
              attempt += 1;
              session = null;
              continue;
            }
            const contentType = String(response.headers.get("content-type") || "").toLowerCase();
            if (!contentType.includes("application/vnd.ltx.encrypted+json")) {
              const text = await response.text();
              let parsed: any = null;
              try { parsed = JSON.parse(text); } catch {}
              if (!response.ok) return { status: response.status, data: parsed, text: parsed ? undefined : text.slice(0, 200) };
              return { status: response.status, data: parsed, text: parsed ? undefined : text.slice(0, 200) };
            }
            const envelope = await response.json();
            const iv = b64uDecode(envelope.iv);
            const combined = b64uDecode(envelope.body);
            const encoding = envelope.encoding || "identity";
            const aad = encoder.encode(JSON.stringify([
              "ltx-api-response-v1",
              envelope.sid,
              envelope.rid,
              method.toUpperCase(),
              path,
              response.status,
              encoding,
            ]));
            const plain = await g.crypto.subtle.decrypt({ name: "AES-GCM", iv, additionalData: aad, tagLength: 128 }, session.aes, combined);
            let bytes = new Uint8Array(plain);
            if (encoding === "gzip") {
              const stream = new g.Blob([bytes]).stream().pipeThrough(new g.DecompressionStream("gzip"));
              bytes = new Uint8Array(await new g.Response(stream).arrayBuffer());
            }
            return { status: response.status, data: JSON.parse(decoder.decode(bytes)) };
          }
        };
        const resourcesOf = (target: any): any[] => {
          const own = Array.isArray(target && target.resources)
            ? target.resources.filter((entry: any) => entry && typeof entry.id === "string" && entry.id.trim())
            : [];
          if (own.length > 0) return own;
          const type = String(target && target.linkType || "").trim().toLowerCase();
          const id = target && typeof target.linkId === "string" ? target.linkId.trim() : "";
          if (!id || (type !== "magnet" && type !== "ed2k") || target.hasLink === false) return [];
          return [{
            id,
            type,
            name: target.linkName || "",
            size: Number(target.size || 0) || 0,
            pending: Boolean(target.linkPending),
            added_at: Number(target.added_at || 0) || 0,
          }];
        };
        if (arg.mode === "ops") {
          const results: any[] = [];
          for (const op of arg.ops) {
            try {
              results.push(await request(op.method, op.path, op.body));
            } catch (error) {
              results.push({ error: String(error) });
            }
          }
          return { results, genres };
        }
        if (arg.mode === "items") {
          const known = new Set((Array.isArray(arg.knownCodes) ? arg.knownCodes : [])
            .map((v: any) => String(v || "").toUpperCase())
            .filter((v: string) => Boolean(v)));
          const items: any[] = [];
          const newItems: any[] = [];
          const seenNew = new Set<string>();
          let offset = arg.startOffset || 0;
          let pages = 0;
          let total = 0;
          let snapshot = "";
          let updatedAt = 0;
          let done = false;
          const readMeta = (data: any) => {
            if (total <= 0) total = Number(data.total || data.catalogTotal || 0);
            if (!snapshot && typeof data.snapshot === "string") snapshot = data.snapshot;
            if (updatedAt <= 0) {
              const remoteUpdated = typeof data.updated_at === "number" ? data.updated_at : (typeof data.updatedAt === "number" ? data.updatedAt : 0);
              updatedAt = remoteUpdated > 0 && remoteUpdated < 1000000000000 ? remoteUpdated * 1000 : remoteUpdated;
            }
          };
          if (arg.queryEndpoint) {
            const metaRes = await request("GET", "/api/items?limit=1&offset=0");
            if (metaRes.status < 200 || metaRes.status >= 300 || !metaRes.data) {
              return { error: `ITEMS_META_HTTP_${metaRes.status}`, status: metaRes.status };
            }
            readMeta(metaRes.data);
            while (pages < arg.maxPages) {
              const res = await request("POST", "/api/items/query", {
                limit: arg.pageLimit,
                offset,
                status: "all",
                metadata: true,
                sort: { field: arg.sortField || "added", dir: arg.sortDir || "desc" },
              });
              if (res.status < 200 || res.status >= 300 || !res.data) {
                if (pages === 0) return { error: `ITEMS_QUERY_HTTP_${res.status}`, status: res.status };
                break;
              }
              const data = res.data;
              readMeta(data);
              const pageItems = Array.isArray(data.items) ? data.items : (Array.isArray(data.results) ? data.results : []);
              for (const item of pageItems) {
                if (items.length < 40) items.push(item);
                const code = String(item?.code || "").toUpperCase();
                if (code && !known.has(code) && !seenNew.has(code)) {
                  seenNew.add(code);
                  newItems.push(item);
                }
              }
              offset += pageItems.length;
              pages += 1;
              if (pageItems.length === 0) { done = true; break; }
              if (total > 0 && offset >= total) { done = true; break; }
            }
            return { total, snapshot, updatedAt, items, newItems, pages, nextOffset: offset, done, genres };
          }
          while (pages < arg.maxPages) {
            const path = `/api/items?limit=${arg.pageLimit}&offset=${offset}`;
            const res = await request("GET", path);
            if (res.status < 200 || res.status >= 300 || !res.data) {
              if (pages === 0) return { error: `ITEMS_HTTP_${res.status}`, status: res.status };
              break;
            }
            const data = res.data;
            readMeta(data);
            const pageItems = Array.isArray(data.items) ? data.items : [];
            for (const item of pageItems) {
              items.push(item);
              const code = String(item?.code || "").toUpperCase();
              if (code && !known.has(code) && !seenNew.has(code)) {
                seenNew.add(code);
                newItems.push(item);
              }
            }
            offset += pageItems.length;
            pages += 1;
            if (pageItems.length === 0) { done = true; break; }
            if (total > 0 && offset >= total) { done = true; break; }
          }
          return { total, snapshot, updatedAt, items, newItems, pages, nextOffset: offset, done, genres };
        }
        if (arg.mode === "exportFill") {
          const codes: string[] = Array.isArray(arg.codes) ? arg.codes.map((v: any) => String(v || "").trim()).filter(Boolean) : [];
          const query = await request("POST", "/api/items/query", { wantCodes: codes, status: "all", metadata: true, limit: Math.max(1, codes.length) });
          if (query.status < 200 || query.status >= 300 || !query.data) return { queryStatus: query.status, queryError: query.error || "", found: [], claim: null, claimCount: 0 };
          const rawItems = Array.isArray(query.data.items) ? query.data.items : (Array.isArray(query.data.results) ? query.data.results : []);
          const want = new Set(codes.map((v) => v.toUpperCase()));
          const claimItems: any[] = [];
          const found: any[] = [];
          for (const target of rawItems) {
            const code = String(target?.code || "").toUpperCase();
            if (!want.has(code)) continue;
            const resources = resourcesOf(target);
            found.push({ code, resources, raw: target });
            for (const entry of resources) {
              if (!entry || typeof entry.id !== "string") continue;
              const type = String(entry.type || "").toLowerCase();
              if (type !== "magnet" && type !== "ed2k") continue;
              claimItems.push({ code, resourceId: entry.id });
            }
          }
          let claim: any = null;
          if (claimItems.length > 0) {
            claim = await request("POST", "/api/resources/claim", { items: claimItems });
            if ([400, 413, 422].includes(Number(claim.status)) && claimItems.length > 20) {
              const mergedResults: any[] = [];
              let quota: any = null;
              let failure: any = null;
              for (let i = 0; i < claimItems.length; i += 20) {
                const chunk = claimItems.slice(i, i + 20);
                const part = await request("POST", "/api/resources/claim", { items: chunk });
                if (part.status >= 200 && part.status < 300 && part.data) {
                  if (Array.isArray(part.data.results)) mergedResults.push(...part.data.results);
                  if (part.data.quota) quota = part.data.quota;
                } else {
                  failure = part;
                  break;
                }
              }
              if (failure) claim = failure;
              else claim = { status: 200, data: { results: mergedResults, quota } };
            }
          }
          return { queryStatus: query.status, found, claim, claimCount: claimItems.length, genres };
        }
        if (arg.mode === "detail") {
          const query = await request("POST", "/api/items/query", { wantCodes: [arg.code], status: "all", metadata: true, limit: 5 });
          if (query.status < 200 || query.status >= 300 || !query.data) return { query, claim: null };
          const rawItems = Array.isArray(query.data.items) ? query.data.items : (Array.isArray(query.data.results) ? query.data.results : []);
          const target = rawItems.find((entry: any) => String(entry?.code || "").toUpperCase() === String(arg.code).toUpperCase());
          if (!target) return { query, claim: null, notFound: true };
          const skip = new Set<string>(arg.skipIds || []);
          const resources = resourcesOf(target);
          const claimItems: any[] = [];
          for (const entry of resources) {
            if (!entry || typeof entry.id !== "string") continue;
            const type = String(entry.type || "").toLowerCase();
            if (type !== "magnet" && type !== "ed2k") continue;
            if (skip.has(entry.id)) continue;
            claimItems.push({ code: arg.code, resourceId: entry.id });
          }
          let claim: any = null;
          if (claimItems.length > 0) {
            claim = await request("POST", "/api/resources/claim", { items: claimItems });
          }
          return { query, claim, targetCode: target.code, genres };
        }
        return { error: "UNKNOWN_MODE" };
      }, plan);
      return result;
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      console.error("ltx browser evaluate failed:", message);
      if (/429|rate limit|too many/i.test(message)) throw new HttpError(429, "LTX_BROWSER_RATE_LIMITED");
      if (/time limit|daily|quota|10 minutes|browser hours/i.test(message)) throw new HttpError(429, "LTX_BROWSER_DAILY_LIMIT");
      throw new HttpError(502, `LTX_BROWSER_FAILED:${message.slice(0, 160)}`);
    } finally {
      await browser.close().catch(() => undefined);
    }
  } finally {
    if (!isBackground) ltxBrowserInteractivePending = Math.max(0, ltxBrowserInteractivePending - 1);
    release();
  }
}

async function ltxBrowserEvaluate(
  env: Bindings,
  plan: LtxBrowserPlan,
  options: { priority?: "interactive" | "background" } = {},
): Promise<any> {
  const maxAttempts = ltxPoolEnabled(env) ? 6 : 1;
  let lastError: HttpError | null = null;
  for (let attempt = 0; attempt < maxAttempts; attempt += 1) {
    let account: LtxPoolAccountRow | null = null;
    let cookieSource = env.LTX_COOKIE?.trim() ?? "";
    if (ltxPoolEnabled(env)) {
      account = await pickLtxPoolAccount(env);
      if (account) cookieSource = account.cookie_header.trim();
      else if (!cookieSource) throw new HttpError(503, "LTX_GATE_NOT_CONFIGURED");
    }
    if (!cookieSource) throw new HttpError(503, "LTX_GATE_NOT_CONFIGURED");
    const result = await ltxBrowserEvaluateOnce(env, plan, cookieSource, options);
    if (!account) return result;
    const outcome = inspectLtxPoolOutcome(plan, result);
    await recordLtxPoolOutcome(env, account, outcome);
    if (outcome.authFailed || outcome.quotaExceeded || outcome.rateLimited) {
      lastError = outcome.authFailed
        ? new HttpError(503, "LTX_GATE_EXPIRED")
        : outcome.quotaExceeded
          ? new HttpError(429, "LTX_DAILY_QUOTA_EXCEEDED")
          : new HttpError(429, "LTX_RATE_LIMITED");
      if (attempt < maxAttempts - 1) continue;
      throw lastError;
    }
    return result;
  }
  throw lastError ?? new HttpError(429, "LTX_DAILY_QUOTA_EXCEEDED");
}

// ---- LTX catalog ----

type LtxResourceMeta = {
  id: string;
  name: string;
  type: "magnet" | "ed2k";
  size: number;
  pending: boolean;
  added_at: number;
};

type LtxClaimedLink = LtxResourceMeta & { link: string; claimed_at: number };

function parseLtxResourceMeta(raw: unknown): LtxResourceMeta[] {
  if (!Array.isArray(raw)) return [];
  const output: LtxResourceMeta[] = [];
  const seen = new Set<string>();
  for (const entry of raw) {
    if (!isRecord(entry)) continue;
    const id = typeof entry.id === "string" ? entry.id.trim() : "";
    const type = (typeof entry.type === "string" ? entry.type : "").trim().toLowerCase();
    if (!id || (type !== "magnet" && type !== "ed2k") || seen.has(id)) continue;
    seen.add(id);
    output.push({
      id: id.slice(0, 160),
      name: typeof entry.name === "string" ? entry.name.slice(0, 300) : "",
      type,
      size: typeof entry.size === "number" && Number.isFinite(entry.size) ? entry.size : 0,
      pending: Boolean(entry.pending),
      added_at: typeof entry.added_at === "number" && Number.isFinite(entry.added_at) ? entry.added_at : 0,
    });
    if (output.length >= 12) break;
  }
  return output;
}

/// 上游 /api/items/query 新版本把链接元数据从 resources[] 改为单资源字段：
/// hasLink / linkId / linkType / linkName / linkPending / size；这里统一合成为资源元数据数组，
/// 兼容旧版 resources[] 与新版 linkId 两种返回。
function parseLtxRawResourceMeta(raw: Record<string, unknown>): LtxResourceMeta[] {
  const list = parseLtxResourceMeta(raw.resources);
  if (list.length > 0) return list;
  if (raw.hasLink === false) return [];
  const id = typeof raw.linkId === "string" ? raw.linkId.trim() : "";
  const type = (typeof raw.linkType === "string" ? raw.linkType : "").trim().toLowerCase();
  if (!id || (type !== "magnet" && type !== "ed2k")) return [];
  return [{
    id: id.slice(0, 160),
    name: typeof raw.linkName === "string" ? raw.linkName.slice(0, 300) : "",
    type,
    size: typeof raw.size === "number" && Number.isFinite(raw.size) ? raw.size : 0,
    pending: Boolean(raw.linkPending),
    added_at: typeof raw.added_at === "number" && Number.isFinite(raw.added_at) ? raw.added_at : 0,
  }];
}

function parseLtxClaimedLinks(row: LtxItemRow): LtxClaimedLink[] {
  let parsed: unknown;
  try {
    parsed = JSON.parse(row.claimed_links_json ?? "[]");
  } catch {
    return [];
  }
  if (!Array.isArray(parsed)) return [];
  const output: LtxClaimedLink[] = [];
  for (const entry of parsed) {
    if (!isRecord(entry)) continue;
    const id = typeof entry.id === "string" ? entry.id : "";
    const link = typeof entry.link === "string" ? entry.link : "";
    const type = typeof entry.type === "string" && entry.type === "ed2k" ? "ed2k" : "magnet";
    if (!id || !link) continue;
    output.push({
      id,
      link,
      type,
      name: typeof entry.name === "string" ? entry.name : "",
      size: typeof entry.size === "number" ? entry.size : 0,
      pending: Boolean(entry.pending),
      added_at: typeof entry.added_at === "number" ? entry.added_at : 0,
      claimed_at: typeof entry.claimed_at === "number" ? entry.claimed_at : 0,
    });
  }
  return output;
}

function serializeLtxItem(row: LtxItemRow, origin = "") {
  const payloadRaw = parseJsonAny(row.payload_json);
  const payload = isRecord(payloadRaw) ? { ...payloadRaw } : payloadRaw;
  const meta = parseLtxResourceMeta((() => {
    try {
      return JSON.parse(row.resource_meta_json ?? "[]");
    } catch {
      return [];
    }
  })());
  const claimed = parseLtxClaimedLinks(row);
  const rawShot = isRecord(payloadRaw) && typeof payloadRaw.shot === "string" ? payloadRaw.shot.trim() : "";
  if (isRecord(payload)) {
    if (typeof payload.cover === "string") payload.cover = coverProxyUrl(payload.cover, origin, rawShot);
    if (typeof payload.shot === "string") payload.shot = coverProxyUrl(payload.shot, origin);
    payload.resources = claimed.length > 0
      ? claimed.map((entry) => ({
        id: entry.id,
        name: entry.name,
        type: entry.type,
        size: entry.size,
        pending: entry.pending,
        added_at: entry.added_at,
        link: entry.link,
        url: entry.link,
      }))
      : meta.map((entry) => ({
        id: entry.id,
        name: entry.name,
        type: entry.type,
        size: entry.size,
        pending: entry.pending,
        added_at: entry.added_at,
      }));
    payload.resource_count = claimed.length > 0 ? claimed.length : meta.length;
  }
  return {
    item_id: row.item_id,
    code: row.code,
    title: row.title,
    category: row.category,
    actresses: parseJsonArray(row.actresses_json),
    tags: parseJsonArray(row.tags_json),
    cover_url: coverProxyUrl(row.cover_url, origin, rawShot),
    detail_url: row.detail_url,
    magnet: row.magnet || claimed.find((entry) => entry.type === "magnet")?.link || "",
    ed2k: row.ed2k || claimed.find((entry) => entry.type === "ed2k")?.link || "",
    links_ready: Boolean(row.magnet || row.ed2k || claimed.length > 0),
    link_error: row.link_error ?? "",
    published_at: row.published_at,
    active: row.active,
    payload,
    created_at: row.created_at,
    updated_at: row.updated_at,
  };
}

function serializeLtxRun(row: LtxRunRow) {
  return {
    id: row.id,
    started_at: row.started_at,
    finished_at: row.finished_at,
    mode: row.mode,
    total: row.total,
    upserted: row.upserted,
    deactivated: row.deactivated,
    message: row.message,
  };
}

function parseLtxItemInput(raw: unknown, ts: number): LtxItemRow {
  if (!isRecord(raw)) throw new HttpError(400, "INVALID_ITEM");
  const itemId = parseLtxItemId(requiredString(raw, "item_id", 128));
  const code = optionalString(raw, "code", 64).toUpperCase();
  const title = requiredString(raw, "title", 500);
  const category = optionalString(raw, "category", 80);
  const actresses = parseStringArray(raw.actresses, "actresses", 80, 50);
  const tags = parseStringArray(raw.tags, "tags", 80, 50);
  const coverUrl = optionalString(raw, "cover_url", 1000);
  const detailUrl = optionalString(raw, "detail_url", 1000);
  const magnet = optionalString(raw, "magnet", 5000);
  const ed2k = optionalString(raw, "ed2k", 5000);
  const publishedAt = optionalTimestamp(raw.published_at, "published_at");
  const active = optionalBoolean(raw, "active", true) ? 1 : 0;
  const payload = parsePayload(raw.payload);
  return {
    item_id: itemId,
    code,
    title,
    category,
    actresses_json: JSON.stringify(actresses),
    tags_json: JSON.stringify(tags),
    cover_url: coverUrl,
    detail_url: detailUrl,
    magnet,
    ed2k,
    published_at: publishedAt,
    active,
    payload_json: payload.json,
    resource_meta_json: "[]",
    claimed_links_json: "[]",
    link_checked_at: 0,
    link_error: "",
    last_seen_at: 0,
    created_at: ts,
    updated_at: ts,
  };
}

function ltxItemUpsertStatement(db: D1Database, row: LtxItemRow): D1PreparedStatement {
  return db.prepare(
    `INSERT INTO ltx_items (
       item_id, code, title, category, actresses_json, tags_json, cover_url,
       detail_url, magnet, ed2k, published_at, active, payload_json,
       resource_meta_json, claimed_links_json, link_checked_at, link_error, last_seen_at,
       created_at, updated_at
     ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT(item_id) DO UPDATE SET
       code = excluded.code,
       title = excluded.title,
       category = excluded.category,
       actresses_json = excluded.actresses_json,
       tags_json = excluded.tags_json,
       cover_url = excluded.cover_url,
       detail_url = excluded.detail_url,
       magnet = CASE WHEN excluded.magnet <> '' THEN excluded.magnet ELSE ltx_items.magnet END,
       ed2k = CASE WHEN excluded.ed2k <> '' THEN excluded.ed2k ELSE ltx_items.ed2k END,
       published_at = excluded.published_at,
       active = excluded.active,
       payload_json = excluded.payload_json,
       resource_meta_json = CASE WHEN excluded.resource_meta_json <> '[]' THEN excluded.resource_meta_json ELSE ltx_items.resource_meta_json END,
       claimed_links_json = CASE WHEN excluded.claimed_links_json <> '[]' THEN excluded.claimed_links_json ELSE ltx_items.claimed_links_json END,
       link_checked_at = CASE WHEN excluded.link_checked_at > 0 THEN excluded.link_checked_at ELSE ltx_items.link_checked_at END,
       link_error = CASE WHEN excluded.link_error <> '' THEN excluded.link_error ELSE ltx_items.link_error END,
       last_seen_at = CASE WHEN excluded.last_seen_at > 0 THEN excluded.last_seen_at ELSE ltx_items.last_seen_at END,
       updated_at = CASE
         WHEN ltx_items.title IS NOT excluded.title
           OR ltx_items.category IS NOT excluded.category
           OR ltx_items.cover_url IS NOT excluded.cover_url
           OR ltx_items.detail_url IS NOT excluded.detail_url
           OR ltx_items.published_at IS NOT excluded.published_at
           OR ltx_items.active IS NOT excluded.active
           OR ltx_items.payload_json IS NOT excluded.payload_json
           OR ltx_items.resource_meta_json IS NOT excluded.resource_meta_json
         THEN excluded.updated_at
         ELSE ltx_items.updated_at
       END
     WHERE ltx_items.code IS NOT excluded.code
        OR ltx_items.title IS NOT excluded.title
        OR ltx_items.category IS NOT excluded.category
        OR ltx_items.actresses_json IS NOT excluded.actresses_json
        OR ltx_items.tags_json IS NOT excluded.tags_json
        OR ltx_items.cover_url IS NOT excluded.cover_url
        OR ltx_items.detail_url IS NOT excluded.detail_url
        OR (excluded.magnet <> '' AND ltx_items.magnet IS NOT excluded.magnet)
        OR (excluded.ed2k <> '' AND ltx_items.ed2k IS NOT excluded.ed2k)
        OR ltx_items.published_at IS NOT excluded.published_at
        OR ltx_items.active <> excluded.active
        OR ltx_items.payload_json IS NOT excluded.payload_json
        OR (excluded.resource_meta_json <> '[]' AND ltx_items.resource_meta_json IS NOT excluded.resource_meta_json)
        OR (excluded.claimed_links_json <> '[]' AND ltx_items.claimed_links_json IS NOT excluded.claimed_links_json)
        OR (excluded.link_checked_at > 0 AND ltx_items.link_checked_at IS NOT excluded.link_checked_at)
        OR (excluded.link_error <> '' AND ltx_items.link_error IS NOT excluded.link_error)
        OR ltx_items.updated_at IS NOT excluded.updated_at`,
  ).bind(
    row.item_id, row.code, row.title, row.category, row.actresses_json, row.tags_json,
    row.cover_url, row.detail_url, row.magnet, row.ed2k, row.published_at, row.active,
    row.payload_json, row.resource_meta_json ?? "[]", row.claimed_links_json ?? "[]",
    row.link_checked_at ?? 0, row.link_error ?? "", row.last_seen_at ?? 0,
    row.created_at, row.updated_at,
  );
}

function extractLtxFirstPage(html: string): Record<string, unknown> | null {
  let index = html.indexOf('id="__LTX_INIT__"');
  if (index < 0) index = html.indexOf("id='__LTX_INIT__'");
  if (index < 0) return null;
  const start = html.indexOf(">", index);
  if (start < 0) return null;
  const end = html.indexOf("</script>", start + 1);
  if (end < 0) return null;
  const jsonText = html.slice(start + 1, end).trim();
  let parsed: unknown;
  try {
    parsed = JSON.parse(jsonText);
  } catch {
    return null;
  }
  if (!isRecord(parsed) || !isRecord(parsed.firstPage)) return null;
  return parsed.firstPage;
}

function parseLtxSitemapCodes(xml: string): string[] {
  const codes: string[] = [];
  const seen = new Set<string>();
  const regex = /<loc>\s*https?:\/\/[^<>\s]+\/movie\/([^<\s]+)\s*<\/loc>/gi;
  for (let match = regex.exec(xml); match; match = regex.exec(xml)) {
    let raw = match[1].trim().replace(/&amp;/gi, "&");
    try {
      raw = decodeURIComponent(raw);
    } catch {
      // 保留原始编码
    }
    const code = raw.trim();
    if (!code || !LTX_ITEM_ID_RE.test(code) || seen.has(code)) continue;
    seen.add(code);
    codes.push(code);
    if (codes.length >= 50_000) break;
  }
  return codes;
}

function ltxGenreLabelMap(value: unknown): Record<string, string> {
  if (!isRecord(value)) return {};
  const map: Record<string, string> = {};
  for (const [key, entry] of Object.entries(value)) {
    if (!key.startsWith("c")) continue;
    if (Array.isArray(entry)) {
      const label = entry.find((item): item is string => typeof item === "string" && item.trim().length > 0);
      map[key] = label ? label.trim().slice(0, 80) : key;
    } else if (typeof entry === "string" && entry.trim()) {
      map[key] = entry.trim().slice(0, 80);
    }
  }
  return map;
}

function resolveLtxGenres(rawGenres: unknown, genreMap: Record<string, string>): string[] {
  if (!Array.isArray(rawGenres)) return [];
  const output: string[] = [];
  for (const entry of rawGenres) {
    if (typeof entry !== "string") continue;
    const rawKey = entry.trim();
    const mapped = genreMap[rawKey];
    // 站点 genres 映射偶尔缺失部分 cX=NN 键；不要把内部键名当作分类展示或入库。
    if (!mapped && /^c\d+=\d+$/i.test(rawKey)) continue;
    const label = (mapped ?? rawKey).trim().slice(0, 80);
    if (label && !output.includes(label)) output.push(label);
    if (output.length >= 50) break;
  }
  return output;
}

function ltxDmmCover(code: string): string {
  const match = /^([A-Za-z0-9]+)-?(\d+)$/.exec(code.trim());
  if (!match) return "";
  const prefix = match[1].toUpperCase();
  const number = match[2];
  const padded = number.padStart(5, "0");
  const lower = prefix.toLowerCase() + padded;
  let ids: string[];
  if (LTX_DMM_SERIES_ONE.has(prefix)) ids = [`1${lower}`];
  else if (LTX_DMM_SERIES_118.has(prefix)) ids = [`118${lower}`];
  else ids = [lower, `1${lower}`, `118${lower}`];
  return `https://pics.dmm.co.jp/digital/video/${ids[0]}/${ids[0]}pl.jpg`;
}

function ltxCoverUrl(rawCover: unknown, code: string): string {
  const raw = typeof rawCover === "string" ? rawCover.trim() : "";
  const lower = raw.toLowerCase();
  if (raw && !lower.includes("nowprinting") && !lower.includes("noimage") && !lower.includes("placeholder")) {
    return raw.slice(0, 1000);
  }
  return ltxDmmCover(code).slice(0, 1000);
}

function ltxTimestamp(raw: Record<string, unknown>): number | null {
  const added = raw.added_at;
  if (typeof added === "number" && Number.isFinite(added) && added > 0) {
    return Math.round(added > 1_000_000_000_000 ? added : added * 1000);
  }
  if (typeof added === "string") {
    if (/^\d+$/.test(added)) {
      const num = Number(added);
      if (Number.isFinite(num) && num > 0) return Math.round(num > 1_000_000_000_000 ? num : num * 1000);
    }
    const parsed = Date.parse(added);
    if (!Number.isNaN(parsed) && parsed > 0) return parsed;
  }
  if (typeof raw.date === "string" && raw.date.trim()) {
    const parsed = Date.parse(raw.date.trim());
    if (!Number.isNaN(parsed) && parsed > 0) return parsed;
  }
  return null;
}

function parseLtxRawItem(
  raw: unknown,
  genreMap: Record<string, string>,
  ts: number,
  provider = "ltx_public_ssr",
  lastSeenAt = 0,
): LtxItemRow | null {
  if (!isRecord(raw)) return null;
  const code = (typeof raw.code === "string" ? raw.code : "").trim();
  if (!code || !LTX_ITEM_ID_RE.test(code)) return null;
  const titleRaw = typeof raw.title === "string" ? raw.title.trim() : "";
  const titleZh = typeof raw.title_zh === "string" ? raw.title_zh.trim() : "";
  const displayTitle = (titleZh || titleRaw || code).slice(0, 500);
  const actresses = uniqueStrings(raw.actors, 80, 50);
  const genres = resolveLtxGenres(raw.genres, genreMap);
  const category = (genres[0] ?? "").slice(0, 80);
  const detailUrl = (typeof raw.url === "string" && raw.url.trim()
    ? raw.url.trim()
    : `${LTX_BASE_URL}/movie/${encodeURIComponent(code)}`).slice(0, 1000);
  let magnet = "";
  let ed2k = "";
  const consumeLink = (value: unknown) => {
    if (typeof value !== "string") return;
    const link = value.trim();
    if (!link) return;
    const lower = link.toLowerCase();
    if (lower.startsWith("magnet:") && !magnet) magnet = link.slice(0, 5000);
    else if (lower.startsWith("ed2k:") && !ed2k) ed2k = link.slice(0, 5000);
  };
  const resourceMeta = parseLtxRawResourceMeta(raw);
  if (Array.isArray(raw.resources)) {
    for (const entry of raw.resources) {
      if (isRecord(entry)) consumeLink(entry.link);
    }
  }
  consumeLink(raw.link);
  const safeRawPayload = parsePayload({
    title: titleRaw.slice(0, 500),
    title_zh: titleZh.slice(0, 500),
    actors: actresses,
    date: typeof raw.date === "string" ? raw.date.slice(0, 32) : "",
    maker: typeof raw.maker === "string" ? raw.maker.slice(0, 200) : "",
    score: typeof raw.score === "number" ? raw.score : 0,
    votes: typeof raw.votes === "number" ? raw.votes : 0,
    genres,
    url: detailUrl,
    cover: typeof raw.cover === "string" ? raw.cover.slice(0, 1000) : "",
    shot: typeof raw.shot === "string" ? raw.shot.slice(0, 1000) : "",
    added_at: raw.added_at ?? null,
    link: "",
    linkType: typeof raw.linkType === "string" ? raw.linkType.slice(0, 40) : "",
    size: typeof raw.size === "number" ? raw.size : 0,
    resources: resourceMeta,
    resource_count: resourceMeta.length,
    provider,
  });
  return {
    item_id: code,
    code,
    title: displayTitle,
    category,
    actresses_json: JSON.stringify(actresses),
    tags_json: JSON.stringify(genres),
    cover_url: ltxCoverUrl(raw.cover, code),
    detail_url: detailUrl,
    magnet,
    ed2k,
    published_at: ltxTimestamp(raw),
    active: 1,
    payload_json: safeRawPayload.json,
    resource_meta_json: JSON.stringify(resourceMeta),
    claimed_links_json: "[]",
    link_checked_at: 0,
    link_error: "",
    last_seen_at: lastSeenAt,
    created_at: ts,
    updated_at: ts,
  };
}

async function fetchLtxPublicPage(url: string, timeoutMs = 12_000): Promise<FetchTextResult> {
  return fetchText(url, {
    timeoutMs,
    headers: {
      "user-agent": BROWSER_UA,
      "accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
      "accept-language": "zh-CN,zh;q=0.9,ja;q=0.6,en;q=0.5",
    },
  });
}

async function fetchLtxHomeGenreMap(): Promise<Record<string, string>> {
  try {
    const res = await fetchLtxPublicPage(`${LTX_BASE_URL}/`, 12_000);
    if (res.status < 200 || res.status >= 300) return {};
    const firstPage = extractLtxFirstPage(res.text);
    return firstPage ? ltxGenreLabelMap(firstPage.genres) : {};
  } catch {
    return {};
  }
}

function parseLtxPageItems(html: string, ts: number, preferredCode?: string): LtxItemRow | null | "NO_INIT" {
  const firstPage = extractLtxFirstPage(html);
  if (!firstPage) return "NO_INIT";
  const rawItems = Array.isArray(firstPage.items) ? firstPage.items : [];
  const genreMap = ltxGenreLabelMap(firstPage.genres);
  let target: unknown = null;
  if (preferredCode) {
    target = rawItems.find((entry) => isRecord(entry) && entry.code === preferredCode) ?? null;
  }
  if (!target && rawItems.length > 0) target = rawItems[0];
  if (!target) return null;
  return parseLtxRawItem(target, genreMap, ts);
}

async function fetchLtxDetailItem(code: string, ts: number): Promise<LtxItemRow> {
  let result: FetchTextResult;
  try {
    result = await fetchLtxPublicPage(`${LTX_BASE_URL}/movie/${encodeURIComponent(code)}`, 12_000);
  } catch {
    throw new HttpError(502, "LTX_SOURCE_UNREACHABLE");
  }
  if (result.status === 404) throw new HttpError(404, "LTX_ITEM_NOT_FOUND");
  if (result.status < 200 || result.status >= 300) throw new HttpError(502, `LTX_HTTP_${result.status}`);
  const parsed = parseLtxPageItems(result.text, ts, code);
  if (parsed === "NO_INIT") throw new HttpError(502, "LTX_PAGE_WITHOUT_INIT");
  if (!parsed) throw new HttpError(404, "LTX_ITEM_NOT_FOUND");
  return parsed;
}

async function fetchLtxGatedItem(env: Bindings, code: string, ts: number, genreMap?: Record<string, string>): Promise<LtxItemRow> {
  const data = await ltxGatedRequest(env, "POST", "/api/items/query", {
    wantCodes: [code],
    status: "all",
    metadata: true,
    limit: 5,
  });
  const rawList: unknown[] = Array.isArray(data.items) ? data.items : (Array.isArray(data.results) ? data.results : []);
  const target = rawList.find((entry: unknown) => isRecord(entry) && String(entry.code ?? "").toUpperCase() === code.toUpperCase()) ?? null;
  if (!target) throw new HttpError(404, "LTX_ITEM_NOT_FOUND");
  const map = genreMap && Object.keys(genreMap).length > 0 ? genreMap : await fetchLtxHomeGenreMap();
  const row = parseLtxRawItem(target, map, ts, "ltx_gated_api", 0);
  if (!row) throw new HttpError(404, "LTX_ITEM_NOT_FOUND");
  return row;
}

async function fetchLtxGatedItemWithClaim(
  env: Bindings,
  code: string,
  ts: number,
  skipIds: string[],
): Promise<{ row: LtxItemRow; claimData: Record<string, unknown> | null; claimError: string }> {
  const result = await ltxBrowserEvaluate(env, { mode: "detail", code, skipIds });
  const query = result?.query;
  if (!query) throw new HttpError(502, "LTX_GATED_DETAIL_FAILED");
  if (query.error) throw new Error(String(query.error));
  if (query.status === 401 || query.status === 403) throw new HttpError(503, "LTX_GATE_EXPIRED");
  if (query.status === 429) throw new HttpError(429, "LTX_RATE_LIMITED");
  if (query.status < 200 || query.status >= 300) throw new HttpError(502, `LTX_GATED_HTTP_${query.status}`);
  if (result.notFound) throw new HttpError(404, "LTX_ITEM_NOT_FOUND");
  const data = isRecord(query.data) ? query.data : {};
  const rawList: unknown[] = Array.isArray(data.items) ? data.items : (Array.isArray(data.results) ? data.results : []);
  const target = rawList.find((entry: unknown) => isRecord(entry) && String(entry.code ?? "").toUpperCase() === code.toUpperCase()) ?? null;
  if (!target) throw new HttpError(404, "LTX_ITEM_NOT_FOUND");
  const genreMap = ltxGenreLabelMap(result.genres);
  const row = parseLtxRawItem(target, genreMap, ts, "ltx_gated_api", 0);
  if (!row) throw new HttpError(404, "LTX_ITEM_NOT_FOUND");
  let claimData: Record<string, unknown> | null = null;
  let claimError = "";
  const claim = result.claim;
  if (claim) {
    if (claim.error) {
      const message = String(claim.error);
      claimError = /rate|too many|429/i.test(message) ? "LTX_BROWSER_RATE_LIMITED" : "LTX_CLAIM_FAILED";
    } else if (claim.status === 429) {
      claimError = "LTX_DAILY_QUOTA_EXCEEDED";
    } else if (claim.status === 401 || claim.status === 403) {
      claimError = "LTX_GATE_EXPIRED";
    } else if (claim.status < 200 || claim.status >= 300) {
      claimError = `LTX_CLAIM_HTTP_${claim.status}`;
    } else if (isRecord(claim.data)) {
      claimData = claim.data as Record<string, unknown>;
    }
  }
  return { row, claimData, claimError };
}

async function getLtxCatalogState(db: D1Database): Promise<LtxCatalogStateRow | null> {
  return db.prepare("SELECT * FROM ltx_catalog_state WHERE id = 1").first<LtxCatalogStateRow>();
}

async function saveLtxCatalogState(db: D1Database, codes: string[], ts: number): Promise<void> {
  // 公开页同步只补充番号清单；不覆盖 gated 全量同步时间，避免打断实时刷新判断。
  await db.prepare(
    `INSERT INTO ltx_catalog_state (id, codes_json, total, synced_at, source_updated_at)
     VALUES (1, ?, ?, ?, ?)
     ON CONFLICT(id) DO UPDATE SET
       codes_json = CASE WHEN excluded.total >= ltx_catalog_state.total THEN excluded.codes_json ELSE ltx_catalog_state.codes_json END,
       total = CASE WHEN excluded.total >= ltx_catalog_state.total THEN excluded.total ELSE ltx_catalog_state.total END,
       source_updated_at = CASE WHEN excluded.total >= ltx_catalog_state.total THEN excluded.source_updated_at ELSE ltx_catalog_state.source_updated_at END`,
  ).bind(JSON.stringify(codes), codes.length, ts, ts).run();
}

type LtxPublicSyncResult = {
  run: LtxRunRow | null;
  sitemap_codes: number;
  homepage_items: number;
  details_fetched: number;
  upserted: number;
  catalog_total: number;
  active_items: number;
  sitemap_ok: boolean;
  homepage_ok: boolean;
};

async function syncLtxPublic(
  env: Bindings,
  options: { fetchDetails?: boolean; maxDetails?: number } = {},
): Promise<LtxPublicSyncResult> {
  const startedAt = now();
  const fetchDetails = options.fetchDetails ?? false;
  const maxDetails = Math.min(20, Math.max(0, options.maxDetails ?? 0));
  const [sitemapRes, homeRes] = await Promise.allSettled([
    fetchLtxPublicPage(`${LTX_BASE_URL}/sitemap.xml`, 15_000),
    fetchLtxPublicPage(`${LTX_BASE_URL}/`, 15_000),
  ]);
  const sitemapResult = sitemapRes.status === "fulfilled" && sitemapRes.value.status >= 200 && sitemapRes.value.status < 300
    ? sitemapRes.value
    : null;
  const homeResult = homeRes.status === "fulfilled" && homeRes.value.status >= 200 && homeRes.value.status < 300
    ? homeRes.value
    : null;
  const sitemapCodes = sitemapResult ? parseLtxSitemapCodes(sitemapResult.text) : [];
  const homeFirstPage = homeResult ? extractLtxFirstPage(homeResult.text) : null;
  const genreMap = homeFirstPage ? ltxGenreLabelMap(homeFirstPage.genres) : {};
  const rawHomeItems = homeFirstPage && Array.isArray(homeFirstPage.items) ? homeFirstPage.items : [];
  const homeRows = new Map<string, LtxItemRow>();
  for (const raw of rawHomeItems) {
    const row = parseLtxRawItem(raw, genreMap, startedAt);
    if (row) homeRows.set(row.item_id, row);
  }
  if (!sitemapResult && !homeResult) {
    throw new HttpError(502, "LTX_SYNC_FAILED");
  }
  if (!sitemapResult && homeRows.size === 0) {
    throw new HttpError(502, "LTX_SYNC_FAILED");
  }
  const homeCodes = Array.from(homeRows.keys());
  const seenCodes = new Set<string>();
  const codes: string[] = [];
  for (const code of [...sitemapCodes, ...homeCodes]) {
    if (!seenCodes.has(code)) {
      seenCodes.add(code);
      codes.push(code);
    }
  }
  const existingState = await getLtxCatalogState(env.DB);
  if (!sitemapResult && existingState) {
    try {
      const previous = JSON.parse(existingState.codes_json) as unknown;
      if (Array.isArray(previous)) {
        for (const code of previous) {
          if (typeof code === "string" && LTX_ITEM_ID_RE.test(code) && !seenCodes.has(code)) {
            seenCodes.add(code);
            codes.push(code);
          }
        }
      }
    } catch {
      // 忽略旧快照解析失败
    }
  }

  const rows = new Map(homeRows);
  let detailsFetched = 0;
  if (fetchDetails && maxDetails > 0) {
    const cachedRows = await env.DB.prepare("SELECT item_id FROM ltx_items").all<{ item_id: string }>();
    const cached = new Set((cachedRows.results ?? []).map((row) => row.item_id));
    const candidates = codes.filter((code) => !cached.has(code) && !rows.has(code)).slice(0, maxDetails);
    for (const code of candidates) {
      try {
        const detail = await fetchLtxDetailItem(code, now());
        rows.set(detail.item_id, detail);
        detailsFetched += 1;
      } catch {
        // 单条详情失败不影响整体同步
      }
    }
  }

  const rowList = Array.from(rows.values());
  if (rowList.length > 0) {
    await runBatched(env.DB, rowList.map((row) => ltxItemUpsertStatement(env.DB, row)));
  }
  if (sitemapResult || !existingState) {
    await saveLtxCatalogState(env.DB, codes, startedAt);
  }
  const finishedAt = now();
  const message = [
    `sitemap=${sitemapCodes.length}`,
    `homepage=${homeRows.size}`,
    `details=${detailsFetched}`,
    sitemapResult ? "sitemap_ok" : "sitemap_failed",
    homeResult ? "homepage_ok" : "homepage_failed",
  ].join(" ");
  const run = await env.DB.prepare(
    `INSERT INTO ltx_sync_runs (started_at, finished_at, mode, total, upserted, deactivated, message)
     VALUES (?, ?, ?, ?, ?, ?, ?)
     RETURNING *`,
  ).bind(startedAt, finishedAt, "public_sync", rowList.length, rowList.length, 0, message).first<LtxRunRow>();
  const activeRow = await env.DB.prepare(
    "SELECT COUNT(*) AS count FROM ltx_items WHERE active = 1",
  ).first<{ count: number }>();
  return {
    run,
    sitemap_codes: sitemapCodes.length,
    homepage_items: homeRows.size,
    details_fetched: detailsFetched,
    upserted: rowList.length,
    catalog_total: codes.length,
    active_items: activeRow?.count ?? 0,
    sitemap_ok: Boolean(sitemapResult),
    homepage_ok: Boolean(homeResult),
  };
}

// ---- LTX gated live sync ----

function hasLtxGate(env: Bindings): boolean {
  return Boolean(env.LTX_COOKIE?.trim() || ltxPoolEnabled(env));
}

type LtxGatedSyncResult = {
  complete: boolean;
  total: number;
  offset: number;
  pages: number;
  upserted: number;
  deactivated: number;
  active_items: number;
  snapshot: string;
  source_updated_at: number;
  message: string;
};

let ltxGatedSyncPromise: Promise<LtxGatedSyncResult> | null = null;

function ltxWritePaused(env: Bindings): boolean {
  const raw = env.LTX_D1_PAUSE_UNTIL?.trim();
  if (!raw) return false;
  const until = Date.parse(raw);
  return Number.isFinite(until) && Date.now() < until;
}

function ltxSyncActive(env: Bindings, state: LtxCatalogStateRow | null): boolean {
  if (!state || !(Number(state.sync_marker ?? 0) > 0)) return false;
  if (ltxWritePaused(env)) return false;
  return Date.now() - Number(state.sync_started_at ?? 0) < 30 * 60 * 1000;
}

// ---- LTX live head snapshot (KV) ----
// 上游目录总数与最新条目与 D1 全量对账解耦：即使 D1 写暂停或全量对账未完成，也先把源站最新头部写入 KV 供读接口合并。

const LTX_LIVE_HEAD_KEY = "ltx:live:head:v2";
const LTX_LIVE_HEAD_MAX_PAGES = 6;
const LTX_LIVE_HEAD_REFRESH_MS = 3 * 60 * 1000;
// Cron 只做低频兜底刷新；用户打开 LTX 时 /api/ltx/items 首页会按 3 分钟新鲜度触发轻量刷新。
const LTX_CRON_HEAD_REFRESH_MS = 30 * 60 * 1000;

type LtxLiveHead = {
  version: 1;
  fetched_at: number;
  remote_total: number;
  snapshot: string;
  source_updated_at: number;
  pages: number;
  items: LtxItemRow[];
};

function normalizeLtxLiveHead(raw: unknown): LtxLiveHead | null {
  if (!isRecord(raw)) return null;
  const itemsRaw = Array.isArray(raw.items) ? raw.items : [];
  const items: LtxItemRow[] = [];
  for (const entry of itemsRaw) {
    if (!isRecord(entry)) continue;
    const itemId = typeof entry.item_id === "string" ? entry.item_id : "";
    if (!itemId) continue;
    items.push(entry as unknown as LtxItemRow);
  }
  const fetchedAt = Number(raw.fetched_at || 0);
  const remoteTotal = Number(raw.remote_total || 0);
  if (!items.length && !(fetchedAt > 0)) return null;
  return {
    version: 1,
    fetched_at: fetchedAt,
    remote_total: remoteTotal,
    snapshot: typeof raw.snapshot === "string" ? raw.snapshot : "",
    source_updated_at: Number(raw.source_updated_at || 0),
    pages: Number(raw.pages || 0),
    items,
  };
}

async function readLtxLiveHead(env: Bindings): Promise<LtxLiveHead | null> {
  if (!env.LTX_CACHE) return null;
  try {
    const raw = await env.LTX_CACHE.get(LTX_LIVE_HEAD_KEY, { type: "json" });
    return normalizeLtxLiveHead(raw);
  } catch {
    return null;
  }
}

async function writeLtxLiveHead(env: Bindings, head: LtxLiveHead): Promise<void> {
  if (!env.LTX_CACHE) return;
  await env.LTX_CACHE.put(LTX_LIVE_HEAD_KEY, JSON.stringify(head), { expirationTtl: 7 * 24 * 60 * 60 });
}

async function fetchLtxLiveHeadFromBrowser(
  env: Bindings,
  knownCodes: string[],
  priority: "interactive" | "background" = "interactive",
): Promise<LtxLiveHead> {
  if (!hasLtxGate(env)) throw new HttpError(503, "LTX_GATE_NOT_CONFIGURED");
  if (!env.BROWSER) throw new HttpError(503, "LTX_BROWSER_NOT_CONFIGURED");
  const ts = now();
  const known = Array.from(new Set(knownCodes.map((code) => String(code || "").trim().toUpperCase()).filter(Boolean)));
  const result = await ltxBrowserEvaluate(env, {
    mode: "items",
    startOffset: 0,
    pageLimit: 100,
    maxPages: LTX_LIVE_HEAD_MAX_PAGES,
    knownCodes: known,
    queryEndpoint: true,
    sortField: "added",
    sortDir: "desc",
  }, { priority });
  if (result.error) throw new HttpError(502, String(result.error));
  const rawNew = Array.isArray(result.newItems) ? result.newItems : [];
  const genreMap = ltxGenreLabelMap(result.genres);
  const rows: LtxItemRow[] = [];
  const seen = new Set<string>();
  for (const raw of rawNew) {
    const row = parseLtxRawItem(raw, genreMap, ts, "ltx_live_head", 0);
    if (!row || seen.has(row.item_id)) continue;
    seen.add(row.item_id);
    rows.push(row);
  }
  const sourceTotal = Number(result.total || 0);
  const remoteTotal = sourceTotal > 0 ? sourceTotal : known.length + rows.length;
  return {
    version: 1,
    fetched_at: ts,
    remote_total: remoteTotal,
    snapshot: typeof result.snapshot === "string" ? result.snapshot : "",
    source_updated_at: Number(result.updatedAt || 0) || ts,
    pages: Number(result.pages || 0),
    items: rows,
  };
}

function ltxLiveHeadFresh(live: LtxLiveHead | null, ts = now(), maxAgeMs = LTX_LIVE_HEAD_REFRESH_MS): boolean {
  return Boolean(live && live.fetched_at > 0 && ts - live.fetched_at < maxAgeMs);
}

function ltxLiveNewOverlay(live: LtxLiveHead | null): LtxItemRow[] {
  if (!live) return [];
  return live.items.filter((row) => row && row.item_id);
}

async function loadLtxExistingItemIds(db: D1Database, itemIds: string[]): Promise<Set<string>> {
  const out = new Set<string>();
  const unique = Array.from(new Set(itemIds.map((id) => id.trim().toUpperCase()).filter(Boolean)));
  for (let i = 0; i < unique.length; i += 50) {
    const chunk = unique.slice(i, i + 50);
    const placeholders = chunk.map(() => "?").join(",");
    const res = await db.prepare(`SELECT item_id FROM ltx_items WHERE item_id IN (${placeholders})`)
      .bind(...chunk).all<{ item_id: string }>();
    for (const row of res.results ?? []) out.add(String(row.item_id || "").toUpperCase());
  }
  return out;
}

async function getLtxSeenState(db: D1Database): Promise<{ marker: number; codes: string[] }> {
  try {
    const row = await db.prepare("SELECT value FROM app_config WHERE key = 'ltx.sync.seen'").first<{ value: string }>();
    if (!row) return { marker: 0, codes: [] };
    const parsed = JSON.parse(row.value) as unknown;
    if (!isRecord(parsed)) return { marker: 0, codes: [] };
    const codesRaw = Array.isArray(parsed.codes) ? parsed.codes : [];
    return {
      marker: Number(parsed.marker ?? 0),
      codes: codesRaw.filter((item): item is string => typeof item === "string"),
    };
  } catch {
    return { marker: 0, codes: [] };
  }
}

async function saveLtxSeenState(db: D1Database, marker: number, codes: string[], ts: number): Promise<void> {
  await db.prepare(
    `INSERT INTO app_config (key, value, updated_at) VALUES ('ltx.sync.seen', ?, ?)
     ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at`,
  ).bind(JSON.stringify({ marker, codes }), ts).run();
}

async function getLtxAppConfigNumber(db: D1Database, key: string): Promise<number> {
  try {
    const row = await db.prepare("SELECT value FROM app_config WHERE key = ?").bind(key).first<{ value: string }>();
    const value = Number(row?.value ?? 0);
    return Number.isFinite(value) ? value : 0;
  } catch {
    return 0;
  }
}

async function setLtxAppConfigNumber(db: D1Database, key: string, value: number, ts: number): Promise<void> {
  await db.prepare(
    `INSERT INTO app_config (key, value, updated_at) VALUES (?, ?, ?)
     ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at`,
  ).bind(key, String(value), ts).run();
}

async function refreshLtxHeadFromBrowser(
  env: Bindings,
  priority: "interactive" | "background" = "interactive",
): Promise<{
  total: number;
  remote_total: number;
  snapshot: string;
  fetched_items: number;
  upserted: number;
  source_updated_at: number;
  live_items: number;
  d1_write_paused: boolean;
  d1_upserted: number;
  d1_error?: string;
}> {
  if (!hasLtxGate(env)) throw new HttpError(503, "LTX_GATE_NOT_CONFIGURED");
  const ts = now();
  const state = await getLtxCatalogState(env.DB);
  let stateCodes: string[] = [];
  if (state) {
    try {
      const parsed = JSON.parse(state.codes_json) as unknown;
      if (Array.isArray(parsed)) stateCodes = parsed.filter((item): item is string => typeof item === "string");
    } catch {
      stateCodes = [];
    }
  }
  const previous = await readLtxLiveHead(env);
  const previousItems = previous?.items ?? [];
  const knownCodes = new Set<string>();
  for (const code of stateCodes) knownCodes.add(code.toUpperCase());
  for (const row of previousItems) knownCodes.add(row.item_id.toUpperCase());
  const fetched = await fetchLtxLiveHeadFromBrowser(env, Array.from(knownCodes), priority);
  // 合并上次未落 D1 的覆盖层与本次新发现条目；按 added 倒序的新条目在前，保留上次条目兜底。
  const mergedMap = new Map<string, LtxItemRow>();
  for (const row of fetched.items) mergedMap.set(row.item_id.toUpperCase(), row);
  for (const row of previousItems) {
    const code = row.item_id.toUpperCase();
    if (!mergedMap.has(code)) mergedMap.set(code, row);
  }
  const merged = Array.from(mergedMap.values());
  const existing = await loadLtxExistingItemIds(env.DB, merged.map((row) => row.item_id));
  const pending = merged.filter((row) => !existing.has(row.item_id.toUpperCase()));
  const live: LtxLiveHead = { ...fetched, items: pending };
  await writeLtxLiveHead(env, live);
  const total = fetched.remote_total;
  const snapshot = fetched.snapshot;
  const sourceUpdatedAt = fetched.source_updated_at || ts;
  const paused = ltxWritePaused(env);
  if (paused) {
    return {
      total,
      remote_total: total,
      snapshot,
      fetched_items: fetched.items.length,
      upserted: 0,
      source_updated_at: sourceUpdatedAt,
      live_items: pending.length,
      d1_write_paused: true,
      d1_upserted: 0,
    };
  }
  let upserted = 0;
  let d1Error = "";
  try {
    if (pending.length > 0) {
      await runBatched(env.DB, pending.map((row) => ltxItemUpsertStatement(env.DB, row)));
      upserted = pending.length;
    }
    const mergedCodes = Array.from(new Set([...stateCodes, ...pending.map((row) => row.item_id.toUpperCase())]));
    const codesChanged = mergedCodes.length !== stateCodes.length;
    if (!state) {
      await env.DB.prepare(
        `INSERT INTO ltx_catalog_state (id, codes_json, total, synced_at, source_updated_at, snapshot, updated_at)
         VALUES (1, ?, ?, ?, ?, ?, ?)`,
      ).bind(JSON.stringify(mergedCodes), total, ts, sourceUpdatedAt, snapshot, sourceUpdatedAt).run();
    } else if (codesChanged) {
      await env.DB.prepare(
        `UPDATE ltx_catalog_state SET
           codes_json = ?, total = ?, snapshot = CASE WHEN ? <> '' THEN ? ELSE snapshot END,
           source_updated_at = CASE WHEN ? > source_updated_at THEN ? ELSE source_updated_at END,
           updated_at = CASE WHEN ? > updated_at THEN ? ELSE updated_at END, synced_at = ?
         WHERE id = 1`,
      ).bind(JSON.stringify(mergedCodes), total, snapshot, snapshot, sourceUpdatedAt, sourceUpdatedAt, sourceUpdatedAt, sourceUpdatedAt, ts).run();
    } else {
      await env.DB.prepare(
        `UPDATE ltx_catalog_state SET
           total = ?, snapshot = CASE WHEN ? <> '' THEN ? ELSE snapshot END,
           source_updated_at = CASE WHEN ? > source_updated_at THEN ? ELSE source_updated_at END,
           updated_at = CASE WHEN ? > updated_at THEN ? ELSE updated_at END, synced_at = ?
         WHERE id = 1`,
      ).bind(total, snapshot, snapshot, sourceUpdatedAt, sourceUpdatedAt, sourceUpdatedAt, sourceUpdatedAt, ts).run();
    }
    await setLtxAppConfigNumber(env.DB, "ltx.head.refreshed_at", ts, ts);
    // 已写入 D1 的条目不再留在 KV 覆盖层，避免读接口重复计数。
    await writeLtxLiveHead(env, { ...live, items: [] });
  } catch (error) {
    d1Error = error instanceof Error ? error.message.slice(0, 160) : String(error);
    console.error("ltx head d1 persist failed (live KV already updated):", d1Error);
  }
  return {
    total,
    remote_total: total,
    snapshot,
    fetched_items: fetched.items.length,
    upserted,
    source_updated_at: sourceUpdatedAt,
    live_items: d1Error ? pending.length : 0,
    d1_write_paused: false,
    d1_upserted: upserted,
    ...(d1Error ? { d1_error: d1Error } : {}),
  };
}

async function syncLtxGatedStep(
  env: Bindings,
  options: { maxPages?: number; restart?: boolean } = {},
): Promise<LtxGatedSyncResult> {
  if (!hasLtxGate(env)) throw new HttpError(503, "LTX_GATE_NOT_CONFIGURED");
  if (ltxWritePaused(env)) throw new HttpError(503, "D1_DAILY_WRITE_LIMIT");
  const maxPages = Math.min(20, Math.max(1, options.maxPages ?? 20));
  const startedAt = now();
  let state = await getLtxCatalogState(env.DB);
  if (!state) {
    await env.DB.prepare(
      `INSERT INTO ltx_catalog_state (id, codes_json, total, synced_at, source_updated_at)
       VALUES (1, '[]', 0, 0, 0)`,
    ).run();
    state = await getLtxCatalogState(env.DB);
  }
  if (options.restart) {
    await env.DB.prepare(
      `UPDATE ltx_catalog_state SET sync_offset = 0, sync_total = 0, sync_snapshot = '', sync_marker = 0, sync_started_at = 0 WHERE id = 1`,
    ).run();
    state = await getLtxCatalogState(env.DB);
  }
  const resuming = (state?.sync_marker ?? 0) > 0 && startedAt - Number(state?.sync_started_at ?? 0) <= 30 * 60 * 1000;
  const marker = resuming ? Number(state?.sync_marker ?? 0) : startedAt;
  let offset = resuming ? Number(state?.sync_offset ?? 0) : 0;
  let total = resuming ? Number(state?.sync_total ?? 0) : 0;
  let snapshot = resuming ? String(state?.sync_snapshot ?? "") : "";
  const syncStartedAt = resuming ? Number(state?.sync_started_at ?? startedAt) : startedAt;
  let seen = resuming ? await getLtxSeenState(env.DB) : { marker, codes: [] as string[] };
  if (seen.marker !== marker) seen = { marker, codes: [] };
  const seenSet = new Set(seen.codes);
  if (!resuming) {
    await saveLtxSeenState(env.DB, marker, [], startedAt);
  }
  const result = await ltxBrowserEvaluate(env, {
    mode: "items",
    startOffset: offset,
    pageLimit: 100,
    maxPages,
  });
  if (result.error) throw new HttpError(502, String(result.error));
  const ts = now();
  if (Number(result.total || 0) > 0) total = Math.floor(Number(result.total));
  if (typeof result.snapshot === "string" && result.snapshot) snapshot = result.snapshot;
  const sourceUpdatedAt = Number(result.updatedAt || 0) || Number(state?.source_updated_at ?? 0) || ts;
  const rawItems = Array.isArray(result.items) ? result.items : [];
  const genreMap = ltxGenreLabelMap(result.genres);
  const rows: LtxItemRow[] = [];
  let seenAdded = 0;
  for (const raw of rawItems) {
    // lastSeenAt=0：只更新内容真正变化的条目；未见对账改用 app_config 中的 seen 集合，避免每次全量重写上万行。
    const row = parseLtxRawItem(raw, genreMap, ts, "ltx_gated_api", 0);
    if (!row) continue;
    rows.push(row);
    if (!seenSet.has(row.item_id)) {
      seenSet.add(row.item_id);
      seen.codes.push(row.item_id);
      seenAdded += 1;
    }
  }
  if (rows.length > 0) {
    await runBatched(env.DB, rows.map((row) => ltxItemUpsertStatement(env.DB, row)));
  }
  if (seenAdded > 0 || !resuming) {
    await saveLtxSeenState(env.DB, marker, seen.codes, ts);
  }
  const pages = Number(result.pages ?? 0);
  const nextOffset = Number(result.nextOffset ?? (offset + rawItems.length));
  const complete = Boolean(result.done) || pages === 0 || nextOffset >= total || rawItems.length === 0;
  offset = nextOffset;
  if (!complete) {
    await env.DB.prepare(
      `UPDATE ltx_catalog_state SET
         total = CASE WHEN ? > 0 THEN ? ELSE total END,
         snapshot = CASE WHEN ? <> '' THEN ? ELSE snapshot END,
         source_updated_at = CASE WHEN ? > source_updated_at THEN ? ELSE source_updated_at END,
         updated_at = ?, sync_offset = ?, sync_total = ?, sync_snapshot = ?, sync_marker = ?, sync_started_at = ?
       WHERE id = 1`,
    ).bind(total, total, snapshot, snapshot, sourceUpdatedAt, sourceUpdatedAt, sourceUpdatedAt, offset, total, snapshot, marker, syncStartedAt).run();
  }
  let deactivated = 0;
  let activeCount = 0;
  const finishedAt = now();
  if (complete) {
    const activeRows = await env.DB.prepare(
      "SELECT item_id FROM ltx_items WHERE active = 1 ORDER BY item_id ASC",
    ).all<{ item_id: string }>();
    const staleCodes = (activeRows.results ?? []).map((row) => row.item_id).filter((id) => !seenSet.has(id));
    for (let i = 0; i < staleCodes.length; i += 100) {
      const batch = staleCodes.slice(i, i + 100);
      const placeholders = batch.map(() => "?").join(", ");
      const resultDeactivate = await env.DB.prepare(
        `UPDATE ltx_items SET active = 0, updated_at = ? WHERE active = 1 AND item_id IN (${placeholders})`,
      ).bind(finishedAt, ...batch).run();
      deactivated += Number((resultDeactivate.meta as { changes?: number } | undefined)?.changes ?? 0);
    }
    const finalActive = await env.DB.prepare(
      "SELECT item_id FROM ltx_items WHERE active = 1 ORDER BY item_id ASC",
    ).all<{ item_id: string }>();
    const codes = (finalActive.results ?? []).map((row) => row.item_id);
    activeCount = codes.length;
    const finalUpdatedAt = sourceUpdatedAt > 0 ? sourceUpdatedAt : finishedAt;
    const effectiveTotal = Math.max(total, codes.length);
    total = effectiveTotal;
    await env.DB.prepare(
      `UPDATE ltx_catalog_state SET
         codes_json = ?, total = ?, synced_at = ?, source_updated_at = ?, snapshot = ?, updated_at = ?,
         sync_offset = 0, sync_total = 0, sync_snapshot = '', sync_marker = 0, sync_started_at = 0
       WHERE id = 1`,
    ).bind(JSON.stringify(codes), effectiveTotal, finishedAt, finalUpdatedAt, snapshot, finalUpdatedAt).run();
    await env.DB.prepare("DELETE FROM app_config WHERE key = 'ltx.sync.seen'").run();
    if (env.LTX_CACHE) await env.LTX_CACHE.delete(LTX_LIVE_HEAD_KEY).catch(() => undefined);
    await setLtxAppConfigNumber(env.DB, "ltx.full.synced_at", finishedAt, finishedAt);
    await setLtxAppConfigNumber(env.DB, "ltx.head.refreshed_at", finishedAt, finishedAt);
    await env.DB.prepare(
      `INSERT INTO ltx_sync_runs (started_at, finished_at, mode, total, upserted, deactivated, message)
       VALUES (?, ?, ?, ?, ?, ?, ?)`,
    ).bind(syncStartedAt, finishedAt, "gated_sync", codes.length, seenSet.size, deactivated, `snapshot=${snapshot}`).run();
  } else {
    const activeRow = await env.DB.prepare(
      "SELECT COUNT(*) AS count FROM ltx_items WHERE active = 1",
    ).first<{ count: number }>();
    activeCount = activeRow?.count ?? 0;
  }
  return {
    complete,
    total,
    offset,
    pages,
    upserted: rows.length,
    deactivated,
    active_items: activeCount,
    snapshot,
    source_updated_at: sourceUpdatedAt,
    message: complete ? "gated_sync_complete" : "gated_sync_in_progress",
  };
}

let ltxHeadRefreshPromise: Promise<unknown> | null = null;

async function runLtxGatedSync(env: Bindings, options: { maxPages?: number; restart?: boolean } = {}): Promise<LtxGatedSyncResult> {
  if (ltxGatedSyncPromise) return ltxGatedSyncPromise;
  const promise = syncLtxGatedStep(env, options);
  ltxGatedSyncPromise = promise;
  try {
    return await promise;
  } finally {
    if (ltxGatedSyncPromise === promise) ltxGatedSyncPromise = null;
  }
}

function waitUntilSafe(c: { executionCtx?: any }, promise: Promise<unknown>): void {
  try {
    if (c.executionCtx) c.executionCtx.waitUntil(promise.catch(() => undefined));
    else void promise.catch(() => undefined);
  } catch {
    void promise.catch(() => undefined);
  }
}

let ltxAutoRefreshTask: Promise<void> | null = null;

function kickLtxAutoRefresh(c: { env: Bindings; executionCtx?: any }): void {
  if (!hasLtxGate(c.env) || !c.env.BROWSER || ltxAutoRefreshTask) return;
  const task = (async () => {
    const live = await readLtxLiveHead(c.env);
    if (ltxLiveHeadFresh(live)) return;
    const state = await getLtxCatalogState(c.env.DB);
    if (state && ltxSyncActive(c.env, state)) return;
    await refreshLtxHeadFromBrowser(c.env);
  })().catch((error) => {
    console.error("ltx auto refresh failed:", error instanceof Error ? error.message : String(error));
  }).finally(() => {
    ltxAutoRefreshTask = null;
  });
  ltxAutoRefreshTask = task;
  waitUntilSafe(c, task);
}

// ---- LTX resource link claim ----

type LtxClaimQuota = {
  tier?: number;
  used?: number;
  limit?: number;
  remaining?: number;
  day?: string;
  resetAt?: number;
  pool?: boolean;
  accounts_total?: number;
  accounts_usable?: number;
  accounts_exhausted?: number;
  accounts_expired?: number;
  accounts_disabled?: number;
  accounts_rate_limited?: number;
};

type LtxLinkOverlay = {
  version: 1;
  item_id: string;
  row: LtxItemRow | null;
  magnet: string;
  ed2k: string;
  claimed_links_json: string;
  link_error: string;
  link_checked_at: number;
  quota: LtxClaimQuota | null;
  saved_at: number;
};

const LTX_LINK_OVERLAY_TTL_SECONDS = 14 * 24 * 60 * 60;

function ltxEdgeCache(): Cache | null {
  try {
    const storage = (globalThis as unknown as { caches?: { default?: Cache } }).caches;
    return storage?.default ?? null;
  } catch {
    return null;
  }
}

function ltxOverlayCacheKey(itemId: string, origin: string): Request {
  const base = (origin || "https://mom-cloud.internal").replace(/\/+$/, "");
  return new Request(`${base}/api/ltx/__link_overlay/${encodeURIComponent(itemId)}`, { method: "GET" });
}

function normalizeLtxLinkOverlay(parsed: unknown, itemId: string): LtxLinkOverlay | null {
  if (!isRecord(parsed) || parsed.version !== 1 || parsed.item_id !== itemId) return null;
  return parsed as unknown as LtxLinkOverlay;
}

async function readLtxLinkOverlay(env: Bindings, itemId: string, origin: string): Promise<LtxLinkOverlay | null> {
  // KV 是跨边缘节点共享的持久层，解决 Cache API 只在本机房生效导致换节点重复领链的问题。
  if (env.LTX_CACHE) {
    try {
      const stored = await env.LTX_CACHE.get(`ltx:link:${itemId}`, { type: "json" });
      const normalized = normalizeLtxLinkOverlay(stored, itemId);
      if (normalized) return normalized;
    } catch (error) {
      console.warn("ltx link overlay KV read skipped:", error instanceof Error ? error.message : String(error));
    }
  }
  const cache = ltxEdgeCache();
  if (!cache) return null;
  try {
    const res = await cache.match(ltxOverlayCacheKey(itemId, origin));
    if (!res) return null;
    return normalizeLtxLinkOverlay(await res.json() as unknown, itemId);
  } catch {
    return null;
  }
}

async function writeLtxLinkOverlay(
  env: Bindings,
  origin: string,
  row: LtxItemRow,
  quota: LtxClaimQuota | null,
  ts: number,
): Promise<void> {
  const overlay: LtxLinkOverlay = {
    version: 1,
    item_id: row.item_id,
    row,
    magnet: row.magnet || "",
    ed2k: row.ed2k || "",
    claimed_links_json: row.claimed_links_json ?? "[]",
    link_error: row.link_error ?? "",
    link_checked_at: row.link_checked_at ?? 0,
    quota: quota ?? null,
    saved_at: ts || now(),
  };
  if (env.LTX_CACHE) {
    try {
      await env.LTX_CACHE.put(`ltx:link:${row.item_id}`, JSON.stringify(overlay), {
        expirationTtl: LTX_LINK_OVERLAY_TTL_SECONDS,
      });
    } catch (error) {
      console.warn("ltx link overlay KV write skipped:", error instanceof Error ? error.message : String(error));
    }
  }
  const cache = ltxEdgeCache();
  if (!cache) return;
  try {
    const key = ltxOverlayCacheKey(row.item_id, origin);
    await cache.put(
      key,
      new Response(JSON.stringify(overlay), {
        status: 200,
        headers: {
          "content-type": "application/json; charset=utf-8",
          "cache-control": `public, max-age=${LTX_LINK_OVERLAY_TTL_SECONDS}`,
        },
      }),
    );
  } catch (error) {
    console.warn("ltx link overlay cache write skipped:", error instanceof Error ? error.message : String(error));
  }
}

function mergeLtxLinkOverlayRow(row: LtxItemRow, overlay: LtxLinkOverlay | null): LtxItemRow {
  if (!overlay) return row;
  const hasLinks = Boolean(overlay.magnet || overlay.ed2k || (overlay.claimed_links_json && overlay.claimed_links_json !== "[]"));
  if (!hasLinks) return row;
  return {
    ...row,
    magnet: row.magnet || overlay.magnet || "",
    ed2k: row.ed2k || overlay.ed2k || "",
    claimed_links_json: overlay.claimed_links_json && overlay.claimed_links_json !== "[]"
      ? overlay.claimed_links_json
      : (row.claimed_links_json ?? "[]"),
    link_error: overlay.link_error ?? row.link_error ?? "",
    link_checked_at: overlay.link_checked_at || row.link_checked_at || 0,
  };
}

function pickNewerLtxQuota(
  dbQuota: LtxClaimQuota | null,
  overlayQuota: LtxClaimQuota | null,
  ts: number,
): LtxClaimQuota | null {
  const valid = [dbQuota, overlayQuota].filter((item): item is LtxClaimQuota => Boolean(item));
  if (valid.length === 0) return null;
  const active = valid.filter((item) => typeof item.resetAt !== "number" || item.resetAt > ts);
  const pool = active.length > 0 ? active : valid;
  return pool.reduce((best, item) => {
    const bestUsed = typeof best.used === "number" ? best.used : -1;
    const itemUsed = typeof item.used === "number" ? item.used : -1;
    return itemUsed >= bestUsed ? item : best;
  });
}

async function getLtxClaimQuota(db: D1Database): Promise<LtxClaimQuota | null> {
  try {
    const row = await db.prepare("SELECT value FROM app_config WHERE key = 'ltx.claim.quota'").first<{ value: string }>();
    if (!row) return null;
    const parsed = JSON.parse(row.value) as unknown;
    return isRecord(parsed) ? parsed as LtxClaimQuota : null;
  } catch {
    return null;
  }
}

async function saveLtxClaimQuota(db: D1Database, quota: unknown, ts: number): Promise<void> {
  if (!isRecord(quota)) return;
  await db.prepare(
    `INSERT INTO app_config (key, value, updated_at) VALUES ('ltx.claim.quota', ?, ?)
     ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at`,
  ).bind(JSON.stringify(quota), ts).run();
}

function ltxClaimErrorCode(error: unknown): string {
  if (error instanceof HttpError) {
    if (error.message === "LTX_RATE_LIMITED" || error.message === "LTX_DAILY_QUOTA_EXCEEDED") return "LTX_DAILY_QUOTA_EXCEEDED";
    return error.message;
  }
  return "LTX_CLAIM_FAILED";
}

function parseLtxRowResourceMeta(row: LtxItemRow): LtxResourceMeta[] {
  try {
    const parsed = JSON.parse(row.resource_meta_json ?? "[]");
    return parseLtxResourceMeta(parsed);
  } catch {
    return [];
  }
}

function applyLtxClaimDataInMemory(
  row: LtxItemRow,
  data: Record<string, unknown>,
  ts: number,
): { row: LtxItemRow; changed: boolean; error: string; quota: LtxClaimQuota | null } {
  const nowTs = ts || now();
  const rowMeta = parseLtxRowResourceMeta(row);
  const claimed = parseLtxClaimedLinks(row);
  const quota = isRecord(data.quota) ? data.quota as LtxClaimQuota : null;
  const results = Array.isArray(data.results) ? data.results : [];
  const nextClaimed = [...claimed];
  let magnet = row.magnet;
  let ed2k = row.ed2k;
  for (const entry of results) {
    if (!isRecord(entry)) continue;
    const resourceId = typeof entry.resourceId === "string" ? entry.resourceId : "";
    const link = typeof entry.link === "string" ? entry.link.trim() : "";
    if (!resourceId || !link) continue;
    const meta = rowMeta.find((item) => item.id === resourceId);
    const type = meta?.type ?? (link.toLowerCase().startsWith("ed2k:") ? "ed2k" : "magnet");
    if (type === "magnet" && !magnet) magnet = link.slice(0, 5000);
    if (type === "ed2k" && !ed2k) ed2k = link.slice(0, 5000);
    if (!nextClaimed.some((item) => item.id === resourceId)) {
      nextClaimed.push({
        id: resourceId,
        name: meta?.name ?? (typeof entry.name === "string" ? entry.name : ""),
        type,
        size: meta?.size ?? 0,
        pending: meta?.pending ?? false,
        added_at: meta?.added_at ?? 0,
        link: link.slice(0, 5000),
        claimed_at: nowTs,
      });
    }
  }
  if (nextClaimed.length === claimed.length) {
    const errorText = typeof data.error === "string" ? data.error : "LTX_CLAIM_EMPTY";
    const error = /quota|limit|daily|额度|配额/i.test(errorText) ? "LTX_DAILY_QUOTA_EXCEEDED" : errorText.slice(0, 120);
    return {
      row: { ...row, link_checked_at: nowTs, link_error: error },
      changed: false,
      error,
      quota,
    };
  }
  const stillMissing = rowMeta.some((meta) => {
    if (meta.type === "magnet" && !magnet) return true;
    if (meta.type === "ed2k" && !ed2k) return true;
    return false;
  });
  return {
    row: {
      ...row,
      magnet,
      ed2k,
      claimed_links_json: JSON.stringify(nextClaimed),
      link_checked_at: nowTs,
      link_error: stillMissing ? "LTX_PARTIAL_LINKS" : "",
    },
    changed: true,
    error: "",
    quota,
  };
}

async function persistLtxClaimOutcome(
  env: Bindings,
  row: LtxItemRow,
  ts: number,
  changed: boolean,
  error: string,
): Promise<boolean> {
  if (ltxWritePaused(env)) return false;
  try {
    if (changed) {
      await env.DB.prepare(
        `UPDATE ltx_items SET magnet = ?, ed2k = ?, claimed_links_json = ?, link_checked_at = ?, link_error = ? WHERE item_id = ?`,
      ).bind(
        row.magnet,
        row.ed2k,
        row.claimed_links_json ?? "[]",
        ts,
        row.link_error ?? "",
        row.item_id,
      ).run();
    } else {
      await env.DB.prepare("UPDATE ltx_items SET link_checked_at = ?, link_error = ? WHERE item_id = ?")
        .bind(ts, error, row.item_id).run();
    }
    return true;
  } catch (dbError) {
    console.warn("ltx claim D1 persist skipped:", dbError instanceof Error ? dbError.message : String(dbError));
    return false;
  }
}

async function persistLtxClaimQuota(env: Bindings, quota: LtxClaimQuota | null, ts: number): Promise<boolean> {
  if (ltxWritePaused(env)) return false;
  let payload: LtxClaimQuota | null = quota;
  if (ltxPoolEnabled(env)) {
    const pool = await getLtxPoolQuotaSummary(env, ts);
    if (pool) payload = pool;
  }
  if (!payload) return false;
  try {
    await saveLtxClaimQuota(env.DB, payload, ts);
    return true;
  } catch (dbError) {
    console.warn("ltx quota D1 persist skipped:", dbError instanceof Error ? dbError.message : String(dbError));
    return false;
  }
}

async function persistLtxFetchedRow(env: Bindings, row: LtxItemRow, ts: number): Promise<boolean> {
  if (ltxWritePaused(env)) return false;
  try {
    await ltxItemUpsertStatement(env.DB, { ...row, updated_at: row.updated_at || ts }).run();
    return true;
  } catch (dbError) {
    console.warn("ltx item D1 persist skipped:", dbError instanceof Error ? dbError.message : String(dbError));
    return false;
  }
}

async function claimLtxLinksForRow(
  env: Bindings,
  row: LtxItemRow,
  ts: number,
  origin = "",
): Promise<{ row: LtxItemRow; changed: boolean; error: string; quota: LtxClaimQuota | null; persisted: boolean }> {
  const nowTs = ts || now();
  let currentRow = row;
  let quotaBefore = await getLtxEffectiveQuota(env, nowTs);
  const overlay = await readLtxLinkOverlay(env, row.item_id, origin);
  if (overlay) {
    currentRow = mergeLtxLinkOverlayRow(currentRow, overlay);
    if (!ltxPoolEnabled(env)) quotaBefore = pickNewerLtxQuota(quotaBefore, overlay.quota, nowTs);
  }
  const quotaExhausted = Boolean(
    quotaBefore
    && typeof quotaBefore.resetAt === "number" && quotaBefore.resetAt > nowTs
    && typeof quotaBefore.remaining === "number" && quotaBefore.remaining <= 0,
  );
  if (quotaExhausted) {
    const quotaRow = { ...currentRow, link_checked_at: nowTs, link_error: "LTX_DAILY_QUOTA_EXCEEDED" };
    const persisted = await persistLtxClaimOutcome(env, quotaRow, nowTs, false, "LTX_DAILY_QUOTA_EXCEEDED");
    return { row: quotaRow, changed: false, error: "LTX_DAILY_QUOTA_EXCEEDED", quota: quotaBefore, persisted };
  }
  const rowMeta = parseLtxRowResourceMeta(currentRow);
  if (rowMeta.length === 0) {
    return { row: currentRow, changed: false, error: "LTX_NO_RESOURCES", quota: quotaBefore, persisted: false };
  }
  const claimed = parseLtxClaimedLinks(currentRow);
  const claimedIds = new Set(claimed.map((entry) => entry.id));
  const missing = rowMeta.filter((meta) => {
    if (claimedIds.has(meta.id)) return false;
    if (meta.type === "magnet" && currentRow.magnet) return false;
    if (meta.type === "ed2k" && currentRow.ed2k) return false;
    return true;
  });
  if (missing.length === 0) {
    return { row: currentRow, changed: false, error: "", quota: quotaBefore, persisted: false };
  }
  try {
    let data: Record<string, unknown>;
    if (env.BROWSER) {
      const batch = await ltxBrowserEvaluate(env, {
        mode: "ops",
        ops: [{
          method: "POST",
          path: "/api/resources/claim",
          body: { items: missing.map((meta) => ({ code: currentRow.code, resourceId: meta.id })) },
        }],
      });
      const entry = Array.isArray(batch?.results) ? batch.results[0] : null;
      if (!entry) throw new HttpError(502, "LTX_CLAIM_FAILED");
      if (entry.error) {
        const message = String(entry.error);
        if (/RATE|LIMIT|429/i.test(message) && !/QUOTA|day|配额/i.test(message)) {
          // 浏览器并发限流与每日领取配额是两回事
          throw new HttpError(429, /rate|too many/i.test(message) ? "LTX_BROWSER_RATE_LIMITED" : message);
        }
        throw new Error(message);
      }
      if (entry.status === 429) throw new HttpError(429, "LTX_DAILY_QUOTA_EXCEEDED");
      if (entry.status === 401 || entry.status === 403) throw new HttpError(503, "LTX_GATE_EXPIRED");
      if (entry.status < 200 || entry.status >= 300 || !isRecord(entry.data)) {
        const errorText = isRecord(entry.data) && typeof entry.data.error === "string" ? entry.data.error : "";
        if (/quota|limit|daily|额度|配额/i.test(errorText)) throw new HttpError(429, "LTX_DAILY_QUOTA_EXCEEDED");
        throw new HttpError(502, `LTX_CLAIM_HTTP_${entry.status ?? 0}`);
      }
      data = entry.data as Record<string, unknown>;
    } else {
      data = await ltxGatedRequest(env, "POST", "/api/resources/claim", {
        items: missing.map((meta) => ({ code: currentRow.code, resourceId: meta.id })),
      });
    }
    const outcome = applyLtxClaimDataInMemory(currentRow, data, nowTs);
    const poolQuota = ltxPoolEnabled(env) ? await getLtxPoolQuotaSummary(env, nowTs) : null;
    const quota = poolQuota ?? pickNewerLtxQuota(quotaBefore, outcome.quota, nowTs);
    await persistLtxClaimQuota(env, outcome.quota, nowTs);
    const persisted = await persistLtxClaimOutcome(env, outcome.row, nowTs, outcome.changed, outcome.error || "");
    if (outcome.changed || outcome.quota) {
      await writeLtxLinkOverlay(env, origin, outcome.row, quota, nowTs);
    }
    return {
      row: outcome.row,
      changed: outcome.changed,
      error: outcome.error,
      quota: quota ?? outcome.quota ?? quotaBefore,
      persisted,
    };
  } catch (error) {
    const code = ltxClaimErrorCode(error);
    const errorRow = { ...currentRow, link_checked_at: nowTs, link_error: code };
    const persisted = await persistLtxClaimOutcome(env, errorRow, nowTs, false, code);
    return { row: errorRow, changed: false, error: code, quota: quotaBefore, persisted };
  }
}


// ---- LTX full-site export (MOM-Cloud v0.10.0, live head overlay v0.10.1) ----
// 上游 /api/items/query 只返回资源元数据，真实磁力/ed2k 需从 /api/resources/claim 领取。
// 本模块提供：
//   1) 全站目录/已领取链接的即时导出接口（TXT / 分页 JSON）；
//   2) 服务端批量补链接口（一次浏览器会话最多 40 个番号，负责 query + claim + 落库）；
//   3) 可选的 Cron 自动补链开关（默认关闭，避免占用普通详情刷新所需的浏览器额度）。

const LTX_EXPORT_LEDGER_KEY = "ltx:export:ledger:v1";
const LTX_EXPORT_SKIP_KEY = "ltx:export:skip:v1";
const LTX_EXPORT_FILL_KEY = "ltx:export:fill:v1";
const LTX_EXPORT_BATCH_MAX = 40;
const LTX_EXPORT_SKIP_RETRY_MS = 7 * 24 * 60 * 60 * 1000;

type LtxExportLedgerEntry = {
  magnet: string;
  ed2k: string;
  links: string[];
  resource_count: number;
  checked_at: number;
  error: string;
};

type LtxExportLedger = {
  version: 1;
  updated_at: number;
  items: Record<string, LtxExportLedgerEntry>;
  quota: LtxClaimQuota | null;
};

type LtxExportSkipState = {
  version: 1;
  updated_at: number;
  codes: Record<string, number>;
};

type LtxExportFillState = {
  last_run_at: number;
  last_claimed: number;
  last_processed: number;
  last_error: string;
  runs: number;
  claimed_total: number;
  last_quota: LtxClaimQuota | null;
  autofill: boolean;
  autofill_batch: number;
  last_auto_at: number;
};

function emptyLtxExportLedger(): LtxExportLedger {
  return { version: 1, updated_at: 0, items: {}, quota: null };
}

async function readLtxExportLedger(env: Bindings): Promise<LtxExportLedger> {
  const empty = emptyLtxExportLedger();
  if (!env.LTX_CACHE) return empty;
  try {
    const raw = await env.LTX_CACHE.get(LTX_EXPORT_LEDGER_KEY, { type: "json" }) as unknown;
    if (!isRecord(raw) || raw.version !== 1 || !isRecord(raw.items)) return empty;
    const items: Record<string, LtxExportLedgerEntry> = {};
    for (const [codeRaw, value] of Object.entries(raw.items)) {
      const code = codeRaw.trim().toUpperCase();
      if (!code || !isRecord(value)) continue;
      const magnet = typeof value.magnet === "string" ? value.magnet.trim().slice(0, 5000) : "";
      const ed2k = typeof value.ed2k === "string" ? value.ed2k.trim().slice(0, 5000) : "";
      const linksRaw = Array.isArray(value.links) ? value.links : [];
      const links: string[] = [];
      for (const linkRaw of [magnet, ed2k, ...linksRaw]) {
        if (typeof linkRaw !== "string") continue;
        const link = linkRaw.trim();
        if (!link) continue;
        const lower = link.toLowerCase();
        if (!lower.startsWith("magnet:") && !lower.startsWith("ed2k:")) continue;
        if (!links.includes(link) && links.length < 60) links.push(link);
      }
      if (links.length === 0) continue;
      items[code] = {
        magnet: magnet || links.find((link) => link.toLowerCase().startsWith("magnet:")) || "",
        ed2k: ed2k || links.find((link) => link.toLowerCase().startsWith("ed2k:")) || "",
        links,
        resource_count: typeof value.resource_count === "number" && Number.isFinite(value.resource_count) ? value.resource_count : links.length,
        checked_at: typeof value.checked_at === "number" && Number.isFinite(value.checked_at) ? value.checked_at : 0,
        error: typeof value.error === "string" ? value.error.slice(0, 120) : "",
      };
    }
    return {
      version: 1,
      updated_at: typeof raw.updated_at === "number" && Number.isFinite(raw.updated_at) ? raw.updated_at : 0,
      items,
      quota: isRecord(raw.quota) ? raw.quota as LtxClaimQuota : null,
    };
  } catch (error) {
    console.warn("ltx export ledger read skipped:", error instanceof Error ? error.message : String(error));
    return empty;
  }
}

async function writeLtxExportLedger(env: Bindings, ledger: LtxExportLedger): Promise<void> {
  if (!env.LTX_CACHE) return;
  try {
    await env.LTX_CACHE.put(LTX_EXPORT_LEDGER_KEY, JSON.stringify(ledger));
  } catch (error) {
    console.warn("ltx export ledger write skipped:", error instanceof Error ? error.message : String(error));
  }
}

async function readLtxExportSkip(env: Bindings): Promise<LtxExportSkipState> {
  const empty: LtxExportSkipState = { version: 1, updated_at: 0, codes: {} };
  if (!env.LTX_CACHE) return empty;
  try {
    const raw = await env.LTX_CACHE.get(LTX_EXPORT_SKIP_KEY, { type: "json" }) as unknown;
    if (!isRecord(raw) || raw.version !== 1 || !isRecord(raw.codes)) return empty;
    const codes: Record<string, number> = {};
    for (const [codeRaw, value] of Object.entries(raw.codes)) {
      const code = codeRaw.trim().toUpperCase();
      if (!code || typeof value !== "number" || !Number.isFinite(value)) continue;
      codes[code] = value;
    }
    return { version: 1, updated_at: typeof raw.updated_at === "number" ? raw.updated_at : 0, codes };
  } catch {
    return empty;
  }
}

async function writeLtxExportSkip(env: Bindings, skip: LtxExportSkipState): Promise<void> {
  if (!env.LTX_CACHE) return;
  try {
    await env.LTX_CACHE.put(LTX_EXPORT_SKIP_KEY, JSON.stringify(skip));
  } catch (error) {
    console.warn("ltx export skip write skipped:", error instanceof Error ? error.message : String(error));
  }
}

function normalizeLtxExportFillState(raw: unknown): LtxExportFillState {
  const r = isRecord(raw) ? raw : {};
  return {
    last_run_at: typeof r.last_run_at === "number" ? r.last_run_at : 0,
    last_claimed: typeof r.last_claimed === "number" ? r.last_claimed : 0,
    last_processed: typeof r.last_processed === "number" ? r.last_processed : 0,
    last_error: typeof r.last_error === "string" ? r.last_error : "",
    runs: typeof r.runs === "number" ? r.runs : 0,
    claimed_total: typeof r.claimed_total === "number" ? r.claimed_total : 0,
    last_quota: isRecord(r.last_quota) ? r.last_quota as LtxClaimQuota : null,
    autofill: typeof r.autofill === "boolean" ? r.autofill : true,
    autofill_batch: typeof r.autofill_batch === "number" && r.autofill_batch >= 1 && r.autofill_batch <= LTX_EXPORT_BATCH_MAX ? r.autofill_batch : LTX_EXPORT_BATCH_MAX,
    last_auto_at: typeof r.last_auto_at === "number" ? r.last_auto_at : 0,
  };
}

async function readLtxExportFillState(env: Bindings): Promise<LtxExportFillState> {
  if (!env.LTX_CACHE) return normalizeLtxExportFillState(null);
  try {
    return normalizeLtxExportFillState(await env.LTX_CACHE.get(LTX_EXPORT_FILL_KEY, { type: "json" }));
  } catch {
    return normalizeLtxExportFillState(null);
  }
}

async function writeLtxExportFillState(env: Bindings, state: LtxExportFillState): Promise<void> {
  if (!env.LTX_CACHE) return;
  try {
    await env.LTX_CACHE.put(LTX_EXPORT_FILL_KEY, JSON.stringify(state));
  } catch (error) {
    console.warn("ltx export fill state write skipped:", error instanceof Error ? error.message : String(error));
  }
}

function ltxExportPlayableLinks(row: LtxItemRow | null, entry: LtxExportLedgerEntry | null): string[] {
  const links: string[] = [];
  const add = (value: unknown) => {
    if (typeof value !== "string") return;
    const link = value.trim();
    if (!link) return;
    const lower = link.toLowerCase();
    if (!lower.startsWith("magnet:") && !lower.startsWith("ed2k:")) return;
    if (!links.includes(link) && links.length < 60) links.push(link);
  };
  if (entry) {
    for (const link of entry.links ?? []) add(link);
    add(entry.magnet);
    add(entry.ed2k);
  }
  if (row) {
    add(row.magnet);
    add(row.ed2k);
    for (const claimed of parseLtxClaimedLinks(row)) add(claimed.link);
  }
  return links;
}

function ltxExportActors(row: LtxItemRow): string[] {
  const fromColumn = parseJsonArray(row.actresses_json);
  const payload = parseJsonAny(row.payload_json);
  const fromPayload = isRecord(payload) && Array.isArray(payload.actors) ? payload.actors : [];
  const names = uniqueStrings([...fromColumn, ...fromPayload], 100, 80);
  return names.length > 0 ? names : ["未标注女优"];
}

function ltxExportCompareText(a: string, b: string, numeric = false): number {
  try {
    const collator = new Intl.Collator("zh-CN", { sensitivity: "base", numeric });
    const result = collator.compare(a, b);
    if (result !== 0) return result;
  } catch {
    // 退化到码点比较
  }
  return a < b ? -1 : a > b ? 1 : 0;
}

function ltxExportMetaAll(items: Array<{ row: LtxItemRow; entry: LtxExportLedgerEntry | null; links: string[] }>) {
  let linkedItems = 0;
  let bothLinks = 0;
  let magnetItems = 0;
  let ed2kItems = 0;
  const uniqueLinks = new Set<string>();
  const actresses = new Set<string>();
  for (const item of items) {
    const links = item.links;
    if (links.length === 0) continue;
    linkedItems += 1;
    const hasMagnet = links.some((link) => link.toLowerCase().startsWith("magnet:"));
    const hasEd2k = links.some((link) => link.toLowerCase().startsWith("ed2k:"));
    if (hasMagnet) magnetItems += 1;
    if (hasEd2k) ed2kItems += 1;
    if (hasMagnet && hasEd2k) bothLinks += 1;
    for (const link of links) uniqueLinks.add(link);
    for (const actress of ltxExportActors(item.row)) actresses.add(actress);
  }
  return {
    linked_items: linkedItems,
    both_links_items: bothLinks,
    magnet_ready_items: magnetItems,
    ed2k_ready_items: ed2kItems,
    unique_links: uniqueLinks.size,
    actress_groups: actresses.size,
  };
}

async function loadLtxExportRowsByCodes(db: D1Database, codes: string[]): Promise<Map<string, LtxItemRow>> {
  const map = new Map<string, LtxItemRow>();
  const unique = Array.from(new Set(codes.map((code) => code.trim().toUpperCase()).filter(Boolean)));
  for (let i = 0; i < unique.length; i += 50) {
    const chunk = unique.slice(i, i + 50);
    const placeholders = chunk.map(() => "?").join(",");
    const result = await db.prepare(
      `SELECT * FROM ltx_items WHERE active = 1 AND item_id IN (${placeholders})`,
    ).bind(...chunk).all<LtxItemRow>();
    for (const row of result.results ?? []) map.set(row.item_id.toUpperCase(), row);
  }
  return map;
}

async function loadLtxExportLinkedUniverse(env: Bindings): Promise<{
  ledger: LtxExportLedger;
  items: Array<{ row: LtxItemRow; entry: LtxExportLedgerEntry | null; links: string[] }>;
}> {
  const ledger = await readLtxExportLedger(env);
  const linkedRows = await env.DB.prepare(
    `SELECT * FROM ltx_items
     WHERE active = 1 AND (magnet <> '' OR ed2k <> '')
     ORDER BY updated_at DESC, published_at DESC, item_id ASC`,
  ).all<LtxItemRow>();
  const rowMap = new Map<string, LtxItemRow>();
  const orderedCodes: string[] = [];
  for (const row of linkedRows.results ?? []) {
    const code = row.item_id.toUpperCase();
    rowMap.set(code, row);
    orderedCodes.push(code);
  }
  const missingLedgerCodes: string[] = [];
  for (const [code, entry] of Object.entries(ledger.items)) {
    if (!entry || entry.links.length === 0) continue;
    if (!rowMap.has(code)) missingLedgerCodes.push(code);
    else orderedCodes.push(code);
  }
  if (missingLedgerCodes.length > 0) {
    const extraRows = await loadLtxExportRowsByCodes(env.DB, missingLedgerCodes);
    for (const [code, row] of extraRows) {
      rowMap.set(code, row);
      orderedCodes.push(code);
    }
  }
  const seen = new Set<string>();
  const items: Array<{ row: LtxItemRow; entry: LtxExportLedgerEntry | null; links: string[] }> = [];
  for (const code of orderedCodes) {
    if (seen.has(code)) continue;
    const row = rowMap.get(code);
    if (!row) continue;
    const entry = ledger.items[code] ?? null;
    const links = ltxExportPlayableLinks(row, entry);
    if (links.length === 0) continue;
    seen.add(code);
    items.push({ row, entry, links });
  }
  items.sort((a, b) => {
    const au = a.row.updated_at ?? 0;
    const bu = b.row.updated_at ?? 0;
    if (au !== bu) return bu - au;
    const ap = a.row.published_at ?? 0;
    const bp = b.row.published_at ?? 0;
    if (ap !== bp) return bp - ap;
    return a.row.item_id < b.row.item_id ? -1 : a.row.item_id > b.row.item_id ? 1 : 0;
  });
  return { ledger, items };
}

type LtxExportFilter = {
  q: string;
  category: string;
  actress: string;
  since: number | null;
};

function parseLtxExportFilter(query: (key: string) => string | undefined): LtxExportFilter {
  return {
    q: (query("q") ?? "").trim(),
    category: (query("category") ?? "").trim(),
    actress: (query("actress") ?? "").trim(),
    since: parseNonNegativeTimestamp(query("since"), "since"),
  };
}

function hasLtxExportFilter(filter: LtxExportFilter): boolean {
  return Boolean(filter.q || filter.category || filter.actress) || filter.since !== null;
}

function matchesLtxExportFilter(row: LtxItemRow, filter: LtxExportFilter): boolean {
  if (filter.category && row.category !== filter.category) return false;
  if (filter.actress) {
    const actors = ltxExportActors(row);
    if (!actors.some((name) => name.toLowerCase().includes(filter.actress.toLowerCase()))) return false;
  }
  if (filter.since !== null && (row.updated_at ?? 0) <= filter.since) return false;
  if (filter.q) {
    const q = filter.q.toLowerCase();
    const haystack = [
      row.item_id,
      row.code,
      row.title,
      row.category,
      ltxExportActors(row).join(" "),
      parseJsonArray(row.tags_json).join(" "),
      row.payload_json ?? "",
    ].join("\n").toLowerCase();
    if (!haystack.includes(q)) return false;
  }
  return true;
}

function buildLtxExportSqlFilter(filter: LtxExportFilter): { whereSql: string; binds: unknown[] } {
  const where: string[] = ["active = 1"];
  const binds: unknown[] = [];
  if (filter.q) {
    const term = likeTerm(filter.q);
    where.push("(title LIKE ? ESCAPE '\\' OR code LIKE ? ESCAPE '\\' OR item_id LIKE ? ESCAPE '\\' OR actresses_json LIKE ? ESCAPE '\\' OR tags_json LIKE ? ESCAPE '\\' OR payload_json LIKE ? ESCAPE '\\')");
    binds.push(term, term, term, term, term, term);
  }
  if (filter.category) {
    where.push("category = ?");
    binds.push(filter.category);
  }
  if (filter.actress) {
    where.push("actresses_json LIKE ? ESCAPE '\\'");
    binds.push(likeTerm(filter.actress));
  }
  if (filter.since !== null) {
    where.push("updated_at > ?");
    binds.push(filter.since);
  }
  return { whereSql: `WHERE ${where.join(" AND ")}`, binds };
}

async function countLtxExportFilteredTotal(db: D1Database, filter: LtxExportFilter): Promise<number> {
  const { whereSql, binds } = buildLtxExportSqlFilter(filter);
  const row = await db.prepare(`SELECT COUNT(*) AS count FROM ltx_items ${whereSql}`).bind(...binds).first<{ count: number }>();
  return row?.count ?? 0;
}

function serializeLtxExportItem(
  row: LtxItemRow,
  entry: LtxExportLedgerEntry | null,
  links: string[],
): Record<string, unknown> {
  return {
    item_id: row.item_id,
    code: row.code || row.item_id,
    title: row.title,
    actresses: ltxExportActors(row),
    category: row.category,
    published_at: row.published_at,
    updated_at: row.updated_at,
    magnet: links.find((link) => link.toLowerCase().startsWith("magnet:")) ?? "",
    ed2k: links.find((link) => link.toLowerCase().startsWith("ed2k:")) ?? "",
    links,
    links_ready: links.length > 0,
    resource_count: parseLtxRowResourceMeta(row).length,
    link_checked_at: row.link_checked_at ?? entry?.checked_at ?? 0,
    link_error: row.link_error || entry?.error || "",
  };
}

function buildLtxExportTxt(
  entries: Array<{ row: LtxItemRow; links: string[] }>,
  options: { totalItems: number; scope: "ready" | "all"; generatedAt: number; filters: LtxExportFilter },
): { text: string; linkedItems: number; uniqueLinks: number; actressGroups: number } {
  const grouped = new Map<string, Map<string, string[]>>();
  const uniqueLinks = new Set<string>();
  let linkedItems = 0;
  for (const { row, links } of entries) {
    const code = (row.code || row.item_id || "").trim();
    if (!code) continue;
    if (options.scope === "ready" && links.length === 0) continue;
    if (links.length > 0) {
      linkedItems += 1;
      for (const link of links) uniqueLinks.add(link);
    }
    const actresses = ltxExportActors(row);
    for (const actress of actresses) {
      let byCode = grouped.get(actress);
      if (!byCode) {
        byCode = new Map<string, string[]>();
        grouped.set(actress, byCode);
      }
      const existing = byCode.get(code) ?? [];
      for (const link of links) {
        if (!existing.includes(link)) existing.push(link);
      }
      byCode.set(code, existing);
    }
  }
  const actressNames = Array.from(grouped.keys()).sort((a, b) => ltxExportCompareText(a, b, false));
  const stamp = new Date(options.generatedAt + 8 * 60 * 60 * 1000).toISOString().slice(0, 19).replace("T", " ");
  const lines: string[] = [
    "LTX 全站磁力 / ed2k 链接导出",
    `导出时间：${stamp}（UTC+8）`,
    "导出源：MOM-Cloud 云端",
    `资源条目：${options.totalItems}`,
    `含链接条目：${linkedItems}`,
    `唯一链接：${uniqueLinks.size}`,
    `女优分类：${actressNames.length}`,
    "层级：女优名 → 番号 → 磁力 / ed2k 链接",
    `导出范围：${options.scope === "all" ? "全站目录（未领取条目显示“暂无链接”）" : "仅含链接条目"}`,
  ];
  if (hasLtxExportFilter(options.filters)) {
    const parts: string[] = [];
    if (options.filters.q) parts.push(`关键词=${options.filters.q}`);
    if (options.filters.actress) parts.push(`女优=${options.filters.actress}`);
    if (options.filters.category) parts.push(`分类=${options.filters.category}`);
    if (options.filters.since !== null) parts.push(`since=${options.filters.since}`);
    lines.push(`筛选条件：${parts.join("，")}`);
  }
  lines.push("=".repeat(52), "");
  if (actressNames.length === 0) {
    lines.push("（未获取到可导出的磁力 / ed2k 链接）", "");
  } else {
    for (const actress of actressNames) {
      lines.push(actress);
      const byCode = grouped.get(actress);
      if (!byCode) {
        lines.push("");
        continue;
      }
      const codes = Array.from(byCode.keys()).sort((a, b) => ltxExportCompareText(a, b, true));
      for (const code of codes) {
        const links = byCode.get(code) ?? [];
        lines.push(`  ${code}`);
        if (links.length === 0) {
          lines.push("    （暂无链接，待云端领取）");
        } else {
          for (const link of links) lines.push(`    ${link}`);
        }
      }
      lines.push("");
    }
  }
  return {
    text: lines.join("\n") + "\n",
    linkedItems,
    uniqueLinks: uniqueLinks.size,
    actressGroups: actressNames.length,
  };
}

type LtxExportOverview = {
  stats: Record<string, unknown>;
  linked: Array<{ row: LtxItemRow; entry: LtxExportLedgerEntry | null; links: string[] }>;
  ledger: LtxExportLedger;
  fill: LtxExportFillState;
  quota: LtxClaimQuota | null;
};

const LTX_EXPORT_OVERVIEW_TTL_MS = 15_000;
let ltxExportOverviewCache: { at: number; value: LtxExportOverview } | null = null;

async function computeLtxExportOverview(env: Bindings): Promise<LtxExportOverview> {
  const ts = now();
  if (ltxExportOverviewCache && ts - ltxExportOverviewCache.at < LTX_EXPORT_OVERVIEW_TTL_MS) {
    return ltxExportOverviewCache.value;
  }
  const [universe, totalRow, skip, fill, dbQuota, live] = await Promise.all([
    loadLtxExportLinkedUniverse(env),
    env.DB.prepare("SELECT COUNT(*) AS count FROM ltx_items WHERE active = 1").first<{ count: number }>(),
    readLtxExportSkip(env),
    readLtxExportFillState(env),
    getLtxClaimQuota(env.DB),
    readLtxLiveHead(env),
  ]);
  const d1Total = totalRow?.count ?? 0;
  const liveTotal = live?.remote_total ?? 0;
  const totalItems = Math.max(d1Total, liveTotal);
  const meta = ltxExportMetaAll(universe.items);
  const poolQuota = ltxPoolEnabled(env) ? await getLtxPoolQuotaSummary(env, ts) : null;
  const quota = poolQuota ?? pickNewerLtxQuota(dbQuota, universe.ledger.quota ?? fill.last_quota, ts);
  const skipActive = Object.values(skip.codes).filter((at) => ts - at < LTX_EXPORT_SKIP_RETRY_MS).length;
  const stats = {
    total_items: totalItems,
    d1_items: d1Total,
    catalog_live_total: live ? live.remote_total : null,
    catalog_live_fetched_at: live?.fetched_at ?? null,
    catalog_live_items: live?.items.length ?? 0,
    catalog_d1_paused: ltxWritePaused(env),
    linked_items: meta.linked_items,
    missing_link_items: Math.max(0, totalItems - meta.linked_items),
    both_links_items: meta.both_links_items,
    magnet_ready_items: meta.magnet_ready_items,
    ed2k_ready_items: meta.ed2k_ready_items,
    unique_links: meta.unique_links,
    actress_groups: meta.actress_groups,
    paused_ledger_items: Object.keys(universe.ledger.items).length,
    skipped_no_resources_items: skipActive,
    d1_write_paused: ltxWritePaused(env),
  };
  const value: LtxExportOverview = { stats, linked: universe.items, ledger: universe.ledger, fill, quota };
  ltxExportOverviewCache = { at: ts, value };
  return value;
}

function parseLtxExportLimit(raw: string | undefined, fallback: number, max: number): number {
  if (!raw) return fallback;
  const n = Number(raw);
  if (!Number.isFinite(n) || !Number.isInteger(n) || n < 1 || n > max) {
    throw new HttpError(400, "INVALID_LIMIT");
  }
  return n;
}

function ltxExportContentDisposition(filename: string): string {
  const ascii = filename.replace(/[^\x20-\x7E]/g, "_").replace(/["\\]/g, "_");
  return `attachment; filename="${ascii}"; filename*=UTF-8''${encodeURIComponent(filename)}`;
}

async function selectLtxExportFillRows(
  env: Bindings,
  limit: number,
  explicitCodes: string[] | null,
): Promise<LtxItemRow[]> {
  const ledger = await readLtxExportLedger(env);
  const skip = await readLtxExportSkip(env);
  const ts = now();
  if (explicitCodes && explicitCodes.length > 0) {
    const map = await loadLtxExportRowsByCodes(env.DB, explicitCodes.slice(0, limit));
    const rows: LtxItemRow[] = [];
    for (const code of explicitCodes) {
      const row = map.get(code.toUpperCase());
      if (row) rows.push(row);
      if (rows.length >= limit) break;
    }
    return rows;
  }
  const skippedRecently = (code: string): boolean => {
    const at = skip.codes[code];
    return typeof at === "number" && ts - at < LTX_EXPORT_SKIP_RETRY_MS;
  };
  const ledgerHasLinks = (code: string): boolean => {
    const entry = ledger.items[code];
    return Boolean(entry && entry.links.length > 0);
  };
  const sinceSkip = ts - LTX_EXPORT_SKIP_RETRY_MS;
  const scanLimit = Math.min(400, Math.max(limit * 8, 80));
  const result = await env.DB.prepare(
    `SELECT * FROM ltx_items
     WHERE active = 1 AND magnet = '' AND ed2k = ''
       AND NOT (link_error = 'LTX_NO_RESOURCES' AND link_checked_at > ?)
     ORDER BY CASE WHEN COALESCE(resource_meta_json, '') NOT IN ('', '[]') THEN 0 ELSE 1 END ASC,
              published_at DESC, item_id ASC
     LIMIT ?`,
  ).bind(sinceSkip, scanLimit).all<LtxItemRow>();
  const rows: LtxItemRow[] = [];
  for (const row of result.results ?? []) {
    const code = row.item_id.toUpperCase();
    if (ledgerHasLinks(code) || skippedRecently(code)) continue;
    rows.push(row);
    if (rows.length >= limit) break;
  }
  return rows;
}

async function runLtxExportFill(
  env: Bindings,
  options: { limit?: number; codes?: string[]; origin?: string; auto?: boolean },
): Promise<Record<string, unknown>> {
  if (!hasLtxGate(env)) throw new HttpError(503, "LTX_GATE_NOT_CONFIGURED");
  if (!env.BROWSER) throw new HttpError(503, "LTX_BROWSER_NOT_CONFIGURED");
  const limit = Math.max(1, Math.min(LTX_EXPORT_BATCH_MAX, Math.floor(options.limit ?? 10)));
  const explicitCodes = options.codes && options.codes.length > 0
    ? options.codes.map((code) => code.trim().toUpperCase()).filter((code) => LTX_ITEM_ID_RE.test(code)).slice(0, limit)
    : null;
  if (options.codes && explicitCodes && explicitCodes.length === 0) throw new HttpError(400, "INVALID_CODES");
  const origin = options.origin || "https://huzhongsha.ccwu.cc";
  const ts = now();
  const rows = await selectLtxExportFillRows(env, limit, explicitCodes);
  const previousState = await readLtxExportFillState(env);
  if (rows.length === 0) {
    const state: LtxExportFillState = {
      ...previousState,
      last_run_at: ts,
      last_claimed: 0,
      last_processed: 0,
      last_error: "",
      last_auto_at: options.auto ? ts : previousState.last_auto_at,
    };
    await writeLtxExportFillState(env, state);
    return {
      ok: true,
      processed: 0,
      claimed: 0,
      no_resources: 0,
      failed: 0,
      message: "NO_PENDING_ITEMS",
      fill: state,
    };
  }
  const codes = rows.map((row) => row.item_id.toUpperCase());
  const result = await ltxBrowserEvaluate(env, { mode: "exportFill", codes }, options.auto ? { priority: "background" } : undefined);
  const queryStatus = Number(result?.queryStatus ?? 0);
  if (queryStatus === 401 || queryStatus === 403) throw new HttpError(503, "LTX_GATE_EXPIRED");
  if (queryStatus === 429) throw new HttpError(429, "LTX_RATE_LIMITED");
  if (queryStatus < 200 || queryStatus >= 300) throw new HttpError(502, `LTX_EXPORT_QUERY_${queryStatus || 0}`);

  const foundMap = new Map<string, unknown[]>();
  const rawFoundMap = new Map<string, Record<string, unknown>>();
  for (const entry of Array.isArray(result?.found) ? result.found : []) {
    if (!isRecord(entry)) continue;
    const code = String(entry.code ?? "").trim().toUpperCase();
    if (!code) continue;
    foundMap.set(code, Array.isArray(entry.resources) ? entry.resources : []);
    if (isRecord(entry.raw)) rawFoundMap.set(code, entry.raw);
  }
  const exportGenreMap = ltxGenreLabelMap(result?.genres);
  const claimStatus = Number(result?.claim?.status ?? 0);
  const claimData = isRecord(result?.claim?.data) ? result.claim.data as Record<string, unknown> : null;
  let batchError = "";
  if (result?.claim?.error) {
    batchError = String(result.claim.error).slice(0, 120);
  } else if (claimStatus === 429) {
    batchError = "LTX_DAILY_QUOTA_EXCEEDED";
  } else if (claimStatus === 401 || claimStatus === 403) {
    batchError = "LTX_GATE_EXPIRED";
  } else if (claimStatus >= 300) {
    batchError = `LTX_CLAIM_HTTP_${claimStatus}`;
  } else if (claimData && typeof claimData.error === "string" && claimData.error) {
    const msg = claimData.error;
    batchError = /quota|limit|daily|额度|配额/i.test(msg) ? "LTX_DAILY_QUOTA_EXCEEDED" : msg.slice(0, 120);
  }
  if (batchError === "LTX_GATE_EXPIRED") throw new HttpError(503, "LTX_GATE_EXPIRED");

  const ledger = await readLtxExportLedger(env);
  const skip = await readLtxExportSkip(env);
  let ledgerDirty = false;
  let skipDirty = false;
  let changedSinceLastLedgerWrite = false;
  const claimResults = Array.isArray(claimData?.results) ? claimData.results : [];
  const resultByResourceId = new Map<string, Record<string, unknown>>();
  for (const entry of claimResults) {
    if (!isRecord(entry)) continue;
    const resourceId = typeof entry.resourceId === "string" ? entry.resourceId : "";
    if (resourceId) resultByResourceId.set(resourceId, entry);
  }
  const summarize: Array<Record<string, unknown>> = [];
  let claimedCount = 0;
  let noResourcesCount = 0;
  let failedCount = 0;

  for (const row of rows) {
    const code = row.item_id.toUpperCase();
    const found = foundMap.has(code);
    const rawResources = found ? foundMap.get(code) ?? [] : [];
    const meta = parseLtxResourceMeta(rawResources);
    const rawTarget = rawFoundMap.get(code);
    const parsedTarget = rawTarget ? parseLtxRawItem(rawTarget, exportGenreMap, ts, "ltx_gated_api", Number(row.last_seen_at || 0)) : null;
    let mergedPayloadJson = row.payload_json;
    if (parsedTarget) {
      try {
        const parsedPayload = parseJsonAny(parsedTarget.payload_json);
        const oldPayload = parseJsonAny(row.payload_json);
        if (isRecord(parsedPayload) && isRecord(oldPayload) && !parsedPayload.shot && oldPayload.shot) {
          parsedPayload.shot = oldPayload.shot;
        }
        mergedPayloadJson = JSON.stringify(parsedPayload);
      } catch {
        mergedPayloadJson = parsedTarget.payload_json;
      }
    }
    const baseRow: LtxItemRow = {
      ...row,
      ...(parsedTarget ? {
        title: parsedTarget.title || row.title,
        category: parsedTarget.category || row.category,
        actresses_json: parsedTarget.actresses_json !== "[]" ? parsedTarget.actresses_json : row.actresses_json,
        tags_json: parsedTarget.tags_json !== "[]" ? parsedTarget.tags_json : row.tags_json,
        cover_url: parsedTarget.cover_url || row.cover_url,
        detail_url: parsedTarget.detail_url || row.detail_url,
        published_at: parsedTarget.published_at || row.published_at,
        payload_json: mergedPayloadJson,
      } : {}),
      resource_meta_json: found ? JSON.stringify(meta) : (row.resource_meta_json ?? "[]"),
      link_checked_at: ts,
      updated_at: ts,
    };
    if (!found) {
      failedCount += 1;
      const updated: LtxItemRow = { ...baseRow, link_error: "LTX_NOT_FOUND" };
      const persisted = await persistLtxFetchedRow(env, updated, ts);
      if (!persisted && (updated.magnet || updated.ed2k)) await writeLtxLinkOverlay(env, origin, updated, null, ts);
      summarize.push({ code, status: "not_found", resource_count: 0, links: 0, persisted });
      continue;
    }
    if (meta.length === 0) {
      noResourcesCount += 1;
      const updated: LtxItemRow = { ...baseRow, link_error: "LTX_NO_RESOURCES" };
      const persisted = await persistLtxFetchedRow(env, updated, ts);
      if (!persisted) {
        skip.codes[code] = ts;
        skip.updated_at = ts;
        skipDirty = true;
      }
      if (ledger.items[code]) {
        delete ledger.items[code];
        ledger.updated_at = ts;
        ledgerDirty = true;
      }
      summarize.push({ code, status: "no_resources", resource_count: 0, links: 0, persisted });
      continue;
    }
    // applyLtxClaimDataInMemory 会消费 results 中全部条目，必须按本番号资源 id 过滤，否则会把同批其他番号链接串进来。
    const metaIds = new Set(meta.map((item) => item.id));
    const ownResults: unknown[] = [];
    for (const entry of claimResults) {
      if (!isRecord(entry)) continue;
      const rid = typeof entry.resourceId === "string" ? entry.resourceId : "";
      if (rid && metaIds.has(rid)) ownResults.push(entry);
    }
    const ownClaimData: Record<string, unknown> = {
      results: ownResults,
      quota: claimData?.quota ?? null,
    };
    const rowClaimError = batchError || (typeof claimData?.error === "string" ? claimData.error : "");
    if (rowClaimError) ownClaimData.error = rowClaimError;
    const hadPlayableBefore = ltxExportPlayableLinks(row, null).length > 0;
    const outcome = applyLtxClaimDataInMemory({ ...baseRow, link_error: "" }, ownClaimData, ts);
    let finalError = outcome.error || "";
    if (batchError && !outcome.changed) finalError = batchError;
    else if (batchError && outcome.changed) finalError = outcome.error || batchError;
    // 已有可播放链接的条目，claim 返回空（例如此前已领取过）不应标记为 partial/失败。
    if (hadPlayableBefore && !batchError && finalError === "LTX_CLAIM_EMPTY") finalError = "";
    const updated: LtxItemRow = {
      ...baseRow,
      magnet: outcome.row.magnet || baseRow.magnet,
      ed2k: outcome.row.ed2k || baseRow.ed2k,
      claimed_links_json: outcome.row.claimed_links_json ?? baseRow.claimed_links_json ?? "[]",
      link_checked_at: ts,
      link_error: finalError,
      updated_at: ts,
    };
    const hasPlayable = Boolean(updated.magnet || updated.ed2k || parseLtxClaimedLinks(updated).length > 0);
    const persisted = await persistLtxFetchedRow(env, updated, ts);
    if (!persisted && hasPlayable) {
      const quotaForOverlay = ltxPoolEnabled(env)
        ? await getLtxEffectiveQuota(env, ts)
        : pickNewerLtxQuota(await getLtxClaimQuota(env.DB), (claimData?.quota as LtxClaimQuota) ?? null, ts);
      await writeLtxLinkOverlay(env, origin, updated, quotaForOverlay, ts);
    }
    const links = ltxExportPlayableLinks(updated, null);
    if (hasPlayable) {
      claimedCount += 1;
      if (!persisted) {
        ledger.items[code] = {
          magnet: updated.magnet || links.find((link) => link.toLowerCase().startsWith("magnet:")) || "",
          ed2k: updated.ed2k || links.find((link) => link.toLowerCase().startsWith("ed2k:")) || "",
          links,
          resource_count: meta.length,
          checked_at: ts,
          error: finalError,
        };
        ledger.updated_at = ts;
        ledgerDirty = true;
        changedSinceLastLedgerWrite = true;
        if (skip.codes[code]) {
          delete skip.codes[code];
          skip.updated_at = ts;
          skipDirty = true;
        }
      } else if (ledger.items[code]) {
        delete ledger.items[code];
        ledger.updated_at = ts;
        ledgerDirty = true;
      }
    } else {
      failedCount += 1;
      if (!persisted && /NO_RESOURCES/i.test(finalError)) {
        skip.codes[code] = ts;
        skip.updated_at = ts;
        skipDirty = true;
      }
    }
    summarize.push({
      code,
      status: hasPlayable ? (finalError ? "partial" : "claimed") : "failed",
      resource_count: meta.length,
      links: links.length,
      error: finalError,
      persisted,
    });
  }

  const claimQuota = isRecord(claimData?.quota) ? claimData.quota as LtxClaimQuota : null;
  const poolQuota = ltxPoolEnabled(env) ? await getLtxPoolQuotaSummary(env, ts) : null;
  const quota = poolQuota ?? pickNewerLtxQuota(await getLtxClaimQuota(env.DB), claimQuota ?? ledger.quota, ts);
  await persistLtxClaimQuota(env, claimQuota, ts);
  if (quota) {
    ledger.quota = quota;
    ledgerDirty = true;
  }
  if (ledgerDirty || changedSinceLastLedgerWrite) await writeLtxExportLedger(env, ledger);
  if (skipDirty) await writeLtxExportSkip(env, skip);
  const state: LtxExportFillState = {
    ...previousState,
    last_run_at: ts,
    last_claimed: claimedCount,
    last_processed: rows.length,
    last_error: batchError,
    runs: previousState.runs + 1,
    claimed_total: previousState.claimed_total + claimedCount,
    last_quota: quota,
    last_auto_at: options.auto ? ts : previousState.last_auto_at,
  };
  await writeLtxExportFillState(env, state);
  return {
    ok: true,
    processed: rows.length,
    claimed: claimedCount,
    no_resources: noResourcesCount,
    failed: failedCount,
    batch_error: batchError,
    quota,
    results: summarize,
    fill: state,
    d1_write_paused: ltxWritePaused(env),
  };
}

let ltxExportFillInFlight = false;

function kickLtxExportTxtBuildError(error: unknown): never {
  if (error instanceof HttpError) throw error;
  throw new HttpError(500, error instanceof Error ? error.message.slice(0, 120) : "LTX_EXPORT_FAILED");
}

app.on(["GET", "HEAD"], "/api/jav/hls/:token/:sig/index.m3u8", async (c) => {
  return serveHlsPlaylist(c, c.req.param("token"), c.req.param("sig"));
});

app.on(["GET", "HEAD"], "/api/jav/hls/s/:sid/f/:encoded", async (c) => {
  return serveHlsSegment(c, c.req.param("sid"), "f", c.req.param("encoded"));
});

app.on(["GET", "HEAD"], "/api/jav/hls/s/:sid/x/:encoded", async (c) => {
  return serveHlsSegment(c, c.req.param("sid"), "x", c.req.param("encoded"));
});

app.get("/api/cover", async (c) => {
  return serveCoverProxy(c.req.url, (() => {
    try {
      return c.executionCtx;
    } catch {
      return null;
    }
  })());
});

// ---- LTX routes ----

app.get("/api/ltx/export/meta", async (c) => {
  const origin = new URL(c.req.url).origin;
  const ts = now();
  const overview = await computeLtxExportOverview(c.env);
  return c.json({
    ok: true,
    version: VERSION,
    generated_at: ts,
    ...overview.stats,
    link_quota: overview.quota,
    fill: overview.fill,
    endpoints: {
      txt_ready: `${origin}/api/ltx/export?format=txt`,
      txt_all: `${origin}/api/ltx/export?format=txt&scope=all&download=0`,
      json_all: `${origin}/api/ltx/export?format=json&scope=all&limit=200&offset=0`,
      json_ready: `${origin}/api/ltx/export?format=json&scope=ready&limit=200&offset=0`,
      fill_admin: `${origin}/api/admin/ltx/export/fill`,
      autofill_admin: `${origin}/api/admin/ltx/export/autofill`,
    },
    notes: [
      "上游 /api/items/query 只返回资源元数据，真实磁力/ed2k 必须通过 /api/resources/claim 领取；源站当前对访客会话有每日领取额度限制（实测 60 部/日，服务端返回 quota/429），部署到云端不会改变这个上限，所以云端补链只能按额度分批进行，不能一次导出全站真实链接。",
      "目录实时口径：KV 头部快照每 3 分钟自动刷新（D1 写暂停期间也刷新），total_items/catalog_live_total 反映源站最新 total，并优先合并最新条目；D1 全量对账仍按 7 天一轮兜底历史条目与下架清理。",
      "format=txt 即时导出当前云端已领取的磁力/ed2k（按女优→番号→链接），scope=all 会导出全站目录并把未领取条目标注为“暂无链接，待云端领取”。",
      "scope=json 全站分页导出包含实时目录与当前可用链接，适合客户端循环翻页拼接完整文件。",
      "补链接口 POST /api/admin/ltx/export/fill 每次最多处理 40 个番号（一次浏览器会话）；上游有每日领取额度，可按批调用。",
      "Cron 自动补链开关默认关闭（POST /api/admin/ltx/export/autofill），避免占用普通详情刷新所需的 Browser Rendering 每日额度。",
    ],
  });
});

app.get("/api/ltx/export", async (c) => {
  try {
    const formatRaw = (c.req.query("format") || "txt").trim().toLowerCase();
    if (formatRaw !== "txt" && formatRaw !== "json") throw new HttpError(400, "INVALID_FORMAT");
    const filter = parseLtxExportFilter((key) => c.req.query(key));
    const origin = new URL(c.req.url).origin;
    const ts = now();
    const overview = await computeLtxExportOverview(c.env);

    if (formatRaw === "json") {
      const scopeRaw = (c.req.query("scope") || "all").trim().toLowerCase();
      if (scopeRaw !== "all" && scopeRaw !== "ready") throw new HttpError(400, "INVALID_SCOPE");
      const scope = scopeRaw as "all" | "ready";
      const limit = parseLtxExportLimit(c.req.query("limit"), 200, 500);
      const offset = parseOffset(c.req.query("offset"));
      if (scope === "ready") {
        const filtered = overview.linked.filter(({ row }) => matchesLtxExportFilter(row, filter));
        const slice = filtered.slice(offset, offset + limit);
        const nextOffset = offset + slice.length < filtered.length ? offset + slice.length : null;
        const meta = ltxExportMetaAll(filtered);
        return c.json({
          ok: true,
          format: "json",
          scope,
          generated_at: ts,
          total: filtered.length,
          limit,
          offset,
          has_more: nextOffset !== null,
          next_offset: nextOffset,
          stats: { ...overview.stats, ...meta },
          link_quota: overview.quota,
          items: slice.map(({ row, entry, links }) => serializeLtxExportItem(row, entry, links)),
        });
      }
      const { whereSql, binds } = buildLtxExportSqlFilter(filter);
      const overlayRows = ltxLiveNewOverlay(await readLtxLiveHead(c.env))
        .filter((row) => matchesLtxExportFilter(row, filter));
      let total = 0;
      let rows: LtxItemRow[] = [];
      if (overlayRows.length > 0) {
        const d1CountRow = await c.env.DB.prepare(`SELECT COUNT(*) AS count FROM ltx_items ${whereSql}`)
          .bind(...binds).first<{ count: number }>();
        total = (d1CountRow?.count ?? 0) + overlayRows.length;
        const d1PageSql = `SELECT item_id, code, title, category, actresses_json, tags_json, magnet, ed2k,
                  claimed_links_json, resource_meta_json, link_checked_at, link_error,
                  published_at, active, updated_at,
                  CASE WHEN actresses_json = '[]' OR actresses_json = '' THEN payload_json ELSE '{}' END AS payload_json
           FROM ltx_items ${whereSql}
           ORDER BY updated_at DESC, published_at DESC, item_id ASC LIMIT ? OFFSET ?`;
        if (offset < overlayRows.length) {
          rows = overlayRows.slice(offset, offset + limit);
          if (rows.length < limit) {
            const remaining = limit - rows.length;
            const d1Page = await c.env.DB.prepare(d1PageSql).bind(...binds, remaining, 0).all<LtxItemRow>();
            rows.push(...(d1Page.results ?? []));
          }
        } else {
          const d1Page = await c.env.DB.prepare(d1PageSql).bind(...binds, limit, offset - overlayRows.length).all<LtxItemRow>();
          rows = d1Page.results ?? [];
        }
      } else {
        const [countRow, pageRes] = await Promise.all([
          c.env.DB.prepare(`SELECT COUNT(*) AS count FROM ltx_items ${whereSql}`).bind(...binds).first<{ count: number }>(),
          c.env.DB.prepare(
            `SELECT item_id, code, title, category, actresses_json, tags_json, magnet, ed2k,
                    claimed_links_json, resource_meta_json, link_checked_at, link_error,
                    published_at, active, updated_at,
                    CASE WHEN actresses_json = '[]' OR actresses_json = '' THEN payload_json ELSE '{}' END AS payload_json
             FROM ltx_items ${whereSql}
             ORDER BY updated_at DESC, published_at DESC, item_id ASC LIMIT ? OFFSET ?`,
          ).bind(...binds, limit, offset).all<LtxItemRow>(),
        ]);
        total = countRow?.count ?? 0;
        rows = pageRes.results ?? [];
      }
      const ledger = overview.ledger;
      const items = rows.map((row) => {
        const entry = ledger.items[row.item_id.toUpperCase()] ?? null;
        const links = ltxExportPlayableLinks(row, entry);
        return serializeLtxExportItem(row, entry, links);
      });
      const nextOffset = offset + rows.length < total ? offset + rows.length : null;
      return c.json({
        ok: true,
        format: "json",
        scope,
        generated_at: ts,
        total,
        limit,
        offset,
        has_more: nextOffset !== null,
        next_offset: nextOffset,
        stats: { ...overview.stats, ...ltxExportMetaAll(overview.linked) },
        link_quota: overview.quota,
        items,
      });
    }

    const scopeRaw = (c.req.query("scope") || "ready").trim().toLowerCase();
    if (scopeRaw !== "all" && scopeRaw !== "ready") throw new HttpError(400, "INVALID_SCOPE");
    const scope = scopeRaw as "all" | "ready";
    let entries: Array<{ row: LtxItemRow; links: string[] }> = [];
    let totalItems = Number(overview.stats.total_items ?? 0);
    if (scope === "ready") {
      const filtered = overview.linked.filter(({ row }) => matchesLtxExportFilter(row, filter));
      entries = filtered.map(({ row, links }) => ({ row, links }));
      if (hasLtxExportFilter(filter)) totalItems = await countLtxExportFilteredTotal(c.env.DB, filter);
    } else {
      const { whereSql, binds } = buildLtxExportSqlFilter(filter);
      const rowsRes = await c.env.DB.prepare(
        `SELECT item_id, code, title, category, actresses_json, tags_json, magnet, ed2k,
                claimed_links_json, link_checked_at, link_error, published_at, active, updated_at,
                CASE WHEN actresses_json = '[]' OR actresses_json = '' THEN payload_json ELSE '{}' END AS payload_json
         FROM ltx_items ${whereSql}
         ORDER BY published_at DESC, item_id ASC`,
      ).bind(...binds).all<LtxItemRow>();
      const ledger = overview.ledger;
      const d1Rows = rowsRes.results ?? [];
      const live = await readLtxLiveHead(c.env);
      const d1CodeSet = new Set(d1Rows.map((row) => row.item_id.toUpperCase()));
      const overlayRows = ltxLiveNewOverlay(live)
        .filter((row) => matchesLtxExportFilter(row, filter))
        .filter((row) => !d1CodeSet.has(row.item_id.toUpperCase()));
      const rows = overlayRows.length > 0 ? [...overlayRows, ...d1Rows] : d1Rows;
      totalItems = rows.length;
      entries = rows.map((row) => ({
        row,
        links: ltxExportPlayableLinks(row, ledger.items[row.item_id.toUpperCase()] ?? null),
      }));
    }
    const built = buildLtxExportTxt(entries, { totalItems, scope, generatedAt: ts, filters: filter });
    const stamp = new Date(ts + 8 * 60 * 60 * 1000).toISOString().replace(/[-:]/g, "").replace("T", "").slice(0, 14);
    const filename = `LTX全站磁力_ed2k_${stamp}.txt`;
    const download = c.req.query("inline") === "1" ? false : c.req.query("download") !== "0";
    const headers = new Headers();
    headers.set("content-type", "text/plain; charset=utf-8");
    headers.set("cache-control", "public, max-age=30");
    headers.set("x-ltx-export-scope", scope);
    headers.set("x-ltx-export-total", String(totalItems));
    headers.set("x-ltx-export-linked", String(built.linkedItems));
    headers.set("x-ltx-export-unique-links", String(built.uniqueLinks));
    headers.set("x-ltx-export-actress-groups", String(built.actressGroups));
    if (download) headers.set("content-disposition", ltxExportContentDisposition(filename));
    else headers.set("content-disposition", `inline; filename="LTX-export-${stamp}.txt"`);
    return new Response(built.text, { status: 200, headers });
  } catch (error) {
    kickLtxExportTxtBuildError(error);
  }
});

app.get("/api/ltx/items", async (c) => {
  // 列表只读缓存中的 live head，不在用户浏览/点详情时抢占 Browser Rendering 额度；
  // 实时页头刷新由 /api/ltx/stats 与 Cron 在后台触发。
  const where: string[] = ["active = 1"];
  const binds: unknown[] = [];
  const q = (c.req.query("q") ?? "").trim();
  const category = (c.req.query("category") ?? "").trim();
  const actress = (c.req.query("actress") ?? "").trim();
  const since = parseNonNegativeTimestamp(c.req.query("since"), "since");
  if (q) {
    const term = likeTerm(q);
    where.push("(title LIKE ? ESCAPE '\\' OR code LIKE ? ESCAPE '\\' OR item_id LIKE ? ESCAPE '\\' OR actresses_json LIKE ? ESCAPE '\\' OR tags_json LIKE ? ESCAPE '\\' OR payload_json LIKE ? ESCAPE '\\')");
    binds.push(term, term, term, term, term, term);
  }
  if (category) {
    where.push("category = ?");
    binds.push(category);
  }
  if (actress) {
    where.push("actresses_json LIKE ? ESCAPE '\\'");
    binds.push(likeTerm(actress));
  }
  if (since !== null) {
    where.push("updated_at > ?");
    binds.push(since);
  }
  const limit = parseLimit(c.req.query("limit"), 20, 200);
  const offset = parseOffset(c.req.query("offset"));
  const origin = new URL(c.req.url).origin;
  if (offset === 0 && !q && !category && !actress && since === null) {
    // 用户打开 LTX 目录首页时按 3 分钟新鲜度触发后台页头刷新（waitUntil 非阻塞），
    // 保持实时对齐源站，同时 Cron 仅每 30 分钟低频兜底，减少浏览器额度消耗。
    kickLtxAutoRefresh(c);
  }
  const state = await getLtxCatalogState(c.env.DB);
  const live = await readLtxLiveHead(c.env);
  const qLower = q.toLowerCase();
  const actressLower = actress.toLowerCase();
  const overlayRows = ltxLiveNewOverlay(live).filter((row) => {
    if (category && row.category !== category) return false;
    if (actress && !String(row.actresses_json ?? "").toLowerCase().includes(actressLower)) return false;
    if (since !== null && (row.updated_at ?? 0) <= since) return false;
    if (q) {
      const haystack = [
        row.item_id,
        row.code,
        row.title,
        row.category,
        row.actresses_json,
        row.tags_json,
        row.payload_json,
      ].join("\n").toLowerCase();
      if (!haystack.includes(qLower)) return false;
    }
    return true;
  });
  const whereSql = `WHERE ${where.join(" AND ")}`;
  if (overlayRows.length > 0) {
    const d1Count = await c.env.DB.prepare(`SELECT COUNT(*) AS count FROM ltx_items ${whereSql}`)
      .bind(...binds).first<{ count: number }>();
    const total = (d1Count?.count ?? 0) + overlayRows.length;
    const pageRows: LtxItemRow[] = [];
    if (offset < overlayRows.length) {
      pageRows.push(...overlayRows.slice(offset, offset + limit));
      if (pageRows.length < limit) {
        const remaining = limit - pageRows.length;
        const d1Res = await c.env.DB.prepare(
          `SELECT * FROM ltx_items ${whereSql} ORDER BY updated_at DESC, published_at DESC, item_id ASC LIMIT ? OFFSET ?`,
        ).bind(...binds, remaining, 0).all<LtxItemRow>();
        pageRows.push(...(d1Res.results ?? []));
      }
    } else {
      const d1Res = await c.env.DB.prepare(
        `SELECT * FROM ltx_items ${whereSql} ORDER BY updated_at DESC, published_at DESC, item_id ASC LIMIT ? OFFSET ?`,
      ).bind(...binds, limit, offset - overlayRows.length).all<LtxItemRow>();
      pageRows.push(...(d1Res.results ?? []));
    }
    return c.json({
      ok: true,
      items: pageRows.map((row) => serializeLtxItem(row, origin)),
      total,
      catalog_total: Math.max(live?.remote_total ?? 0, state?.total ?? 0, total),
      catalog_live_total: live?.remote_total ?? null,
      catalog_live_fetched_at: live?.fetched_at ?? null,
      catalog_overlay_items: overlayRows.length,
      sync_in_progress: ltxSyncActive(c.env, state),
      limit,
      offset,
    });
  }
  const totalRow = await c.env.DB.prepare(
    `SELECT COUNT(*) AS count FROM ltx_items ${whereSql}`,
  ).bind(...binds).first<{ count: number }>();
  const result = await c.env.DB.prepare(
    `SELECT * FROM ltx_items ${whereSql}
     ORDER BY updated_at DESC, published_at DESC, item_id ASC LIMIT ? OFFSET ?`,
  ).bind(...binds, limit, offset).all<LtxItemRow>();
  return c.json({
    ok: true,
    items: (result.results ?? []).map((row) => serializeLtxItem(row, origin)),
    total: totalRow?.count ?? 0,
    catalog_total: Math.max(state?.total ?? 0, live?.remote_total ?? 0, totalRow?.count ?? 0),
    catalog_live_total: live?.remote_total ?? null,
    catalog_live_fetched_at: live?.fetched_at ?? null,
    catalog_overlay_items: 0,
    sync_in_progress: ltxSyncActive(c.env, state),
    limit,
    offset,
  });
});

type LtxCodesSnapshot = {
  at: number;
  stateSyncedAt: number | null;
  liveFetchedAt: number | null;
  codes: string[];
  cached: Set<string>;
};

let ltxCodesCache: LtxCodesSnapshot | null = null;

async function loadLtxCodesSnapshot(env: Bindings, state: LtxCatalogStateRow | null, live: LtxLiveHead | null): Promise<LtxCodesSnapshot> {
  const ts = now();
  const stateSyncedAt = state?.synced_at ?? null;
  const liveFetchedAt = live?.fetched_at ?? null;
  if (
    ltxCodesCache
    && ts - ltxCodesCache.at < 30_000
    && ltxCodesCache.stateSyncedAt === stateSyncedAt
    && ltxCodesCache.liveFetchedAt === liveFetchedAt
  ) {
    return ltxCodesCache;
  }
  let codes: string[] = [];
  if (state) {
    try {
      const parsed = JSON.parse(state.codes_json) as unknown;
      if (Array.isArray(parsed)) codes = parsed.filter((item): item is string => typeof item === "string");
    } catch {
      codes = [];
    }
  }
  const cachedRows = await env.DB.prepare("SELECT item_id FROM ltx_items WHERE active = 1")
    .all<{ item_id: string }>();
  const cached = new Set((cachedRows.results ?? []).map((row) => row.item_id.toUpperCase()));
  const seenCodes = new Set(codes.map((code) => code.toUpperCase()));
  for (const row of cachedRows.results ?? []) {
    const code = String(row.item_id || "").toUpperCase();
    if (!code || seenCodes.has(code)) continue;
    seenCodes.add(code);
    codes.push(code);
  }
  for (const row of live?.items ?? []) {
    const code = String(row.item_id || "").toUpperCase();
    if (!code || seenCodes.has(code)) continue;
    seenCodes.add(code);
    codes.push(code);
    cached.add(code);
  }
  const snapshot: LtxCodesSnapshot = { at: ts, stateSyncedAt, liveFetchedAt, codes, cached };
  ltxCodesCache = snapshot;
  return snapshot;
}

app.get("/api/ltx/codes", async (c) => {
  const limit = parseLimit(c.req.query("limit"), 100, 500);
  const offset = parseOffset(c.req.query("offset"));
  const q = (c.req.query("q") ?? "").trim().toUpperCase();
  const state = await getLtxCatalogState(c.env.DB);
  const live = await readLtxLiveHead(c.env);
  const snapshot = await loadLtxCodesSnapshot(c.env, state, live);
  const matched = q ? snapshot.codes.filter((code) => code.toUpperCase().includes(q)) : snapshot.codes;
  const slice = matched.slice(offset, offset + limit);
  return c.json({
    ok: true,
    total_codes: snapshot.codes.length,
    catalog_live_total: live?.remote_total ?? null,
    catalog_live_fetched_at: live?.fetched_at ?? null,
    matched: matched.length,
    synced_at: state?.synced_at ?? null,
    limit,
    offset,
    items: slice.map((code) => ({ code, cached: snapshot.cached.has(code.toUpperCase()) })),
  });
});

let ltxDetailFastInFlight = new Set<string>();

function kickLtxDetailFastClaim(
  c: { env: Bindings; executionCtx?: any },
  itemId: string,
  origin: string,
): void {
  const code = itemId.toUpperCase();
  if (ltxDetailFastInFlight.has(code)) return;
  ltxDetailFastInFlight.add(code);
  const task = (async () => {
    if (c.env.LTX_CACHE) {
      try {
        const markerKey = `ltx:detail:claiming:${code}`;
        if (await c.env.LTX_CACHE.get(markerKey)) return;
        await c.env.LTX_CACHE.put(markerKey, "1", { expirationTtl: 45 });
      } catch {
        // KV 去重失败不阻塞领取
      }
    }
    const ts = now();
    try {
      const row = await c.env.DB.prepare("SELECT * FROM ltx_items WHERE item_id = ?").bind(code).first<LtxItemRow>();
      if (row && parseLtxRowResourceMeta(row).length > 0) {
        await claimLtxLinksForRow(c.env, row, ts, origin);
        return;
      }
      const got = await fetchLtxGatedItemWithClaim(c.env, code, ts, []);
      let nextRow = got.row;
      let claimError = got.claimError;
      if (got.claimData) {
        const outcome = applyLtxClaimDataInMemory(nextRow, got.claimData, ts);
        nextRow = outcome.row;
        if (outcome.error && !claimError) claimError = outcome.error;
      }
      if (!nextRow.magnet && !nextRow.ed2k && parseLtxRowResourceMeta(nextRow).length === 0) {
        nextRow = { ...nextRow, link_checked_at: now(), link_error: "LTX_NO_RESOURCES" };
        if (!claimError) claimError = "LTX_NO_RESOURCES";
      }
      await persistLtxFetchedRow(c.env, nextRow, ts);
      const quota = ltxPoolEnabled(c.env) ? await getLtxPoolQuotaSummary(c.env, now()) : null;
      if (quota) await writeLtxLinkOverlay(c.env, origin, nextRow, quota, now());
      if (claimError) console.warn(`ltx fast detail claim ${code}: ${claimError}`);
    } catch (error) {
      const errorCode = error instanceof HttpError ? error.message : "LTX_FETCH_FAILED";
      console.warn(`ltx fast detail claim failed ${code}: ${errorCode}`);
      try {
        const row = await c.env.DB.prepare("SELECT * FROM ltx_items WHERE item_id = ?").bind(code).first<LtxItemRow>();
        if (row && !row.magnet && !row.ed2k) {
          await persistLtxFetchedRow(c.env, { ...row, link_checked_at: now(), link_error: errorCode, updated_at: now() }, now());
        }
      } catch {
        // 忽略失败状态落库错误
      }
    }
  })().finally(() => {
    ltxDetailFastInFlight.delete(code);
  });
  if (c.executionCtx) c.executionCtx.waitUntil(task.catch(() => undefined));
  else void task.catch(() => undefined);
}

app.get("/api/ltx/items/:itemId", async (c) => {
  const itemId = parseLtxItemId(c.req.param("itemId"));
  const refresh = c.req.query("refresh") === "1" || c.req.query("refresh") === "true";
  const origin = new URL(c.req.url).origin;
  const ts = now();
  let row = await c.env.DB.prepare("SELECT * FROM ltx_items WHERE item_id = ?").bind(itemId).first<LtxItemRow>();
  if (!row) {
    const live = await readLtxLiveHead(c.env);
    const liveRow = live?.items.find((entry) => String(entry.item_id || "").toUpperCase() === itemId) ?? null;
    if (liveRow) row = { ...liveRow, item_id: itemId };
  }
  const overlay = await readLtxLinkOverlay(c.env, itemId, origin);
  if (overlay) {
    if (!row && overlay.row) row = overlay.row;
    else if (row) row = mergeLtxLinkOverlayRow(row, overlay);
  }
  // 导出补链账本里已经领取过的链接直接复用，避免详情页重复提示“暂无磁力 / ed2k 资源记录”
  // 或重复消耗每日领取额度。
  const exportLedger = await readLtxExportLedger(c.env);
  const ledgerEntry = exportLedger.items[itemId.toUpperCase()] ?? null;
  if (row && ledgerEntry && (ledgerEntry.magnet || ledgerEntry.ed2k || ledgerEntry.links.length > 0)) {
    const existingClaimed = parseLtxClaimedLinks(row);
    const ledgerClaimed: LtxClaimedLink[] = ledgerEntry.links.map((link, index) => ({
      id: `ledger:${index}`,
      link,
      type: link.toLowerCase().startsWith("ed2k:") ? "ed2k" : "magnet",
      name: "",
      size: 0,
      pending: false,
      added_at: 0,
      claimed_at: ledgerEntry.checked_at || ts,
    }));
    row = {
      ...row,
      magnet: row.magnet || ledgerEntry.magnet || "",
      ed2k: row.ed2k || ledgerEntry.ed2k || "",
      claimed_links_json: existingClaimed.length > 0 ? (row.claimed_links_json ?? "[]") : JSON.stringify(ledgerClaimed),
      link_error: "",
    };
  }
  const initialPoolQuota = ltxPoolEnabled(c.env) ? await getLtxPoolQuotaSummary(c.env, ts) : null;
  let quota = initialPoolQuota ?? pickNewerLtxQuota(
    await getLtxClaimQuota(c.env.DB),
    pickNewerLtxQuota(overlay?.quota ?? null, exportLedger.quota ?? null, ts),
    ts,
  );
  let fetched = false;
  let fetchError = "";
  let linkClaimError = "";
  let claimAttempted = false;
  const rowMetaBefore = row ? parseLtxRowResourceMeta(row) : [];
  const rowMissingLinkMeta = Boolean(row && !row.magnet && !row.ed2k && rowMetaBefore.length === 0);
  const quotaExhaustedBefore = Boolean(
    quota
    && typeof quota.resetAt === "number" && quota.resetAt > ts
    && typeof quota.remaining === "number" && quota.remaining <= 0,
  );
  // 缓存行没有资源元数据（旧同步留下的空 resources / 新版本上游 linkId 未落库）时，
  // 自动补抓一次详情并领取链接，避免用户看到的链接卡片永远提示“暂无磁力 / ed2k 资源记录”；
  // 同一行 10 分钟内只自动重抓一次，避免对真正无资源的条目反复启动浏览器任务。
  const autoRefreshMissingLinkMeta = rowMissingLinkMeta
    && (!(row?.link_error || "") || row?.link_error === "LTX_NO_RESOURCES")
    && ts - Number(row?.link_checked_at || 0) >= 10 * 60 * 1000
    && !quotaExhaustedBefore;
  // 秒开详情：fast=1 时不阻塞等待浏览器领取，先立即返回缓存元数据，
  // 后台立刻启动领取任务，iOS 通过轮询同一个详情接口自动拿到链接。
  const fastMode = c.req.query("fast") === "1";
  if (fastMode && !refresh && row) {
    const hasPlayable = Boolean(row.magnet || row.ed2k || parseLtxClaimedLinks(row).length > 0);
    const recentFailure = Boolean(row.link_error) && ts - Number(row.link_checked_at || 0) < 60_000;
    if (hasPlayable) {
      const fastQuota = quota ?? await getLtxEffectiveQuota(c.env, now(), quota);
      return c.json({
        ok: true,
        item: serializeLtxItem(row, origin),
        fetched: false,
        ...(fastQuota ? { link_quota: fastQuota } : {}),
      });
    }
    if (!hasPlayable && !recentFailure && !quotaExhaustedBefore) {
      kickLtxDetailFastClaim(c, itemId, origin);
      const fastQuota = quota ?? await getLtxEffectiveQuota(c.env, now(), quota);
      return c.json({
        ok: true,
        item: serializeLtxItem(row, origin),
        fetched: false,
        link_pending: true,
        ...(fastQuota ? { link_quota: fastQuota } : {}),
      });
    }
    if (!hasPlayable && recentFailure) {
      const fastQuota = quota ?? await getLtxEffectiveQuota(c.env, now(), quota);
      return c.json({
        ok: true,
        item: serializeLtxItem(row, origin),
        fetched: false,
        ...(row.link_error ? { link_error: row.link_error } : {}),
        ...(fastQuota ? { link_quota: fastQuota } : {}),
      });
    }
  }
  if (!row || refresh || autoRefreshMissingLinkMeta) {
    let fresh: LtxItemRow | null = null;
    let combinedClaimData: Record<string, unknown> | null = null;
    let combinedClaimError = "";
    if (hasLtxGate(c.env) && c.env.BROWSER) {
      try {
        const existingRow = row;
        const existingMeta = existingRow ? parseLtxRowResourceMeta(existingRow) : [];
        const existingClaimed = existingRow ? parseLtxClaimedLinks(existingRow) : [];
        const skipIds = new Set(existingClaimed.map((entry) => entry.id));
        for (const meta of existingMeta) {
          if ((meta.type === "magnet" && existingRow?.magnet) || (meta.type === "ed2k" && existingRow?.ed2k)) skipIds.add(meta.id);
        }
        const got = await fetchLtxGatedItemWithClaim(c.env, itemId, ts, Array.from(skipIds));
        fresh = got.row;
        combinedClaimData = got.claimData;
        combinedClaimError = got.claimError;
        claimAttempted = true;
      } catch (error) {
        fetchError = error instanceof HttpError ? error.message : "LTX_FETCH_FAILED";
      }
    } else if (hasLtxGate(c.env)) {
      try {
        fresh = await fetchLtxGatedItem(c.env, itemId, ts);
      } catch (error) {
        fetchError = error instanceof HttpError ? error.message : "LTX_FETCH_FAILED";
      }
    }
    if (!fresh && !row) {
      try {
        fresh = await fetchLtxDetailItem(itemId, ts);
        fetchError = "";
      } catch (error) {
        const publicError = error instanceof HttpError ? error.message : "LTX_FETCH_FAILED";
        if (!fetchError) fetchError = publicError;
      }
    }
    if (fresh) {
      let nextRow: LtxItemRow = fresh;
      if (row && row.item_id === itemId) {
        nextRow = {
          ...nextRow,
          magnet: nextRow.magnet || row.magnet || "",
          ed2k: nextRow.ed2k || row.ed2k || "",
          claimed_links_json: nextRow.claimed_links_json && nextRow.claimed_links_json !== "[]"
            ? nextRow.claimed_links_json
            : (row.claimed_links_json ?? "[]"),
          link_error: nextRow.magnet || nextRow.ed2k
            ? ""
            : (nextRow.link_error || row.link_error || ""),
        };
      }
      if (combinedClaimData) {
        const outcome = applyLtxClaimDataInMemory(nextRow, combinedClaimData, now());
        nextRow = outcome.row;
        if (outcome.error) combinedClaimError = outcome.error;
        const poolQuotaAfterClaim = ltxPoolEnabled(c.env) ? await getLtxPoolQuotaSummary(c.env, now()) : null;
        quota = poolQuotaAfterClaim ?? pickNewerLtxQuota(quota, outcome.quota, now());
        await persistLtxClaimQuota(c.env, outcome.quota, now());
      }
      if (!nextRow.magnet && !nextRow.ed2k && parseLtxRowResourceMeta(nextRow).length === 0) {
        nextRow = { ...nextRow, link_checked_at: now(), link_error: "LTX_NO_RESOURCES" };
        if (!combinedClaimError) combinedClaimError = "LTX_NO_RESOURCES";
      }
      // 详情/领取不走 D1 写暂停：优先保证响应返回真实链接，D1 可写时再异步落库。
      await persistLtxFetchedRow(c.env, nextRow, ts);
      row = nextRow;
      fetched = true;
      fetchError = "";
      if (combinedClaimData || nextRow.magnet || nextRow.ed2k) {
        await writeLtxLinkOverlay(c.env, origin, nextRow, quota, now());
      }
      if (combinedClaimError) linkClaimError = combinedClaimError;
    } else if (autoRefreshMissingLinkMeta && fetchError) {
      claimAttempted = true;
      linkClaimError = fetchError;
    }
  }
  if (!row) {
    const status = fetchError === "LTX_ITEM_NOT_FOUND" ? 404 : 502;
    throw new HttpError(status, fetchError || "LTX_ITEM_NOT_FOUND");
  }
  if (!claimAttempted && hasLtxGate(c.env) && (!row.magnet || !row.ed2k)) {
    const claim = await claimLtxLinksForRow(c.env, row, now(), origin);
    row = claim.row;
    quota = ltxPoolEnabled(c.env) ? (claim.quota ?? await getLtxEffectiveQuota(c.env, now(), quota)) : pickNewerLtxQuota(quota, claim.quota, now());
    if (claim.error) linkClaimError = claim.error;
  }
  if (!quota) quota = await getLtxEffectiveQuota(c.env, now(), quota);
  return c.json({
    ok: true,
    item: serializeLtxItem(row, origin),
    fetched,
    ...(fetchError ? { stale: true, fetch_error: fetchError } : {}),
    ...(linkClaimError ? { link_claim_error: linkClaimError } : {}),
    ...(quota ? { link_quota: quota } : {}),
  });
});

app.get("/api/ltx/stats", async (c) => {
  kickLtxAutoRefresh(c);
  const counts = await c.env.DB.prepare(
    `SELECT COUNT(*) AS total,
            COALESCE(SUM(CASE WHEN active = 1 THEN 1 ELSE 0 END), 0) AS active_items,
            COALESCE(SUM(CASE WHEN active = 1 AND (magnet <> '' OR ed2k <> '') THEN 1 ELSE 0 END), 0) AS links_ready_items,
            MAX(updated_at) AS last_updated
     FROM ltx_items`,
  ).first<{ total: number; active_items: number; links_ready_items: number; last_updated: number | null }>();
  const categories = await c.env.DB.prepare(
    "SELECT category, COUNT(*) AS count FROM ltx_items WHERE active = 1 GROUP BY category ORDER BY count DESC, category ASC",
  ).all<{ category: string; count: number }>();
  const lastRun = await c.env.DB.prepare(
    "SELECT * FROM ltx_sync_runs ORDER BY id DESC LIMIT 1",
  ).first<LtxRunRow>();
  const state = await getLtxCatalogState(c.env.DB);
  const live = await readLtxLiveHead(c.env);
  const ledgerForQuota = await readLtxExportLedger(c.env);
  const fillForQuota = await readLtxExportFillState(c.env);
  const statsPoolQuota = ltxPoolEnabled(c.env) ? await getLtxPoolQuotaSummary(c.env, now()) : null;
  const quota = statsPoolQuota ?? pickNewerLtxQuota(await getLtxClaimQuota(c.env.DB), ledgerForQuota.quota ?? fillForQuota.last_quota, now());
  const liveTotal = live?.remote_total ?? 0;
  const catalogTotal = Math.max(liveTotal, state?.total ?? 0, counts?.active_items ?? 0);
  return c.json({
    ok: true,
    items: counts?.total ?? 0,
    active_items: counts?.active_items ?? 0,
    links_ready_items: counts?.links_ready_items ?? 0,
    last_updated: counts?.last_updated ?? null,
    catalog_codes: catalogTotal,
    catalog_total: catalogTotal,
    catalog_d1_total: state?.total ?? 0,
    catalog_live_total: live ? live.remote_total : null,
    catalog_live_fetched_at: live?.fetched_at ?? null,
    catalog_live_items: live?.items.length ?? 0,
    catalog_live_snapshot: live?.snapshot ?? "",
    catalog_synced_at: state?.synced_at ?? null,
    catalog_snapshot: live?.snapshot || state?.snapshot || "",
    catalog_d1_paused: ltxWritePaused(c.env),
    sync_in_progress: ltxSyncActive(c.env, state),
    sync_offset: state?.sync_offset ?? 0,
    sync_total: state?.sync_total ?? 0,
    gate_configured: hasLtxGate(c.env),
    link_quota: quota,
    categories: categories.results ?? [],
    last_run: lastRun ? serializeLtxRun(lastRun) : null,
  });
});

app.get("/api/admin/ltx/runs", async (c) => {
  const limit = parseLimit(c.req.query("limit"), 20, 100);
  const result = await c.env.DB.prepare(
    "SELECT * FROM ltx_sync_runs ORDER BY id DESC LIMIT ?",
  ).bind(limit).all<LtxRunRow>();
  return c.json({ ok: true, items: (result.results ?? []).map(serializeLtxRun) });
});

function serializeLtxPoolAccount(row: LtxPoolAccountRow): Record<string, unknown> {
  return {
    id: row.id,
    seq: row.seq,
    email: row.email,
    user_id: row.user_id,
    status: row.status,
    enabled: row.enabled === 0 ? false : true,
    has_cookie: Boolean(row.cookie_header),
    quota_tier: row.quota_tier,
    quota_used: row.quota_used,
    quota_limit: row.quota_limit,
    quota_remaining: row.quota_remaining,
    quota_day: row.quota_day,
    quota_reset_at: row.quota_reset_at,
    cooldown_until: row.cooldown_until,
    fail_count: row.fail_count,
    total_claims: row.total_claims,
    last_error: row.last_error,
    last_used_at: row.last_used_at,
    last_checked_at: row.last_checked_at,
    updated_at: row.updated_at ?? 0,
  };
}

app.post("/api/admin/ltx/accounts/sync", async (c) => {
  const body = await readJson(c.req.raw);
  const rawAccounts = body.accounts;
  if (!Array.isArray(rawAccounts) || rawAccounts.length === 0) throw new HttpError(400, "INVALID_ACCOUNTS");
  if (rawAccounts.length > LTX_POOL_SYNC_BATCH_MAX) throw new HttpError(400, "TOO_MANY_ACCOUNTS");
  const ts = now();
  const fallbackResetAt = nextLtxQuotaResetAt(ts);
  const statements: D1PreparedStatement[] = [];
  const seenIds = new Set<string>();
  let skipped = 0;
  for (let i = 0; i < rawAccounts.length; i += 1) {
    const raw = rawAccounts[i];
    if (!isRecord(raw)) { skipped += 1; continue; }
    const seqRaw = Number(raw.seq ?? raw.index ?? i + 1);
    const seq = Number.isFinite(seqRaw) && seqRaw > 0 ? Math.floor(seqRaw) : i + 1;
    const rawId = typeof raw.id === "string" ? raw.id.trim() : "";
    let id = /^[A-Za-z0-9._-]{1,64}$/.test(rawId) ? rawId : `pool-${String(seq).padStart(4, "0")}`;
    if (seenIds.has(id)) id = `${id}-${i + 1}`;
    const email = typeof raw.email === "string" ? raw.email.trim().slice(0, 200) : "";
    const verification = isRecord(raw.verification) ? raw.verification : null;
    const userId = typeof raw.user_id === "string"
      ? raw.user_id.trim().slice(0, 200)
      : typeof raw.userId === "string"
        ? raw.userId.trim().slice(0, 200)
        : typeof verification?.userId === "string"
          ? verification.userId.trim().slice(0, 200)
          : "";
    const rawCookie = cookieHeaderFromUnknown(raw.cookieHeader)
      || cookieHeaderFromUnknown(raw.cookie_header)
      || cookieHeaderFromUnknown(raw.cookies);
    const normalizedCookie = normalizeLtxPoolCookie(rawCookie);
    const jar = parseCookieHeader(normalizedCookie);
    if (!jar.ltx_pass) { skipped += 1; continue; }
    const quotaRaw = raw.quota ?? (verification ? verification.resourceQuota : null);
    const parsedQuota = ltxQuotaFromUnknown(quotaRaw);
    const limit = typeof parsedQuota?.limit === "number" && parsedQuota.limit > 0
      ? parsedQuota.limit
      : typeof parsedQuota?.used === "number" && typeof parsedQuota?.remaining === "number"
        ? parsedQuota.used + parsedQuota.remaining
        : LTX_POOL_DEFAULT_DAILY_LIMIT;
    const used = typeof parsedQuota?.used === "number"
      ? Math.max(0, parsedQuota.used)
      : typeof parsedQuota?.remaining === "number"
        ? Math.max(0, limit - parsedQuota.remaining)
        : 0;
    const remaining = typeof parsedQuota?.remaining === "number"
      ? Math.max(0, parsedQuota.remaining)
      : Math.max(0, limit - used);
    const resetAt = typeof parsedQuota?.resetAt === "number" && parsedQuota.resetAt > 0
      ? parsedQuota.resetAt
      : fallbackResetAt;
    const day = typeof parsedQuota?.day === "string" && parsedQuota.day ? parsedQuota.day : ltxQuotaDay(ts);
    const tier = typeof parsedQuota?.tier === "number" ? parsedQuota.tier : 1;
    const status = remaining <= 0 && resetAt > ts ? "exhausted" : "active";
    seenIds.add(id);
    statements.push(
      c.env.DB.prepare(
        `INSERT INTO ltx_accounts (
           id, seq, email, user_id, cookie_header, status,
           quota_tier, quota_used, quota_limit, quota_remaining, quota_day, quota_reset_at,
           cooldown_until, fail_count, total_claims, last_error, last_used_at, last_checked_at,
           enabled, created_at, updated_at
         ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 0, 0, '', 0, ?, 1, ?, ?)
         ON CONFLICT(id) DO UPDATE SET
           seq = excluded.seq,
           email = excluded.email,
           user_id = excluded.user_id,
           cookie_header = excluded.cookie_header,
           status = CASE WHEN ltx_accounts.enabled = 0 THEN 'disabled' ELSE excluded.status END,
           quota_tier = excluded.quota_tier,
           quota_used = excluded.quota_used,
           quota_limit = excluded.quota_limit,
           quota_remaining = excluded.quota_remaining,
           quota_day = excluded.quota_day,
           quota_reset_at = excluded.quota_reset_at,
           cooldown_until = 0,
           fail_count = 0,
           last_error = '',
           last_checked_at = excluded.last_checked_at,
           updated_at = excluded.updated_at`,
      ).bind(
        id, seq, email, userId, normalizedCookie, status,
        tier, used, limit, remaining, day, resetAt,
        ts, ts, ts,
      ),
    );
  }
  if (statements.length === 0) throw new HttpError(400, "NO_VALID_ACCOUNTS");
  await runBatched(c.env.DB, statements);
  const summary = await getLtxPoolQuotaSummary(c.env, ts);
  return c.json({
    ok: true,
    synced: statements.length,
    skipped,
    pool_enabled: ltxPoolEnabled(c.env),
    summary,
  }, statements.length > 0 ? 201 : 200);
});

app.get("/api/admin/ltx/accounts", async (c) => {
  const limit = parseLimit(c.req.query("limit"), 50, 500);
  const offsetRaw = Number(c.req.query("offset") ?? "0");
  const offset = Number.isFinite(offsetRaw) && offsetRaw > 0 ? Math.floor(offsetRaw) : 0;
  const statusFilter = (c.req.query("status") ?? "").trim();
  const result = await c.env.DB.prepare(
    `SELECT id, seq, email, user_id, cookie_header, status, quota_tier, quota_used, quota_limit,
            quota_remaining, quota_day, quota_reset_at, cooldown_until, fail_count, total_claims,
            last_error, last_used_at, last_checked_at, enabled, created_at, updated_at
     FROM ltx_accounts ORDER BY seq ASC, id ASC`,
  ).all<LtxPoolAccountRow>();
  const all = result.results ?? [];
  const ts = now();
  const summary = all.length > 0 ? summarizeLtxPoolRows(all, ts) : null;
  const filtered = statusFilter ? all.filter((row) => row.status === statusFilter) : all;
  const items = filtered.slice(offset, offset + limit).map(serializeLtxPoolAccount);
  return c.json({
    ok: true,
    pool_enabled: ltxPoolEnabled(c.env),
    summary,
    total: filtered.length,
    limit,
    offset,
    items,
  });
});

app.post("/api/admin/ltx/accounts/reset", async (c) => {
  let body: Record<string, unknown> = {};
  try {
    const parsed = await c.req.json();
    if (isRecord(parsed)) body = parsed;
  } catch {
    body = {};
  }
  const rawIds = Array.isArray(body.ids) ? body.ids.filter((value): value is string => typeof value === "string" && value.trim().length > 0).slice(0, 100) : [];
  const ts = now();
  const resetAt = nextLtxQuotaResetAt(ts);
  let sql = `UPDATE ltx_accounts
             SET status = CASE WHEN enabled = 0 THEN 'disabled' ELSE 'active' END,
                 quota_used = 0,
                 quota_remaining = COALESCE(quota_limit, ${LTX_POOL_DEFAULT_DAILY_LIMIT}),
                 quota_day = ?, quota_reset_at = ?, cooldown_until = 0,
                 fail_count = 0, last_error = '', updated_at = ?
             WHERE 1 = 1`;
  const binds: unknown[] = [ltxQuotaDay(ts), resetAt, ts];
  if (rawIds.length > 0) {
    sql += ` AND id IN (${rawIds.map(() => "?").join(", ")})`;
    binds.push(...rawIds);
  }
  const res = await c.env.DB.prepare(sql).bind(...binds).run();
  return c.json({ ok: true, reset: res.meta?.changes ?? 0, ids: rawIds, summary: await getLtxPoolQuotaSummary(c.env, ts) });
});

app.post("/api/admin/ltx/accounts/state", async (c) => {
  const body = await readJson(c.req.raw);
  const id = optionalString(body, "id", 64);
  if (!id) throw new HttpError(400, "INVALID_ID");
  const allowedStatus = new Set(["active", "exhausted", "rate_limited", "expired", "invalid", "disabled"]);
  const statusRaw = optionalString(body, "status", 32);
  const enabledRaw = body.enabled;
  if (statusRaw && !allowedStatus.has(statusRaw)) throw new HttpError(400, "INVALID_STATUS");
  if (statusRaw === "" && typeof enabledRaw !== "boolean") throw new HttpError(400, "NOTHING_TO_UPDATE");
  const ts = now();
  const sets: string[] = ["updated_at = ?"];
  const binds: unknown[] = [ts];
  if (statusRaw) { sets.push("status = ?"); binds.push(statusRaw); }
  if (typeof enabledRaw === "boolean") { sets.push("enabled = ?"); binds.push(enabledRaw ? 1 : 0); }
  if (body.reset_quota === true) {
    sets.push(`quota_used = 0, quota_remaining = COALESCE(quota_limit, ${LTX_POOL_DEFAULT_DAILY_LIMIT}), quota_reset_at = ?, quota_day = ?`);
    binds.push(nextLtxQuotaResetAt(ts), ltxQuotaDay(ts));
  }
  if (body.clear_cooldown === true) sets.push("cooldown_until = 0");
  binds.push(id);
  const res = await c.env.DB.prepare(`UPDATE ltx_accounts SET ${sets.join(", ")} WHERE id = ?`).bind(...binds).run();
  if (!res.meta?.changes) throw new HttpError(404, "ACCOUNT_NOT_FOUND");
  return c.json({ ok: true, id, updated: res.meta?.changes ?? 0 });
});

app.post("/api/admin/ltx/sync", async (c) => {
  const body = await readJson(c.req.raw);
  const maxDetails = optionalInteger(body, "max_details", 0, 20, 0);
  const fetchDetails = optionalBoolean(body, "fetch_details", maxDetails > 0);
  const result = await syncLtxPublic(c.env, { fetchDetails, maxDetails });
  return c.json({ ok: true, ...result }, 201);
});

app.post("/api/admin/ltx/sync-public", async (c) => {
  const body = await readJson(c.req.raw);
  const maxDetails = optionalInteger(body, "max_details", 0, 20, 0);
  const fetchDetails = optionalBoolean(body, "fetch_details", maxDetails > 0);
  const result = await syncLtxPublic(c.env, { fetchDetails, maxDetails });
  return c.json({ ok: true, ...result }, 201);
});


app.post("/api/admin/ltx/refresh-head", async (c) => {
  const result = await refreshLtxHeadFromBrowser(c.env);
  return c.json({ ok: true, ...result }, 201);
});

app.post("/api/admin/ltx/sync-gated", async (c) => {
  const body = await readJson(c.req.raw);
  const maxPages = optionalInteger(body, "max_pages", 1, 40, 20);
  const restart = optionalBoolean(body, "restart", false);
  const result = await runLtxGatedSync(c.env, { maxPages, restart });
  return c.json({ ok: true, ...result }, 201);
});

app.post("/api/admin/ltx/refresh", async (c) => {
  const body = await readJson(c.req.raw);
  const maxPages = optionalInteger(body, "max_pages", 1, 40, 20);
  const restart = optionalBoolean(body, "restart", false);
  const result = await runLtxGatedSync(c.env, { maxPages, restart });
  return c.json({ ok: true, ...result }, 201);
});

app.post("/api/admin/ltx/links/claim", async (c) => {
  const body = await readJson(c.req.raw);
  const codesRaw = Array.isArray(body.codes) ? body.codes : [];
  const codes = codesRaw.filter((value): value is string => typeof value === "string" && LTX_ITEM_ID_RE.test(value.trim()))
    .map((value) => value.trim().toUpperCase())
    .slice(0, 50);
  const limit = optionalInteger(body, "limit", 1, 50, 5);
  if (!hasLtxGate(c.env)) throw new HttpError(503, "LTX_GATE_NOT_CONFIGURED");
  let rows: LtxItemRow[] = [];
  if (codes.length > 0) {
    for (const code of codes) {
      const row = await c.env.DB.prepare("SELECT * FROM ltx_items WHERE item_id = ?").bind(code).first<LtxItemRow>();
      if (row) rows.push(row);
    }
  } else {
    const result = await c.env.DB.prepare(
      `SELECT * FROM ltx_items
       WHERE active = 1 AND (magnet = '' OR ed2k = '') AND resource_meta_json <> '[]'
       ORDER BY updated_at DESC, published_at DESC LIMIT ?`,
    ).bind(limit).all<LtxItemRow>();
    rows = result.results ?? [];
  }
  const results: Array<{ code: string; changed: boolean; error: string; magnet: string; ed2k: string }> = [];
  let quota = await getLtxEffectiveQuota(c.env, now());
  const claimOrigin = new URL(c.req.url).origin;
  for (const row of rows) {
    const outcome = await claimLtxLinksForRow(c.env, row, now(), claimOrigin);
    quota = outcome.quota ?? quota;
    results.push({
      code: row.item_id,
      changed: outcome.changed,
      error: outcome.error,
      magnet: outcome.row.magnet,
      ed2k: outcome.row.ed2k,
    });
    if (outcome.error === "LTX_DAILY_QUOTA_EXCEEDED") break;
  }
  return c.json({ ok: true, results, quota }, 201);
});

app.post("/api/admin/ltx/export/fill", async (c) => {
  const body = await readJson(c.req.raw);
  const limit = optionalInteger(body, "limit", 1, LTX_EXPORT_BATCH_MAX, 10);
  const rawCodes = Array.isArray(body.codes) ? body.codes : [];
  const codes = rawCodes
    .filter((value): value is string => typeof value === "string" && LTX_ITEM_ID_RE.test(value.trim()))
    .map((value) => value.trim().toUpperCase())
    .slice(0, LTX_EXPORT_BATCH_MAX);
  if (rawCodes.length > LTX_EXPORT_BATCH_MAX) throw new HttpError(400, "TOO_MANY_CODES");
  if (rawCodes.length > 0 && codes.length === 0) throw new HttpError(400, "INVALID_CODES");
  if (ltxExportFillInFlight) throw new HttpError(409, "LTX_EXPORT_FILL_IN_PROGRESS");
  ltxExportFillInFlight = true;
  try {
    const origin = new URL(c.req.url).origin;
    const result = await runLtxExportFill(c.env, {
      limit,
      codes: codes.length > 0 ? codes : undefined,
      origin,
    });
    return c.json({ ok: true, ...result }, 201);
  } finally {
    ltxExportFillInFlight = false;
  }
});

app.post("/api/admin/ltx/export/autofill", async (c) => {
  const body = await readJson(c.req.raw);
  const state = await readLtxExportFillState(c.env);
  const enabled = optionalBoolean(body, "enabled", state.autofill);
  const batch = optionalInteger(body, "batch", 1, LTX_EXPORT_BATCH_MAX, state.autofill_batch);
  const next: LtxExportFillState = { ...state, autofill: enabled, autofill_batch: batch };
  await writeLtxExportFillState(c.env, next);
  return c.json({
    ok: true,
    autofill: next.autofill,
    autofill_batch: next.autofill_batch,
    last_run_at: next.last_run_at,
    last_auto_at: next.last_auto_at,
    message: next.autofill
      ? "自动补链已开启：Cron 每分钟最多补一批（优先最新条目，D1 写暂停期间自动跳过）。"
      : "自动补链已关闭。",
    fill: next,
  });
});

app.post("/api/admin/ltx/items/bulk", async (c) => {
  const body = await readJson(c.req.raw);
  const rawItems = body.items;
  if (!Array.isArray(rawItems) || rawItems.length < 1 || rawItems.length > 200) {
    throw new HttpError(400, "INVALID_ITEMS");
  }
  const replace = optionalBoolean(body, "replace", false);
  const message = optionalString(body, "message", 500);
  const ts = now();
  const dedup = new Map<string, LtxItemRow>();
  for (const raw of rawItems) {
    const row = parseLtxItemInput(raw, ts);
    dedup.set(row.item_id, row);
  }
  const items = Array.from(dedup.values());
  await runBatched(c.env.DB, items.map((row) => ltxItemUpsertStatement(c.env.DB, row)));

  let deactivated = 0;
  if (replace) {
    const existing = await c.env.DB.prepare("SELECT item_id FROM ltx_items WHERE active = 1")
      .all<{ item_id: string }>();
    const keep = new Set(items.map((item) => item.item_id));
    const stale = (existing.results ?? []).map((row) => row.item_id).filter((id) => !keep.has(id));
    const deactivateStatements = stale.map((id) =>
      c.env.DB.prepare("UPDATE ltx_items SET active = 0, updated_at = ? WHERE item_id = ?").bind(ts, id),
    );
    await runBatched(c.env.DB, deactivateStatements);
    deactivated = stale.length;
  }

  const finishedAt = now();
  const run = await c.env.DB.prepare(
    `INSERT INTO ltx_sync_runs (started_at, finished_at, mode, total, upserted, deactivated, message)
     VALUES (?, ?, ?, ?, ?, ?, ?)
     RETURNING *`,
  ).bind(ts, finishedAt, replace ? "snapshot" : "bulk", items.length, items.length, deactivated, message)
    .first<LtxRunRow>();
  return c.json({ ok: true, run: run ? serializeLtxRun(run) : null, saved: items.length, deactivated }, 201);
});

app.delete("/api/admin/ltx/items/:itemId", async (c) => {
  const itemId = parseLtxItemId(c.req.param("itemId"));
  await c.env.DB.prepare("DELETE FROM ltx_items WHERE item_id = ?").bind(itemId).run();
  return c.json({ ok: true });
});

// ---- 应急 SQL 镜像导入（D1 日读额度耗尽期间的后台恢复通道） ----
app.get("/api/admin/sql-mirror/stats", async (c) => {
  const stub = sqlMirrorStub(c.env);
  if (!stub) return c.json({ ok: false, error: "SQL_MIRROR_NOT_BOUND" }, 503);
  const tables = ["announcements", "source_health", "app_config", "jav_works", "jav_work_sources", "ltx_items", "ltx_accounts", "ltx_highlights"];
  const counts: Record<string, number | null> = {};
  const errors: Record<string, string> = {};
  for (const table of tables) {
    try {
      const response = await stub.fetch("https://sql-mirror/query", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ sql: `SELECT COUNT(*) AS n FROM "${table}"`, params: [] }),
      });
      const res = await response.json<{ rows?: Array<{ n?: number }>; error?: string }>();
      if (!response.ok || !res.rows) {
        counts[table] = null;
        errors[table] = res.error || `HTTP_${response.status}`;
      } else {
        counts[table] = Number(res.rows[0]?.n ?? 0);
      }
    } catch (error) {
      counts[table] = null;
      errors[table] = error instanceof Error ? error.message : String(error);
    }
  }
  return c.json({ ok: true, mirror: c.env.SQL_MIRROR === "1", counts, errors });
});

app.post("/api/admin/sql-mirror/import", async (c) => {
  const stub = sqlMirrorStub(c.env);
  if (!stub) return c.json({ ok: false, error: "SQL_MIRROR_NOT_BOUND" }, 503);
  let body: { statements?: string[] } = {};
  try { body = await c.req.json<{ statements?: string[] }>(); } catch { body = {}; }
  const statements = Array.isArray(body.statements) ? body.statements.filter((item) => typeof item === "string" && item.trim()) : [];
  if (statements.length === 0) return c.json({ ok: false, error: "EMPTY_STATEMENTS" }, 400);
  const response = await stub.fetch("https://sql-mirror/import", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ statements }),
  });
  const text = await response.text();
  return new Response(text, { status: response.status, headers: { "content-type": "application/json" } });
});

app.route("/", createLtxHighlightRoutes() as any);
app.route("/", createFeatureRoutes() as any);

export { SqliteDatabase };

export default {
  fetch: (request: Request, env: Bindings, ctx: ExecutionContext) => {
    if (env.SQL_MIRROR === "1" && env.SQLDB) {
      const mirror = createSqlMirrorDB(env);
      if (mirror) {
        const effectiveEnv = new Proxy(env, {
          get(target, property, receiver) {
            if (property === "DB") return mirror;
            return Reflect.get(target, property, receiver);
          },
        }) as Bindings;
        return app.fetch(request, effectiveEnv, ctx);
      }
    }
    return app.fetch(request, env, ctx);
  },
  scheduled: async (_controller: ScheduledController, env: Bindings, ctx: ExecutionContext) => {
    // 应急 SQL 镜像或 D1 额度恢复期间暂停每分钟爬取，避免重复消耗额度。
    if (env.SQL_MIRROR === "1") return;
    if (env.D1_CRON_DISABLED === "1") return;
    ctx.waitUntil(
      (async () => {
        try {
          await env.DB.prepare("DELETE FROM cloud_logs WHERE ts < ?").bind(now() - 7 * 86_400_000).run();
        } catch { /* 日志清理失败不影响定时任务 */ }
        const utcMinute = new Date().getUTCMinutes();
        const shouldProbe = utcMinute === 0 || utcMinute === 30;
        if (utcMinute === 15) {
          try {
            const synced = await syncLtxHighlights(env, { pages: 2, details: 8, linkLimit: 12 });
            console.log(`cron ltx highlights: list=${synced.list_items} details=${synced.details_fetched} links=${synced.links_fetched}/${synced.links_available} saved=${synced.saved} owner=${LTX_HIGHLIGHT_OWNER}`);
          } catch (error) {
            console.error("cron ltx highlights failed:", error instanceof Error ? error.message : String(error));
          }
        }
        try {
          // 全量 979 条链接轮转刷新：每次取 links_checked_at 最旧的 16 条，15 分钟一批，约 15 小时覆盖一轮。
          const links = await refreshStaleHighlightLinks(env, 16);
          console.log(`cron ltx highlight links: processed=${links.processed} updated=${links.updated} failed=${links.failed}${links.error ? ` error=${links.error}` : ""}`);
        } catch (error) {
          console.error("cron ltx highlight links failed:", error instanceof Error ? error.message : String(error));
        }
        if (shouldProbe) {
          try {
            // 定时巡检同样启用自动过门：直连受阻的源自动走 Browser Rendering，不再停留为受限或等待人工点击。
            const items = await probeAllSources(env, 12, true);
            console.log(`cron probe finished: ${items.length} sources (auto gate enabled)`);
          } catch (error) {
            console.error("cron probe failed:", error);
          }
          try {
            const result = await processJavQueue(env, 5);
            if (result.processed > 0) {
              console.log(`cron jav queue finished: processed=${result.processed} ok=${result.succeeded} failed=${result.failed}`);
            }
          } catch (error) {
            console.error("cron jav queue failed:", error);
          }
        }
        try {
          if (hasLtxGate(env) && env.BROWSER) {
            const current = now();
            const live = await readLtxLiveHead(env);
            if (ltxWritePaused(env)) {
              // D1 写暂停期间仍刷新 KV 实时头部，保证 /api/ltx/items 与导出元数据反映源站最新总数与新增条目。
              if (!ltxLiveHeadFresh(live, current, LTX_CRON_HEAD_REFRESH_MS)) {
                const head = await refreshLtxHeadFromBrowser(env, "background");
                console.log(`cron ltx live head (d1 paused): total=${head.remote_total} fetched=${head.fetched_items} live=${head.live_items}`);
              }
            } else {
              const state = await getLtxCatalogState(env.DB);
              const inProgress = ltxSyncActive(env, state);
              const lastFull = await getLtxAppConfigNumber(env.DB, "ltx.full.synced_at");
              if (inProgress || current - lastFull >= 7 * 24 * 60 * 60 * 1000) {
                const result = await runLtxGatedSync(env, { maxPages: 20 });
                console.log(`cron ltx gated sync: complete=${result.complete} offset=${result.offset}/${result.total} active=${result.active_items}`);
              } else if (!ltxLiveHeadFresh(live, current, LTX_CRON_HEAD_REFRESH_MS)) {
                const head = await refreshLtxHeadFromBrowser(env, "background");
                console.log(`cron ltx head refresh: total=${head.total} fetched=${head.fetched_items} upserted=${head.upserted}`);
              }
            }
          } else {
            const state = await getLtxCatalogState(env.DB);
            const staleAfter = 6 * 60 * 60 * 1000;
            if (!state || now() - state.synced_at >= staleAfter) {
              const result = await syncLtxPublic(env, { fetchDetails: false, maxDetails: 0 });
              console.log(`cron ltx public sync: sitemap=${result.sitemap_codes} homepage=${result.homepage_items}`);
            }
          }
        } catch (error) {
          console.error("cron ltx sync failed:", error instanceof Error ? error.message : String(error));
        }
        try {
          if (hasLtxGate(env) && env.BROWSER && !ltxWritePaused(env)) {
            const fillState = await readLtxExportFillState(env);
            if (fillState.autofill && now() - fillState.last_auto_at >= 45 * 1000) {
              const result = await runLtxExportFill(env, {
                limit: fillState.autofill_batch,
                origin: "https://huzhongsha.ccwu.cc",
                auto: true,
              });
              console.log(`cron ltx export fill: processed=${result.processed} claimed=${result.claimed} error=${result.batch_error}`);
            }
          }
        } catch (error) {
          console.error("cron ltx export fill failed:", error instanceof Error ? error.message : String(error));
        }
      })(),
    );
  },
} satisfies ExportedHandler<Bindings>;