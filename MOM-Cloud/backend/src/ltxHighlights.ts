import { Hono } from "hono";

/**
 * javcosmos LTX 高分推荐
 *
 * 数据链路：
 * 1. `/zones/ltx?sort=rated&page=N` — Next.js 服务端渲染列表（封面、评分、番号、标题、日期、资源/字幕标记）。
 * 2. `/work/:id` — 详情页把完整内容放在流式隐藏节点 `#S:2`，包含 12 张 DMM 剧照与作品资料。
 * 3. `/api/works/:id/magnets?v=2` — 登录后返回 `owner`（站点主推的 LTX 资源，磁力或 ed2k）与普通磁力列表。
 *
 * 站点有 `_browse/gate` 访客门：先 POST 拿 cookie，再带 cookie 请求页面与接口。
 * 磁力接口需要登录态（Supabase auth cookie），由 `JAVCOSMOS_COOKIE` 提供，并在 D1 `app_config`
 * 里持久化自动刷新后的会话，避免 access token 过期后失效。
 *
 * 对外统一口径：
 * - owner = `LTXLTX 无码（推荐）`
 * - 条目 tags 必含 `ltx`
 * - resources 按「LTX 磁力 → LTX ed2k → 普通磁力」排序，保证默认第一顺位是 LTX。
 */

export const LTX_HIGHLIGHT_OWNER = "LTXLTX 无码（推荐）";
export const LTX_HIGHLIGHT_TAG = "ltx";

const JC_ORIGIN = "https://javcosmos.com";
const JC_SUPABASE_URL = "https://smponwyvyhboemyhehkp.supabase.co";
const JC_SUPABASE_KEY = "sb_publishable_SbkcRlITbQG2vmJvxpYvlA_BxKfl-HW";
const JC_AUTH_COOKIE_NAME = "sb-smponwyvyhboemyhehkp-auth-token";
const JC_AUTH_COOKIE_KEY = "javcosmos.auth.cookie";
const JC_SYNCED_AT_KEY = "ltx.highlights.synced_at";
const JC_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
const PUBLIC_ORIGIN_DEFAULT = "https://huzhongsha.ccwu.cc";

const DEFAULT_LIST_PAGES = 2;
const MAX_LIST_PAGES = 4;
const STALE_AFTER_MS = 6 * 60 * 60 * 1000;
const DETAIL_STALE_AFTER_MS = 7 * 24 * 60 * 60 * 1000;
const LINK_STALE_AFTER_MS = 12 * 60 * 60 * 1000;

type LtxHighlightBindings = {
  DB: D1Database;
  JAVCOSMOS_COOKIE?: string;
};

type LtxHighlightContext = {
  env: LtxHighlightBindings;
  origin: string;
};

export type LtxHighlightResource = {
  link: string;
  type: "magnet" | "ed2k" | string;
  size: number;
  size_text: string;
  title: string;
  owner: string;
  tags: string[];
  is_ltx: boolean;
  provider: string;
  quality: string;
  uncensored: boolean;
  subtitle: boolean;
  published: string;
};

export type LtxHighlightItem = {
  work_id: string;
  code: string;
  title: string;
  title_ja: string;
  score: number;
  release_date: string;
  duration_minutes: number;
  maker: string;
  series: string;
  actresses: string[];
  genres: string[];
  tags: string[];
  owner: string;
  cover_url: string;
  raw_cover_url: string;
  stills: string[];
  raw_stills: string[];
  detail_url: string;
  magnet: string;
  ed2k: string;
  resources: LtxHighlightResource[];
  has_links: boolean;
  has_subtitles: boolean;
  links_checked_at: number;
  link_error: string;
  updated_at: number;
};

export type LtxHighlightRow = {
  work_id: string;
  code: string;
  title: string;
  title_ja: string;
  score: number;
  release_date: string;
  duration_minutes: number;
  maker: string;
  series: string;
  actresses_json: string;
  genres_json: string;
  cover_url: string;
  stills_json: string;
  detail_url: string;
  owner: string;
  tags_json: string;
  resources_json: string;
  magnet: string;
  ed2k: string;
  has_links: number;
  has_subtitles: number;
  links_checked_at: number;
  link_error: string;
  active: number;
  fetched_at: number;
  updated_at: number;
};

type LtxHighlightDetail = {
  code: string;
  title: string;
  title_ja: string;
  release_date: string;
  duration_minutes: number;
  maker: string;
  series: string;
  actresses: string[];
  genres: string[];
  cover_url: string;
  stills: string[];
  detail_url: string;
};

type JcListItem = {
  work_id: string;
  code: string;
  title: string;
  score: number;
  release_date: string;
  cover_url: string;
  detail_url: string;
  has_resource: boolean;
  has_subtitles: boolean;
};

type JcMagnetItem = {
  hash?: string;
  title?: string;
  size?: string;
  published?: string;
  magnet?: string;
  ed2k?: string;
  source?: string;
  quality?: string | null;
  uncensored?: boolean;
  subtitle?: boolean;
  isLtx?: boolean;
  provider?: string;
};

type JcMagnetsResponse = {
  state?: string;
  checkedAt?: string;
  items?: JcMagnetItem[];
  owner?: {
    size?: string;
    date?: string | null;
    magnet?: string;
    ed2k?: string;
  } | null;
  total?: number;
  error?: string;
  code?: string;
};

export type LtxHighlightSyncResult = {
  ok: boolean;
  list_items: number;
  details_fetched: number;
  detail_errors: number;
  links_fetched: number;
  links_available: number;
  link_errors: number;
  saved: number;
  synced_at: number;
  auth_refreshed: boolean;
  first_error: string;
};

// MARK: - 文本与解析工具

function decodeEntities(input: string): string {
  return input
    .replace(/&(#x[0-9a-f]+|#\d+|amp|quot|apos|lt|gt|nbsp);/gi, (match, code: string) => {
      const key = code.toLowerCase();
      if (key === "amp") return "&";
      if (key === "quot") return "\"";
      if (key === "apos") return "'";
      if (key === "lt") return "<";
      if (key === "gt") return ">";
      if (key === "nbsp") return " ";
      if (key.startsWith("#x")) {
        const value = Number.parseInt(key.slice(2), 16);
        return Number.isFinite(value) ? String.fromCodePoint(value) : match;
      }
      if (key.startsWith("#")) {
        const value = Number.parseInt(key.slice(1), 10);
        return Number.isFinite(value) ? String.fromCodePoint(value) : match;
      }
      return match;
    })
    .replace(/\u00a0/g, " ");
}

function stripTags(input: string): string {
  return decodeEntities(
    input
      .replace(/<script[\s\S]*?<\/script>/gi, " ")
      .replace(/<style[\s\S]*?<\/style>/gi, " ")
      .replace(/<[^>]+>/g, " "),
  )
    .replace(/[ \t\r\n]+/g, " ")
    .trim();
}

function firstMatch(input: string, pattern: RegExp): string {
  const match = pattern.exec(input);
  return match && match[1] ? match[1] : "";
}

function uniqueStrings(values: string[]): string[] {
  const out: string[] = [];
  const seen = new Set<string>();
  for (const raw of values) {
    const value = raw.trim();
    if (!value || seen.has(value)) continue;
    seen.add(value);
    out.push(value);
  }
  return out;
}

export function parseJavcosmosWorkCards(html: string): JcListItem[] {
  const cards: JcListItem[] = [];
  const seen = new Set<string>();
  const anchorRe = /<a\b([^>]*)>([\s\S]*?)<\/a>/gi;
  let match: RegExpExecArray | null;
  while ((match = anchorRe.exec(html)) !== null) {
    const attrs = match[1] ?? "";
    const body = match[2] ?? "";
    if (!/\bwork-card\b/.test(attrs)) continue;
    const href = firstMatch(attrs, /href="([^"]+)"/i);
    const workID = firstMatch(href, /\/work\/(\d+)/);
    if (!workID || seen.has(workID)) continue;
    seen.add(workID);

    const imgTag = firstMatch(body, /(<img\b[^>]*>)/i);
    const cover = decodeEntities(firstMatch(imgTag, /src="([^"]+)"/i));
    const alt = decodeEntities(firstMatch(imgTag, /alt="([^"]*)"/i));
    const codeFromAlt = alt.replace(/\s*封面\s*$/u, "").trim();
    const codeFromPlate = stripTags(firstMatch(body, /class="code-plate[^"]*"[\s\S]*?<\/span>\s*<\/span>/i));
    const code = codeFromAlt || codeFromPlate.replace(/\s+/g, "").replace("复制", "");
    const scoreText = firstMatch(body, /class="rating-value"[^>]*>\s*([0-9]+(?:\.[0-9]+)?)\s*</i)
      || firstMatch(body, /aria-label="([0-9]+(?:\.[0-9]+)?)\s*\/\s*10"/i);
    const score = Number.parseFloat(scoreText || "0");
    const title = stripTags(firstMatch(body, /<h3\b[^>]*>([\s\S]*?)<\/h3>/i));
    const date = firstMatch(body, /\b(20\d{2}-\d{2}-\d{2})\b/);
    cards.push({
      work_id: workID,
      code: code || `LTX-${workID}`,
      title,
      score: Number.isFinite(score) ? score : 0,
      release_date: date,
      cover_url: cover,
      detail_url: `${JC_ORIGIN}/work/${workID}`,
      has_resource: body.includes("有资源"),
      has_subtitles: body.includes("中文字幕"),
    });
  }
  return cards;
}

function parseFactsPairs(factsHTML: string): Map<string, string> {
  const map = new Map<string, string>();
  const pairRe = /<dt\b[^>]*>([\s\S]*?)<\/dt>\s*<dd\b[^>]*>([\s\S]*?)<\/dd>/gi;
  let match: RegExpExecArray | null;
  while ((match = pairRe.exec(factsHTML)) !== null) {
    const key = stripTags(match[1] ?? "").replace(/\s+/g, "");
    const value = stripTags(match[2] ?? "");
    if (key && !map.has(key)) map.set(key, value);
  }
  return map;
}

function parseFemaleActresses(raw: string): string[] {
  if (!raw) return [];
  const femalePart = raw.split("♂")[0] ?? "";
  return uniqueStrings(
    femalePart
      .replace(/[♀︎\u2640\uFE0E]/g, " ")
      .replace(/写真集/g, " ")
      .split(/\s+/)
      .map((part) => part.trim())
      .filter((part) => part.length > 0 && part.length <= 32),
  );
}

function parseDurationMinutes(raw: string): number {
  const match = /(\d+)/.exec(raw);
  return match ? Number.parseInt(match[1], 10) : 0;
}

export function parseJavcosmosWorkDetail(html: string, workID: string): LtxHighlightDetail {
  const headerMatch = /<header[^>]*class="[^"]*catalogue-heading[^"]*"[^>]*>[\s\S]*?<h1\b[^>]*>([\s\S]*?)<\/h1>/i.exec(html);
  const headerHTML = headerMatch ? headerMatch[1] : "";
  const code = stripTags(firstMatch(headerHTML, /<strong\b[^>]*>([\s\S]*?)<\/strong>/i)).replace(/\s+/g, "");
  const title = stripTags(firstMatch(headerHTML, /<span\b[^>]*>([\s\S]*?)<\/span>/i))
    || stripTags(headerHTML);

  const factsMatch = /<section[^>]*class="[^"]*detail-facts[^"]*"[^>]*>([\s\S]*?)<\/section>/i.exec(html);
  const facts = parseFactsPairs(factsMatch ? factsMatch[1] : "");
  const codeFromFacts = (facts.get("番号") ?? "").replace(/\s*复制\s*$/u, "").replace(/\s+/g, "");
  const finalCode = code || codeFromFacts || `LTX-${workID}`;

  const stills: string[] = [];
  const stillsSectionMatch = /<section[^>]*class="[^"]*work-stills[^"]*"[^>]*>([\s\S]*?)<\/section>/i.exec(html);
  const stillsSection = stillsSectionMatch ? stillsSectionMatch[1] : "";
  const stillRe = /(?:href|src)="(https:\/\/[^"]+?\.(?:jpe?g|webp)(?:\?[^"]*)?)"/gi;
  let stillMatch: RegExpExecArray | null;
  while ((stillMatch = stillRe.exec(stillsSection)) !== null) {
    const url = decodeEntities(stillMatch[1] ?? "");
    if (url) stills.push(url);
  }
  if (stills.length === 0) {
    const dmmStillRe = /https:\/\/awsimgsrc\.dmm\.co\.jp\/pics_dig\/digital\/video\/[a-z0-9]+\/[a-z0-9]+jp-(\d+)\.jpg/gi;
    let dmmMatch: RegExpExecArray | null;
    const found: { index: number; url: string }[] = [];
    while ((dmmMatch = dmmStillRe.exec(html)) !== null) {
      found.push({ index: Number.parseInt(dmmMatch[1], 10), url: dmmMatch[0] });
    }
    found.sort((a, b) => a.index - b.index);
    for (const item of found) stills.push(item.url);
  }
  const orderedStills = uniqueStrings(stills)
    .map((url) => ({ url, index: Number.parseInt(firstMatch(url, /jp-(\d+)\./i) || "999", 10) }))
    .sort((a, b) => a.index - b.index)
    .map((entry) => entry.url)
    .slice(0, 24);

  const titleJaRaw = stripTags(firstMatch(html, /<p[^>]*class="[^"]*work-title-original[^"]*"[^>]*>([\s\S]*?)<\/p>/i));
  const titleJa = titleJaRaw.replace(/^日文原名\s*/u, "").trim();

  const coverFromDetail = decodeEntities(
    firstMatch(html, /<div[^>]*class="[^"]*detail-cover[^"]*"[^>]*>[\s\S]*?<img\b[^>]*src="([^"]+)"/i),
  );
  const coverFromOG = decodeEntities(firstMatch(html, /<meta[^>]*property="og:image"[^>]*content="([^"]+)"/i));
  const cover = coverFromDetail || coverFromOG;

  return {
    code: finalCode,
    title,
    title_ja: titleJa,
    release_date: facts.get("发售日期") ?? "",
    duration_minutes: parseDurationMinutes(facts.get("时长") ?? ""),
    maker: facts.get("制作片商") ?? "",
    series: facts.get("系列") ?? "",
    actresses: parseFemaleActresses(facts.get("出演者") ?? ""),
    genres: uniqueStrings((facts.get("类别") ?? "").split(/\s+/)),
    cover_url: cover,
    stills: orderedStills,
    detail_url: `${JC_ORIGIN}/work/${workID}`,
  };
}

function parseSizeBytes(raw: string): number {
  const match = /([0-9]+(?:\.[0-9]+)?)\s*(TiB|TB|GiB|GB|MiB|MB|KiB|KB)/i.exec(raw ?? "");
  if (!match) return 0;
  const value = Number.parseFloat(match[1] ?? "0");
  const unit = (match[2] ?? "").toUpperCase();
  const weights: Record<string, number> = {
    TIB: 1024 ** 4,
    TB: 1000 ** 4,
    GIB: 1024 ** 3,
    GB: 1000 ** 3,
    MIB: 1024 ** 2,
    MB: 1000 ** 2,
    KIB: 1024,
    KB: 1000,
  };
  return Math.round(value * (weights[unit] ?? 1));
}

function linkType(link: string): "magnet" | "ed2k" | "" {
  const trimmed = link.trim().toLowerCase();
  if (trimmed.startsWith("magnet:")) return "magnet";
  if (trimmed.startsWith("ed2k:")) return "ed2k";
  return "";
}

function resourcePriority(resource: LtxHighlightResource, index: number): number {
  const isMagnet = resource.type === "magnet";
  if (index === 0 && resource.is_ltx) return 0; // owner 主推资源
  if (resource.is_ltx && isMagnet) return 1;
  if (resource.is_ltx) return 2;
  if (isMagnet) return 3;
  return 4;
}

export function normalizeJavcosmosMagnets(
  code: string,
  owner: JcMagnetsResponse["owner"],
  items: JcMagnetItem[],
): {
  resources: LtxHighlightResource[];
  magnet: string;
  ed2k: string;
  owner_magnet: string;
  owner_ed2k: string;
} {
  const resources: LtxHighlightResource[] = [];
  const ownerMagnet = (owner?.magnet ?? "").trim();
  const ownerEd2k = (owner?.ed2k ?? "").trim();
  const ownerSizeText = (owner?.size ?? "").trim();
  const ownerDate = owner?.date ?? "";

  if (ownerMagnet || ownerEd2k) {
    const link = ownerMagnet || ownerEd2k;
    const type = linkType(link) || (ownerMagnet ? "magnet" : "ed2k");
    resources.push({
      link,
      type,
      size: parseSizeBytes(ownerSizeText),
      size_text: ownerSizeText,
      title: `${code} · LTX 无码（推荐）`,
      owner: LTX_HIGHLIGHT_OWNER,
      tags: [LTX_HIGHLIGHT_TAG],
      is_ltx: true,
      provider: "ltx",
      quality: "LTX",
      uncensored: true,
      subtitle: false,
      published: ownerDate || "",
    });
  }

  const ordinary: LtxHighlightResource[] = [];
  for (const item of items ?? []) {
    const link = (item.magnet || item.ed2k || "").trim();
    if (!link) continue;
    const type = linkType(link) || (item.magnet ? "magnet" : "ed2k");
    const provider = (item.provider || "sukebei").trim();
    const isLtx = item.isLtx === true || /ltx/i.test(`${provider} ${item.source ?? ""} ${item.title ?? ""}`);
    const tags: string[] = [];
    if (isLtx) tags.push(LTX_HIGHLIGHT_TAG);
    if (item.quality) tags.push(String(item.quality));
    if (item.subtitle) tags.push("中文字幕");
    if (item.uncensored) tags.push("无码");
    ordinary.push({
      link,
      type,
      size: parseSizeBytes(item.size ?? ""),
      size_text: (item.size ?? "").trim(),
      title: (item.title ?? "").trim(),
      owner: isLtx ? LTX_HIGHLIGHT_OWNER : (provider === "sukebei" ? "Sukebei" : provider),
      tags: uniqueStrings(tags),
      is_ltx: isLtx,
      provider,
      quality: (item.quality ?? "").trim(),
      uncensored: item.uncensored === true,
      subtitle: item.subtitle === true,
      published: item.published ?? "",
    });
  }

  const seen = new Set<string>();
  const combined: LtxHighlightResource[] = [];
  for (const resource of resources) {
    if (seen.has(resource.link)) continue;
    seen.add(resource.link);
    combined.push(resource);
  }
  const orderedOrdinary = ordinary
    .map((resource, index) => ({ resource, index }))
    .sort((a, b) => {
      const pa = resourcePriority(a.resource, 99);
      const pb = resourcePriority(b.resource, 99);
      if (pa !== pb) return pa - pb;
      return a.index - b.index;
    })
    .map((entry) => entry.resource);
  for (const resource of orderedOrdinary) {
    if (seen.has(resource.link)) continue;
    seen.add(resource.link);
    combined.push(resource);
  }

  const finalResources = combined
    .map((resource, index) => ({ resource, index }))
    .sort((a, b) => {
      const pa = resourcePriority(a.resource, a.index);
      const pb = resourcePriority(b.resource, b.index);
      if (pa !== pb) return pa - pb;
      return a.index - b.index;
    })
    .map((entry) => entry.resource);

  const magnet = finalResources.find((resource) => resource.type === "magnet")?.link ?? "";
  const ed2k = finalResources.find((resource) => resource.type === "ed2k")?.link ?? "";
  return {
    resources: finalResources,
    magnet,
    ed2k,
    owner_magnet: ownerMagnet,
    owner_ed2k: ownerEd2k,
  };
}

// MARK: - Cookie 会话

function parseCookieHeader(raw: string): Map<string, string> {
  const map = new Map<string, string>();
  for (const part of (raw ?? "").split(";")) {
    const trimmed = part.trim();
    if (!trimmed) continue;
    const eq = trimmed.indexOf("=");
    if (eq <= 0) continue;
    map.set(trimmed.slice(0, eq).trim(), trimmed.slice(eq + 1).trim());
  }
  return map;
}

function serializeCookieMap(map: Map<string, string>): string {
  return Array.from(map.entries())
    .map(([key, value]) => `${key}=${value}`)
    .join("; ");
}

function absorbSetCookies(headers: Headers, cookies: Map<string, string>): void {
  const anyHeaders = headers as unknown as { getSetCookie?: () => string[] };
  let values: string[] = [];
  if (typeof anyHeaders.getSetCookie === "function") {
    try {
      values = anyHeaders.getSetCookie() ?? [];
    } catch {
      values = [];
    }
  }
  if (values.length === 0) {
    const combined = headers.get("set-cookie");
    if (combined) {
      values = combined.split(/,(?=\s*[A-Za-z0-9_.\-]+=)/);
    }
  }
  for (const raw of values) {
    const first = raw.split(";")[0] ?? "";
    const eq = first.indexOf("=");
    if (eq <= 0) continue;
    const name = first.slice(0, eq).trim();
    const value = first.slice(eq + 1).trim();
    if (!name) continue;
    if (!value) cookies.delete(name);
    else cookies.set(name, value);
  }
}

class JavcosmosSession {
  readonly cookies = new Map<string, string>();
  private gateReady = false;
  private readonly fetchImpl: typeof fetch;
  constructor(fetchImpl?: typeof fetch) {
    // Workers 的全局 fetch 必须以 globalThis 为 this 调用；直接保存裸函数会在
    // 方法内调用时抛出 "Illegal invocation: function called with incorrect this reference"。
    this.fetchImpl = fetchImpl
      ? ((input, init) => fetchImpl(input, init))
      : ((input, init) => fetch(input, init));
  }

  absorbAuthCookie(cookieValue: string): void {
    const trimmed = cookieValue.trim();
    if (!trimmed) return;
    // Supabase SSR 持久化的 `base64-...` 会话串包含 `=` 填充，直接按 raw 值塞进
    // auth-token cookie，不能先走 parseCookieHeader 当 `name=value` 拆分。
    if (trimmed.startsWith("base64-") && !trimmed.includes(";")) {
      this.cookies.set(JC_AUTH_COOKIE_NAME, trimmed);
      return;
    }
    const map = parseCookieHeader(trimmed);
    if (map.size > 0) {
      for (const [key, value] of map) {
        if (key === JC_AUTH_COOKIE_NAME || key.startsWith("sb-")) this.cookies.set(key, value);
      }
      return;
    }
    this.cookies.set(JC_AUTH_COOKIE_NAME, trimmed);
  }

  private headers(extra: Record<string, string> = {}): Headers {
    const headers = new Headers({
      "user-agent": JC_UA,
      "accept-language": "zh-CN,zh;q=0.9,ja;q=0.6,en;q=0.5",
      ...extra,
    });
    const cookie = serializeCookieMap(this.cookies);
    if (cookie) headers.set("cookie", cookie);
    return headers;
  }

  async ensureGate(force = false): Promise<void> {
    if (this.gateReady && !force) return;
    const response = await this.fetchImpl(`${JC_ORIGIN}/_browse/gate`, {
      method: "POST",
      redirect: "manual",
      headers: this.headers({
        "x-site-gate": "1",
        origin: JC_ORIGIN,
        referer: `${JC_ORIGIN}/zones/ltx`,
        accept: "*/*",
      }),
    });
    absorbSetCookies(response.headers, this.cookies);
    this.gateReady = true;
    // 204 是正常结果；部分边缘环境返回 200 空体也可继续。
    if (response.status !== 204 && !response.ok) {
      throw new Error(`JAVCOSMOS_GATE_HTTP_${response.status}`);
    }
  }

  seedCookies(cookieHeader: string): void {
    const map = parseCookieHeader(cookieHeader);
    for (const [key, value] of map) this.cookies.set(key, value);
  }

  async fetchResponse(url: string, opts: { referer?: string; accept?: string; retryGate?: boolean } = {}): Promise<Response> {
    await this.ensureGate();
    const doFetch = async () => this.fetchImpl(url, {
      method: "GET",
      redirect: "follow",
      headers: this.headers({
        accept: opts.accept ?? "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
        ...(opts.referer ? { referer: opts.referer } : {}),
      }),
    });
    let response = await doFetch();
    absorbSetCookies(response.headers, this.cookies);
    if (response.status === 403 && opts.retryGate !== false) {
      const body = await response.clone().text().catch(() => "");
      if (/site-gate|_browse\/gate|Security verification/i.test(body) || response.headers.get("x-site-gate")) {
        await this.ensureGate(true);
        response = await doFetch();
        absorbSetCookies(response.headers, this.cookies);
      }
    }
    return response;
  }

  async getText(url: string, opts: { referer?: string; accept?: string } = {}): Promise<{ status: number; body: string }> {
    const response = await this.fetchResponse(url, opts);
    return { status: response.status, body: await response.text() };
  }

  async getJson<T>(url: string, opts: { referer?: string } = {}): Promise<{ status: number; data: T | null; body: string }> {
    const response = await this.fetchResponse(url, {
      referer: opts.referer,
      accept: "application/json, text/plain, */*",
      retryGate: false,
    });
    const body = await response.text();
    let data: T | null = null;
    try {
      data = JSON.parse(body) as T;
    } catch {
      data = null;
    }
    return { status: response.status, data, body };
  }
}

// MARK: - 登录会话读取 / 刷新

function base64DecodeToString(input: string): string | null {
  try {
    const normalized = input.replace(/-/g, "+").replace(/_/g, "/");
    const padded = normalized + "=".repeat((4 - (normalized.length % 4)) % 4);
    const binary = atob(padded);
    const bytes = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i += 1) bytes[i] = binary.charCodeAt(i);
    return new TextDecoder().decode(bytes);
  } catch {
    return null;
  }
}

function base64EncodeString(input: string): string {
  const bytes = new TextEncoder().encode(input);
  let binary = "";
  for (let i = 0; i < bytes.length; i += 1) binary += String.fromCharCode(bytes[i] ?? 0);
  return btoa(binary);
}

type JavcosmosAuthSession = {
  access_token: string;
  refresh_token: string;
  user?: unknown;
  token_type?: string;
  expires_in?: number;
  expires_at?: number;
};

function parseAuthSession(cookieValue: string): JavcosmosAuthSession | null {
  const raw = cookieValue.trim();
  if (!raw) return null;
  const payload = raw.startsWith("base64-") ? raw.slice("base64-".length) : raw;
  const text = base64DecodeToString(payload);
  if (!text) return null;
  try {
    const parsed = JSON.parse(text) as JavcosmosAuthSession;
    if (!parsed || typeof parsed.access_token !== "string" || typeof parsed.refresh_token !== "string") return null;
    return parsed;
  } catch {
    return null;
  }
}

async function readStoredAuthCookie(env: LtxHighlightBindings): Promise<string> {
  try {
    const row = await env.DB.prepare("SELECT value FROM app_config WHERE key = ?")
      .bind(JC_AUTH_COOKIE_KEY)
      .first<{ value: string }>();
    if (row?.value && row.value.trim()) return row.value.trim();
  } catch {
    // app_config 表尚未就绪时退回环境变量。
  }
  return (env.JAVCOSMOS_COOKIE ?? "").trim();
}

async function storeAuthCookie(env: LtxHighlightBindings, cookieValue: string): Promise<void> {
  const ts = Date.now();
  await env.DB.prepare(
    `INSERT INTO app_config (key, value, updated_at) VALUES (?, ?, ?)
     ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at`,
  ).bind(JC_AUTH_COOKIE_KEY, cookieValue, ts).run();
}

function buildAuthCookieValue(session: JavcosmosAuthSession): string {
  return `base64-${base64EncodeString(JSON.stringify(session))}`;
}

async function refreshJavcosmosAuth(env: LtxHighlightBindings, cookieValue: string): Promise<string> {
  const session = parseAuthSession(cookieValue);
  if (!session?.refresh_token) return "";
  const response = await fetch(`${JC_SUPABASE_URL}/auth/v1/token?grant_type=refresh_token`, {
    method: "POST",
    headers: {
      apikey: JC_SUPABASE_KEY,
      authorization: `Bearer ${JC_SUPABASE_KEY}`,
      "content-type": "application/json",
      "user-agent": JC_UA,
    },
    body: JSON.stringify({ refresh_token: session.refresh_token }),
  });
  if (!response.ok) return "";
  const refreshed = await response.json() as Partial<JavcosmosAuthSession>;
  if (!refreshed.access_token || !refreshed.refresh_token) return "";
  const nowSeconds = Math.floor(Date.now() / 1000);
  const next: JavcosmosAuthSession = {
    access_token: refreshed.access_token,
    refresh_token: refreshed.refresh_token,
    user: refreshed.user ?? session.user,
    token_type: refreshed.token_type ?? "bearer",
    expires_in: refreshed.expires_in ?? 3600,
    expires_at: refreshed.expires_at ?? (nowSeconds + (refreshed.expires_in ?? 3600)),
  };
  const value = buildAuthCookieValue(next);
  try {
    await storeAuthCookie(env, value);
  } catch {
    // 持久化失败不阻塞本次请求，仍用内存里的新会话继续。
  }
  return value;
}

async function loadUsableAuthCookie(env: LtxHighlightBindings): Promise<{ cookie: string; refreshed: boolean; error: string }> {
  let cookie = await readStoredAuthCookie(env);
  if (!cookie) return { cookie: "", refreshed: false, error: "JAVCOSMOS_COOKIE_NOT_CONFIGURED" };
  const session = parseAuthSession(cookie);
  if (!session) {
    // 允许直接配置 `name=value` 形式的 cookie；此时无法判断过期时间，按可用处理。
    return { cookie, refreshed: false, error: "" };
  }
  const nowSeconds = Math.floor(Date.now() / 1000);
  const expiresAt = session.expires_at ?? 0;
  if (expiresAt > 0 && expiresAt - nowSeconds > 300) {
    return { cookie, refreshed: false, error: "" };
  }
  const refreshed = await refreshJavcosmosAuth(env, cookie);
  if (refreshed) return { cookie: refreshed, refreshed: true, error: "" };
  return { cookie, refreshed: false, error: "JAVCOSMOS_AUTH_REFRESH_FAILED" };
}

// MARK: - D1 行映射

function safeParseStringArray(raw: string): string[] {
  try {
    const parsed = JSON.parse(raw);
    if (!Array.isArray(parsed)) return [];
    return parsed.filter((item): item is string => typeof item === "string" && item.length > 0);
  } catch {
    return [];
  }
}

function safeParseResources(raw: string): LtxHighlightResource[] {
  try {
    const parsed = JSON.parse(raw);
    if (!Array.isArray(parsed)) return [];
    return parsed
      .filter((item): item is Record<string, unknown> => typeof item === "object" && item !== null)
      .map((item) => ({
        link: typeof item.link === "string" ? item.link : "",
        type: typeof item.type === "string" ? item.type : "",
        size: typeof item.size === "number" ? item.size : 0,
        size_text: typeof item.size_text === "string" ? item.size_text : "",
        title: typeof item.title === "string" ? item.title : "",
        owner: typeof item.owner === "string" ? item.owner : "",
        tags: Array.isArray(item.tags) ? item.tags.filter((tag): tag is string => typeof tag === "string") : [],
        is_ltx: item.is_ltx === true,
        provider: typeof item.provider === "string" ? item.provider : "",
        quality: typeof item.quality === "string" ? item.quality : "",
        uncensored: item.uncensored === true,
        subtitle: item.subtitle === true,
        published: typeof item.published === "string" ? item.published : "",
      }))
      .filter((item) => item.link.length > 0);
  } catch {
    return [];
  }
}

function coverProxyURL(raw: string, origin: string): string {
  const source = (raw ?? "").trim();
  if (!source) return "";
  if (/\/api\/cover\?url=/i.test(source)) return source;
  const base = (origin || PUBLIC_ORIGIN_DEFAULT).replace(/\/+$/, "");
  return `${base}/api/cover?url=${encodeURIComponent(source)}&v=2`;
}

function serializeHighlightRow(row: LtxHighlightRow, origin: string): LtxHighlightItem {
  const rawStills = safeParseStringArray(row.stills_json);
  return {
    work_id: row.work_id,
    code: row.code,
    title: row.title,
    title_ja: row.title_ja,
    score: Number(row.score || 0),
    release_date: row.release_date,
    duration_minutes: Number(row.duration_minutes || 0),
    maker: row.maker,
    series: row.series,
    actresses: safeParseStringArray(row.actresses_json),
    genres: safeParseStringArray(row.genres_json),
    tags: safeParseStringArray(row.tags_json),
    owner: row.owner || LTX_HIGHLIGHT_OWNER,
    cover_url: coverProxyURL(row.cover_url, origin),
    raw_cover_url: row.cover_url,
    stills: rawStills.map((url) => coverProxyURL(url, origin)),
    raw_stills: rawStills,
    detail_url: row.detail_url || `${JC_ORIGIN}/work/${row.work_id}`,
    magnet: row.magnet,
    ed2k: row.ed2k,
    resources: safeParseResources(row.resources_json),
    has_links: row.has_links === 1,
    has_subtitles: row.has_subtitles === 1,
    links_checked_at: Number(row.links_checked_at || 0),
    link_error: row.link_error || "",
    updated_at: Number(row.updated_at || 0),
  };
}

async function readAppConfigNumber(db: D1Database, key: string): Promise<number> {
  try {
    const row = await db.prepare("SELECT value FROM app_config WHERE key = ?").bind(key).first<{ value: string }>();
    const value = row?.value ? Number.parseFloat(row.value) : 0;
    return Number.isFinite(value) ? value : 0;
  } catch {
    return 0;
  }
}

async function writeAppConfigNumber(db: D1Database, key: string, value: number): Promise<void> {
  await db.prepare(
    `INSERT INTO app_config (key, value, updated_at) VALUES (?, ?, ?)
     ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at`,
  ).bind(key, String(value), Date.now()).run();
}

async function loadAllRows(db: D1Database): Promise<LtxHighlightRow[]> {
  const result = await db.prepare(
    "SELECT * FROM ltx_highlights WHERE active = 1 ORDER BY score DESC, release_date DESC, work_id DESC",
  ).all<LtxHighlightRow>();
  return result.results ?? [];
}

// MARK: - 抓取

async function fetchJavcosmosList(session: JavcosmosSession, pages: number): Promise<JcListItem[]> {
  const safePages = Math.max(1, Math.min(MAX_LIST_PAGES, Math.floor(pages) || DEFAULT_LIST_PAGES));
  const items: JcListItem[] = [];
  const seen = new Set<string>();
  for (let page = 1; page <= safePages; page += 1) {
    const url = `${JC_ORIGIN}/zones/ltx?sort=rated${page > 1 ? `&page=${page}` : ""}`;
    const { status, body } = await session.getText(url, { referer: `${JC_ORIGIN}/zones/ltx` });
    if (status < 200 || status >= 300) {
      if (page === 1) throw new Error(`JAVCOSMOS_LIST_HTTP_${status}`);
      break;
    }
    const parsed = parseJavcosmosWorkCards(body);
    if (parsed.length === 0) break;
    for (const item of parsed) {
      if (seen.has(item.work_id)) continue;
      seen.add(item.work_id);
      items.push(item);
    }
  }
  items.sort((a, b) => {
    if (b.score !== a.score) return b.score - a.score;
    if (a.release_date !== b.release_date) return b.release_date.localeCompare(a.release_date);
    return b.work_id.localeCompare(a.work_id);
  });
  return items;
}

async function fetchJavcosmosDetail(session: JavcosmosSession, workID: string): Promise<LtxHighlightDetail> {
  const url = `${JC_ORIGIN}/work/${workID}`;
  const { status, body } = await session.getText(url, { referer: `${JC_ORIGIN}/zones/ltx` });
  if (status < 200 || status >= 300) throw new Error(`JAVCOSMOS_DETAIL_HTTP_${status}`);
  const detail = parseJavcosmosWorkDetail(body, workID);
  if (!detail.cover_url && detail.stills.length === 0 && !detail.title) {
    throw new Error("JAVCOSMOS_DETAIL_EMPTY");
  }
  return detail;
}

async function fetchJavcosmosMagnets(session: JavcosmosSession, workID: string, code: string): Promise<JcMagnetsResponse> {
  // 磁力接口要求先打开作品页，补一次详情访问把浏览 cookie 带上。
  await session.getText(`${JC_ORIGIN}/work/${workID}`, { referer: `${JC_ORIGIN}/zones/ltx` });
  const url = `${JC_ORIGIN}/api/works/${workID}/magnets?v=2`;
  const { status, data, body } = await session.getJson<JcMagnetsResponse>(url, { referer: `${JC_ORIGIN}/work/${workID}` });
  if (data) {
    if (status >= 200 && status < 300) return data;
    if (data.code === "login") throw new Error("JAVCOSMOS_LOGIN_REQUIRED");
    throw new Error(`JAVCOSMOS_MAGNETS_HTTP_${status}`);
  }
  if (status === 401 || status === 403) throw new Error("JAVCOSMOS_LOGIN_REQUIRED");
  if (status >= 200 && status < 300) return { items: [] };
  throw new Error(`JAVCOSMOS_MAGNETS_HTTP_${status}${body ? "" : "_EMPTY"}`);
}

function errorMessage(error: unknown): string {
  if (error instanceof Error) return error.message.slice(0, 200);
  return String(error).slice(0, 200);
}

async function runPool<T>(tasks: (() => Promise<T>)[], concurrency: number): Promise<T[]> {
  const results: T[] = new Array(tasks.length);
  let cursor = 0;
  const workers = new Array(Math.max(1, Math.min(concurrency, tasks.length))).fill(null).map(async () => {
    while (cursor < tasks.length) {
      const index = cursor;
      cursor += 1;
      results[index] = await tasks[index]!();
    }
  });
  await Promise.all(workers);
  return results;
}

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

export type LtxHighlightSyncOptions = {
  pages?: number;
  details?: number;
  linkLimit?: number;
  forceLinks?: boolean;
  forceDetails?: boolean;
};

let syncInFlight: Promise<LtxHighlightSyncResult> | null = null;

export { refreshStaleHighlightLinks };

export async function syncLtxHighlights(
  env: LtxHighlightBindings,
  options: LtxHighlightSyncOptions = {},
): Promise<LtxHighlightSyncResult> {
  if (syncInFlight) return syncInFlight;
  const run = runLtxHighlightSync(env, options);
  syncInFlight = run;
  try {
    return await run;
  } finally {
    syncInFlight = null;
  }
}

async function runLtxHighlightSync(
  env: LtxHighlightBindings,
  options: LtxHighlightSyncOptions,
): Promise<LtxHighlightSyncResult> {
  const ts = Date.now();
  const pages = Math.max(1, Math.min(MAX_LIST_PAGES, Math.floor(options.pages ?? DEFAULT_LIST_PAGES) || DEFAULT_LIST_PAGES));
  const detailsLimit = Math.max(0, Math.min(200, Math.floor(options.details ?? 48)));
  const linkLimit = Math.max(0, Math.min(100, Math.floor(options.linkLimit ?? 48)));
  const session = new JavcosmosSession();
  const result: LtxHighlightSyncResult = {
    ok: false,
    list_items: 0,
    details_fetched: 0,
    detail_errors: 0,
    links_fetched: 0,
    links_available: 0,
    link_errors: 0,
    saved: 0,
    synced_at: ts,
    auth_refreshed: false,
    first_error: "",
  };
  const noteError = (message: string): void => {
    if (!result.first_error) result.first_error = message;
  };

  const listItems = await fetchJavcosmosList(session, pages);
  result.list_items = listItems.length;
  if (listItems.length === 0) {
    noteError("JAVCOSMOS_LIST_EMPTY");
    return result;
  }

  const existingRows = await loadAllRows(env.DB);
  const existingByID = new Map(existingRows.map((row) => [row.work_id, row] as const));
  const rows = new Map<string, LtxHighlightRow>();

  for (let index = 0; index < listItems.length; index += 1) {
    const listItem = listItems[index]!;
    const existing = existingByID.get(listItem.work_id);
    const detailFresh = existing && existing.fetched_at > 0 && ts - existing.fetched_at < DETAIL_STALE_AFTER_MS;
    rows.set(listItem.work_id, {
      work_id: listItem.work_id,
      code: existing?.code || listItem.code,
      title: existing?.title || listItem.title,
      title_ja: existing?.title_ja || "",
      score: listItem.score || existing?.score || 0,
      release_date: listItem.release_date || existing?.release_date || "",
      duration_minutes: existing?.duration_minutes || 0,
      maker: existing?.maker || "",
      series: existing?.series || "",
      actresses_json: existing?.actresses_json || "[]",
      genres_json: existing?.genres_json || "[]",
      cover_url: existing?.cover_url || listItem.cover_url,
      stills_json: existing?.stills_json || "[]",
      detail_url: listItem.detail_url,
      owner: LTX_HIGHLIGHT_OWNER,
      tags_json: JSON.stringify([LTX_HIGHLIGHT_TAG]),
      resources_json: existing?.resources_json || "[]",
      magnet: existing?.magnet || "",
      ed2k: existing?.ed2k || "",
      has_links: existing?.has_links || 0,
      has_subtitles: listItem.has_subtitles ? 1 : (existing?.has_subtitles || 0),
      links_checked_at: existing?.links_checked_at || 0,
      link_error: existing?.link_error || "",
      active: 1,
      fetched_at: detailFresh ? (existing?.fetched_at || 0) : 0,
      updated_at: ts,
    });
  }

  // 1) 详情：封面、剧照、完整资料。
  const detailTargets = Array.from(rows.values())
    .filter((row) => options.forceDetails || row.fetched_at === 0 || row.stills_json === "[]")
    .slice(0, detailsLimit);
  if (detailTargets.length > 0) {
    const detailResults = await runPool(
      detailTargets.map((row) => async () => {
        try {
          const detail = await fetchJavcosmosDetail(session, row.work_id);
          return { workID: row.work_id, detail, error: "" };
        } catch (error) {
          return { workID: row.work_id, detail: null, error: errorMessage(error) };
        }
      }),
      4,
    );
    for (const entry of detailResults) {
      const row = rows.get(entry.workID);
      if (!row) continue;
      if (!entry.detail) {
        result.detail_errors += 1;
        noteError(entry.error);
        row.link_error = row.link_error || entry.error;
        continue;
      }
      const detail = entry.detail;
      result.details_fetched += 1;
      row.code = detail.code || row.code;
      row.title = detail.title || row.title;
      row.title_ja = detail.title_ja || row.title_ja;
      row.release_date = detail.release_date || row.release_date;
      row.duration_minutes = detail.duration_minutes || row.duration_minutes;
      row.maker = detail.maker || row.maker;
      row.series = detail.series || row.series;
      if (detail.actresses.length > 0) row.actresses_json = JSON.stringify(detail.actresses);
      if (detail.genres.length > 0) row.genres_json = JSON.stringify(detail.genres);
      if (detail.cover_url) row.cover_url = detail.cover_url;
      if (detail.stills.length > 0) row.stills_json = JSON.stringify(detail.stills);
      row.detail_url = detail.detail_url || row.detail_url;
      row.fetched_at = ts;
    }
  }

  // 2) 磁力 / ed2k：需要登录态；无登录态时保留已有链接并记录错误。
  const linkTargets = Array.from(rows.values())
    .filter((row) => options.forceLinks
      || row.links_checked_at === 0
      || ts - row.links_checked_at >= LINK_STALE_AFTER_MS)
    .sort((a, b) => Number(b.has_links === 0) - Number(a.has_links === 0))
    .slice(0, linkLimit);
  if (linkTargets.length > 0) {
    const auth = await loadUsableAuthCookie(env);
    result.auth_refreshed = auth.refreshed;
    if (!auth.cookie) {
      result.link_errors = linkTargets.length;
      noteError(auth.error || "JAVCOSMOS_COOKIE_NOT_CONFIGURED");
      for (const row of linkTargets) {
        row.links_checked_at = ts;
        row.link_error = auth.error || "JAVCOSMOS_COOKIE_NOT_CONFIGURED";
      }
    } else {
      session.absorbAuthCookie(auth.cookie);
      let authRetryDone = false;
      for (let index = 0; index < linkTargets.length; index += 1) {
        const row = linkTargets[index]!;
        try {
          let data = await fetchJavcosmosMagnets(session, row.work_id, row.code);
          let normalized = normalizeJavcosmosMagnets(row.code, data.owner ?? null, data.items ?? []);
          if (normalized.resources.length === 0 && data.code === "login") {
            throw new Error("JAVCOSMOS_LOGIN_REQUIRED");
          }
          result.links_fetched += 1;
          if (normalized.resources.length > 0) result.links_available += 1;
          row.resources_json = JSON.stringify(normalized.resources);
          row.magnet = normalized.magnet;
          row.ed2k = normalized.ed2k;
          row.has_links = normalized.resources.length > 0 ? 1 : 0;
          row.links_checked_at = ts;
          row.link_error = "";
        } catch (error) {
          const message = errorMessage(error);
          if (message === "JAVCOSMOS_LOGIN_REQUIRED" && !authRetryDone) {
            authRetryDone = true;
            const refreshed = await refreshJavcosmosAuth(env, auth.cookie);
            if (refreshed) {
              result.auth_refreshed = true;
              auth.cookie = refreshed;
              session.absorbAuthCookie(refreshed);
              index -= 1;
              continue;
            }
          }
          result.link_errors += 1;
          noteError(message);
          row.links_checked_at = ts;
          row.link_error = message;
        }
        if (index + 1 < linkTargets.length) await sleep(120);
      }
    }
  }

  // 3) 写回 D1。
  const allRows = Array.from(rows.values());
  const statements = allRows.map((row) => env.DB.prepare(
    `INSERT INTO ltx_highlights (
       work_id, code, title, title_ja, score, release_date, duration_minutes, maker, series,
       actresses_json, genres_json, cover_url, stills_json, detail_url, owner, tags_json,
       resources_json, magnet, ed2k, has_links, has_subtitles, links_checked_at, link_error,
       active, fetched_at, updated_at
     ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT(work_id) DO UPDATE SET
       code = excluded.code,
       title = excluded.title,
       title_ja = excluded.title_ja,
       score = excluded.score,
       release_date = excluded.release_date,
       duration_minutes = excluded.duration_minutes,
       maker = excluded.maker,
       series = excluded.series,
       actresses_json = excluded.actresses_json,
       genres_json = excluded.genres_json,
       cover_url = excluded.cover_url,
       stills_json = excluded.stills_json,
       detail_url = excluded.detail_url,
       owner = excluded.owner,
       tags_json = excluded.tags_json,
       resources_json = excluded.resources_json,
       magnet = excluded.magnet,
       ed2k = excluded.ed2k,
       has_links = excluded.has_links,
       has_subtitles = excluded.has_subtitles,
       links_checked_at = excluded.links_checked_at,
       link_error = excluded.link_error,
       active = excluded.active,
       fetched_at = excluded.fetched_at,
       updated_at = excluded.updated_at`,
  ).bind(
    row.work_id, row.code, row.title, row.title_ja, row.score, row.release_date, row.duration_minutes,
    row.maker, row.series, row.actresses_json, row.genres_json, row.cover_url, row.stills_json,
    row.detail_url, row.owner, row.tags_json, row.resources_json, row.magnet, row.ed2k, row.has_links,
    row.has_subtitles, row.links_checked_at, row.link_error, row.active, row.fetched_at, row.updated_at,
  ));
  // 增量同步只刷新当前抓取的前几页，不能把未出现在本批列表中的既有高分条目置为失效；
  // 否则 979 条完整回填数据会在 pages=1/2 的自动刷新后被误停用到只剩 24 条。
  if (statements.length > 0) await env.DB.batch(statements);
  await writeAppConfigNumber(env.DB, JC_SYNCED_AT_KEY, ts);

  result.saved = allRows.length;
  result.ok = result.list_items > 0 && result.detail_errors === 0;
  if (result.detail_errors > 0) noteError(result.first_error || "JAVCOSMOS_DETAIL_PARTIAL");
  return result;
}

async function refreshOneHighlightLinks(env: LtxHighlightBindings, workID: string): Promise<{ ok: boolean; item: LtxHighlightItem | null; error: string; refreshed: boolean }> {
  const row = await env.DB.prepare("SELECT * FROM ltx_highlights WHERE work_id = ?").bind(workID).first<LtxHighlightRow>();
  if (!row) return { ok: false, item: null, error: "LTX_HIGHLIGHT_NOT_FOUND", refreshed: false };
  const auth = await loadUsableAuthCookie(env);
  if (!auth.cookie) return { ok: false, item: null, error: auth.error || "JAVCOSMOS_COOKIE_NOT_CONFIGURED", refreshed: false };
  const session = new JavcosmosSession();
  session.absorbAuthCookie(auth.cookie);
  const ts = Date.now();
  try {
    let data = await fetchJavcosmosMagnets(session, workID, row.code);
    let refreshed = auth.refreshed;
    let normalized = normalizeJavcosmosMagnets(row.code, data.owner ?? null, data.items ?? []);
    if (normalized.resources.length === 0 && data.code === "login") {
      const nextCookie = await refreshJavcosmosAuth(env, auth.cookie);
      if (!nextCookie) throw new Error("JAVCOSMOS_LOGIN_REQUIRED");
      refreshed = true;
      session.absorbAuthCookie(nextCookie);
      data = await fetchJavcosmosMagnets(session, workID, row.code);
      normalized = normalizeJavcosmosMagnets(row.code, data.owner ?? null, data.items ?? []);
    }
    await env.DB.prepare(
      `UPDATE ltx_highlights
       SET resources_json = ?, magnet = ?, ed2k = ?, has_links = ?, links_checked_at = ?, link_error = '', updated_at = ?
       WHERE work_id = ?`,
    ).bind(
      JSON.stringify(normalized.resources), normalized.magnet, normalized.ed2k,
      normalized.resources.length > 0 ? 1 : 0, ts, ts, workID,
    ).run();
    const updated = await env.DB.prepare("SELECT * FROM ltx_highlights WHERE work_id = ?").bind(workID).first<LtxHighlightRow>();
    return { ok: true, item: updated ? serializeHighlightRow(updated, PUBLIC_ORIGIN_DEFAULT) : null, error: "", refreshed };
  } catch (error) {
    const message = errorMessage(error);
    await env.DB.prepare("UPDATE ltx_highlights SET links_checked_at = ?, link_error = ?, updated_at = ? WHERE work_id = ?")
      .bind(ts, message, ts, workID).run().catch(() => undefined);
    return { ok: false, item: null, error: message, refreshed: auth.refreshed };
  }
}

async function refreshOneHighlightDetail(env: LtxHighlightBindings, workID: string): Promise<{ ok: boolean; error: string }> {
  const row = await env.DB.prepare("SELECT * FROM ltx_highlights WHERE work_id = ?").bind(workID).first<LtxHighlightRow>();
  if (!row) return { ok: false, error: "LTX_HIGHLIGHT_NOT_FOUND" };
  const session = new JavcosmosSession();
  try {
    const detail = await fetchJavcosmosDetail(session, workID);
    const ts = Date.now();
    await env.DB.prepare(
      `UPDATE ltx_highlights
       SET code = ?, title = ?, title_ja = ?, release_date = ?, duration_minutes = ?, maker = ?, series = ?,
           actresses_json = ?, genres_json = ?, cover_url = ?, stills_json = ?, detail_url = ?,
           fetched_at = ?, updated_at = ?
       WHERE work_id = ?`,
    ).bind(
      detail.code || row.code,
      detail.title || row.title,
      detail.title_ja || row.title_ja,
      detail.release_date || row.release_date,
      detail.duration_minutes || row.duration_minutes,
      detail.maker || row.maker,
      detail.series || row.series,
      detail.actresses.length > 0 ? JSON.stringify(detail.actresses) : row.actresses_json,
      detail.genres.length > 0 ? JSON.stringify(detail.genres) : row.genres_json,
      detail.cover_url || row.cover_url,
      detail.stills.length > 0 ? JSON.stringify(detail.stills) : row.stills_json,
      detail.detail_url || row.detail_url,
      ts, ts, workID,
    ).run();
    return { ok: true, error: "" };
  } catch (error) {
    return { ok: false, error: errorMessage(error) };
  }
}

async function refreshStaleHighlightLinks(
  env: LtxHighlightBindings,
  limit = 16,
): Promise<{ ok: boolean; processed: number; updated: number; failed: number; error: string }> {
  const safeLimit = Math.max(1, Math.min(40, Math.floor(limit) || 16));
  const auth = await loadUsableAuthCookie(env);
  if (!auth.cookie) {
    return { ok: false, processed: 0, updated: 0, failed: 0, error: auth.error || "JAVCOSMOS_COOKIE_NOT_CONFIGURED" };
  }
  const session = new JavcosmosSession();
  session.absorbAuthCookie(auth.cookie);
  let cookie = auth.cookie;
  let authRetryUsed = false;
  const rows = await env.DB.prepare(
    `SELECT work_id, code FROM ltx_highlights
     WHERE active = 1
     ORDER BY links_checked_at ASC, work_id ASC
     LIMIT ?`,
  ).bind(safeLimit).all<{ work_id: string; code: string }>();
  const targets = rows.results ?? [];
  let updated = 0;
  let failed = 0;
  let firstError = "";
  for (let index = 0; index < targets.length; index += 1) {
    const target = targets[index]!;
    const ts = Date.now();
    try {
      let data = await fetchJavcosmosMagnets(session, target.work_id, target.code);
      let normalized = normalizeJavcosmosMagnets(target.code, data.owner ?? null, data.items ?? []);
      if (normalized.resources.length === 0 && data.code === "login" && !authRetryUsed) {
        authRetryUsed = true;
        const nextCookie = await refreshJavcosmosAuth(env, cookie);
        if (nextCookie) {
          cookie = nextCookie;
          session.absorbAuthCookie(nextCookie);
          data = await fetchJavcosmosMagnets(session, target.work_id, target.code);
          normalized = normalizeJavcosmosMagnets(target.code, data.owner ?? null, data.items ?? []);
        }
      }
      if (normalized.resources.length === 0 && data.code === "login") throw new Error("JAVCOSMOS_LOGIN_REQUIRED");
      await env.DB.prepare(
        `UPDATE ltx_highlights
         SET resources_json = ?, magnet = ?, ed2k = ?, has_links = ?, links_checked_at = ?, link_error = '', updated_at = ?
         WHERE work_id = ?`,
      ).bind(
        JSON.stringify(normalized.resources), normalized.magnet, normalized.ed2k,
        normalized.resources.length > 0 ? 1 : 0, ts, ts, target.work_id,
      ).run();
      updated += 1;
    } catch (error) {
      failed += 1;
      const message = errorMessage(error);
      if (!firstError) firstError = message;
      await env.DB.prepare(
        "UPDATE ltx_highlights SET links_checked_at = ?, link_error = ?, updated_at = ? WHERE work_id = ?",
      ).bind(ts, message, ts, target.work_id).run().catch(() => undefined);
    }
    if (index + 1 < targets.length) await sleep(120);
  }
  return { ok: failed === 0, processed: targets.length, updated, failed, error: firstError };
}

// MARK: - 路由


// MARK: - javcosmos 榜单（日热度 / 周热度 / DMM 销量）

export type JcSpotlightCategory = "daily" | "weekly" | "sales";

export type JcSpotlightItem = {
  rank: number;
  work_id: string;
  code: string;
  title: string;
  actor: string;
  heat: number;
  cover_url: string;
  detail_url: string;
};

type JcSpotlightPayload = {
  category: JcSpotlightCategory;
  title: string;
  heat_label: string;
  source_url: string;
  synced_at: number;
  items: JcSpotlightItem[];
};

const JC_SPOTLIGHT_META: Record<JcSpotlightCategory, { title: string; path: string; heatLabel: string }> = {
  daily: { title: "日热度榜", path: "/rankings/daily", heatLabel: "当日播放" },
  weekly: { title: "周热度榜", path: "/rankings/weekly", heatLabel: "近 7 天播放" },
  sales: { title: "销量榜", path: "/rankings/dmm", heatLabel: "FANZA 周榜" },
};
const JC_SPOTLIGHT_TTL_MS = 10 * 60 * 1000;
const JC_SPOTLIGHT_CACHE_PREFIX = "ltx:spotlight:v1:";

function decodeAttribute(input: string): string {
  return decodeEntities(input).replace(/&amp;/g, "&").trim();
}

export function parseJavcosmosSpotlight(html: string, category: JcSpotlightCategory): JcSpotlightItem[] {
  const items: JcSpotlightItem[] = [];
  const seen = new Set<string>();
  const anchorPattern = /<a\b([^>]*)>([\s\S]*?)<\/a>/gi;
  let match: RegExpExecArray | null;
  while ((match = anchorPattern.exec(html)) !== null) {
    const attrs = match[1] ?? "";
    const inner = match[2] ?? "";
    if (!/class="[^"]*rank-(?:lead|pair-card|row)[^"]*"/i.test(attrs)) continue;
    const href = firstMatch(attrs, /href="\/work\/(\d+)"/i);
    if (!href || seen.has(href)) continue;
    const coverRaw = firstMatch(inner, /<img[^>]*\bsrc="([^"]+)"/i);
    const alt = decodeAttribute(firstMatch(inner, /<img[^>]*\balt="([^"]*)"/i));
    const code = decodeAttribute(firstMatch(inner, /class="code-plate[^"]*"[^>]*aria-label="([^"]+)"/i))
      || alt.replace(/\s*封面\s*$/u, "").trim();
    const rankRaw = firstMatch(inner, /class="rank-num"[^>]*>\s*(\d+)/i);
    const titleRaw = firstMatch(inner, /class="rank-(?:lead|row|pair)-title"[^>]*>([\s\S]*?)<\/p>/i);
    const actorRaw = firstMatch(inner, /class="ready-who"[^>]*>([\s\S]*?)<\/p>/i);
    const heatRaw = firstMatch(inner, /class="heat-count"[^>]*>[\s\S]*?<strong[^>]*>\s*([\d,]+)/i);
    const title = stripTags(titleRaw) || (alt ? alt.replace(/\s*封面\s*$/u, "").trim() : code);
    if (!code && !title) continue;
    seen.add(href);
    items.push({
      rank: Number.parseInt(rankRaw || "", 10) || items.length + 1,
      work_id: href,
      code,
      title,
      actor: stripTags(actorRaw),
      heat: Number.parseInt((heatRaw || "0").replace(/,/g, ""), 10) || 0,
      cover_url: decodeAttribute(coverRaw),
      detail_url: `${JC_ORIGIN}/work/${href}`,
    });
    if (items.length >= 120) break;
  }
  items.sort((a, b) => a.rank - b.rank);
  // 榜单名次以页面打印为准；遇到缺失序号时顺延补齐，避免卡片出现 #0。
  for (let index = 0; index < items.length; index += 1) {
    if (!items[index]!.rank) items[index]!.rank = index + 1;
  }
  return items;
}

async function readSpotlightCache(env: LtxHighlightBindings & { LTX_CACHE?: KVNamespace }, category: JcSpotlightCategory): Promise<JcSpotlightPayload | null> {
  try {
    const raw = await env.LTX_CACHE?.get(JC_SPOTLIGHT_CACHE_PREFIX + category);
    if (!raw) return null;
    const parsed = JSON.parse(raw) as JcSpotlightPayload;
    if (!parsed || !Array.isArray(parsed.items) || parsed.items.length === 0) return null;
    return parsed;
  } catch {
    return null;
  }
}

async function writeSpotlightCache(env: LtxHighlightBindings & { LTX_CACHE?: KVNamespace }, payload: JcSpotlightPayload): Promise<void> {
  try {
    await env.LTX_CACHE?.put(JC_SPOTLIGHT_CACHE_PREFIX + payload.category, JSON.stringify(payload), {
      expirationTtl: 6 * 60 * 60,
    });
  } catch {
    // KV 未绑定或写入失败不影响本次响应。
  }
}

async function fetchJavcosmosSpotlight(
  env: LtxHighlightBindings,
  category: JcSpotlightCategory,
): Promise<JcSpotlightPayload> {
  const meta = JC_SPOTLIGHT_META[category];
  const url = `${JC_ORIGIN}${meta.path}`;
  const session = new JavcosmosSession();
  await session.ensureGate();
  let response = await session.getText(url, { referer: `${JC_ORIGIN}/rankings` });
  if (response.status === 401 || response.status === 403) {
    const auth = await loadUsableAuthCookie(env).catch(() => ({ cookie: "", refreshed: false, error: "" }));
    if (auth.cookie) {
      session.absorbAuthCookie(auth.cookie);
      response = await session.getText(url, { referer: `${JC_ORIGIN}/rankings` });
    }
  }
  if (response.status !== 200) throw new Error(`JAVCOSMOS_RANKING_HTTP_${response.status}`);
  const items = parseJavcosmosSpotlight(response.body, category);
  if (items.length === 0) throw new Error("JAVCOSMOS_RANKING_EMPTY");
  return {
    category,
    title: meta.title,
    heat_label: meta.heatLabel,
    source_url: url,
    synced_at: Date.now(),
    items,
  };
}

async function serveSpotlight(
  env: LtxHighlightBindings & { LTX_CACHE?: KVNamespace },
  category: JcSpotlightCategory,
): Promise<{ payload: JcSpotlightPayload; stale: boolean; error: string }> {
  const cached = await readSpotlightCache(env, category);
  const isFresh = cached !== null && Date.now() - cached.synced_at < JC_SPOTLIGHT_TTL_MS;
  if (cached && isFresh) return { payload: cached, stale: false, error: "" };
  try {
    const fresh = await fetchJavcosmosSpotlight(env, category);
    await writeSpotlightCache(env, fresh);
    return { payload: fresh, stale: false, error: "" };
  } catch (error) {
    if (cached) return { payload: cached, stale: true, error: errorMessage(error) };
    return {
      payload: {
        category,
        title: JC_SPOTLIGHT_META[category].title,
        heat_label: JC_SPOTLIGHT_META[category].heatLabel,
        source_url: `${JC_ORIGIN}${JC_SPOTLIGHT_META[category].path}`,
        synced_at: 0,
        items: [],
      },
      stale: true,
      error: errorMessage(error),
    };
  }
}

export function createLtxHighlightRoutes(): Hono {
  const router = new Hono();

  router.get("/api/ltx/spotlight", async (c) => {
    const env = c.env as unknown as LtxHighlightBindings & { DB: D1Database; LTX_CACHE?: KVNamespace };
    const rawCategory = (c.req.query("category") ?? "daily").toLowerCase();
    if (rawCategory !== "daily" && rawCategory !== "weekly" && rawCategory !== "sales") {
      return c.json({ ok: false, error: "INVALID_CATEGORY", categories: ["daily", "weekly", "sales"] }, 400);
    }
    const category = rawCategory as JcSpotlightCategory;
    const limit = Math.max(1, Math.min(120, Number.parseInt(c.req.query("limit") ?? "100", 10) || 100));
    const result = await serveSpotlight(env, category);
    const payload = result.payload;
    const response = {
      ok: payload.items.length > 0,
      category,
      title: payload.title,
      heat_label: payload.heat_label,
      source: "javcosmos",
      source_url: payload.source_url,
      synced_at: payload.synced_at,
      stale: result.stale,
      cached: !result.stale,
      error: payload.items.length > 0 ? result.error : (result.error || "JAVCOSMOS_RANKING_EMPTY"),
      total: payload.items.length,
      categories: [
        { id: "daily", title: "日热度榜" },
        { id: "weekly", title: "周热度榜" },
        { id: "sales", title: "销量榜" },
      ],
      items: payload.items.slice(0, limit),
    };
    return c.json(response, payload.items.length > 0 ? 200 : 502);
  });

  router.get("/api/ltx/highlights", async (c) => {
    const env = c.env as unknown as LtxHighlightBindings & { DB: D1Database };
    const limit = Math.max(1, Math.min(60, Number.parseInt(c.req.query("limit") ?? "24", 10) || 24));
    const offset = Math.max(0, Number.parseInt(c.req.query("offset") ?? "0", 10) || 0);
    const syncedAt = await readAppConfigNumber(env.DB, JC_SYNCED_AT_KEY);
    let rows: LtxHighlightRow[] = [];
    let total = 0;
    try {
      const countRow = await env.DB.prepare("SELECT COUNT(*) AS total FROM ltx_highlights WHERE active = 1").first<{ total: number }>();
      total = Number(countRow?.total ?? 0);
      const result = await env.DB.prepare(
        `SELECT * FROM ltx_highlights WHERE active = 1
         ORDER BY score DESC, release_date DESC, work_id DESC LIMIT ? OFFSET ?`,
      ).bind(limit, offset).all<LtxHighlightRow>();
      rows = result.results ?? [];
    } catch {
      return c.json({
        ok: false,
        error: "LTX_HIGHLIGHT_TABLE_NOT_READY",
        items: [],
        total: 0,
        synced_at: 0,
        source: "javcosmos",
        owner: LTX_HIGHLIGHT_OWNER,
        tag: LTX_HIGHLIGHT_TAG,
      }, 503);
    }
    const origin = new URL(c.req.url).origin;
    const stale = syncedAt === 0 || Date.now() - syncedAt >= STALE_AFTER_MS;
    if (stale) {
      try {
        c.executionCtx.waitUntil(syncLtxHighlights(env, { pages: 1, details: 4, linkLimit: 8 }).catch(() => undefined));
      } catch {
        // 无 ExecutionContext（本地测试）时跳过后台刷新。
      }
    }
    const items = rows.map((row) => serializeHighlightRow(row, origin));
    return c.json({
      ok: true,
      items,
      total,
      limit,
      offset,
      synced_at: syncedAt,
      stale,
      source: "javcosmos",
      source_url: `${JC_ORIGIN}/zones/ltx?sort=rated`,
      owner: LTX_HIGHLIGHT_OWNER,
      tag: LTX_HIGHLIGHT_TAG,
      links_ready: items.filter((item) => item.has_links).length,
    });
  });

  router.get("/api/ltx/highlights/:workId", async (c) => {
    const env = c.env as unknown as LtxHighlightBindings & { DB: D1Database };
    const workID = (c.req.param("workId") ?? "").replace(/[^0-9]/g, "");
    if (!workID) return c.json({ ok: false, error: "INVALID_WORK_ID", item: null }, 400);
    const loadRow = () => env.DB.prepare("SELECT * FROM ltx_highlights WHERE work_id = ? AND active = 1")
      .bind(workID).first<LtxHighlightRow>().catch(() => null);
    let row = await loadRow();
    if (!row) return c.json({ ok: false, error: "LTX_HIGHLIGHT_NOT_FOUND", item: null }, 404);
    // 详情页实时刷新：打开作品时如果链接超过 5 分钟未校验，或还没有剧照/详情过期，
    // 当场回源取一次最新磁力与剧照；源站失败时静默退回已缓存数据。
    const now = Date.now();
    let refreshed = false;
    const tasks: Array<Promise<{ ok: boolean } | null>> = [];
    if (now - Number(row.links_checked_at || 0) >= 5 * 60 * 1000) {
      tasks.push(refreshOneHighlightLinks(env, workID).catch(() => null));
    }
    if (row.stills_json === "[]" || now - Number(row.fetched_at || 0) >= 7 * 24 * 60 * 60 * 1000) {
      tasks.push(refreshOneHighlightDetail(env, workID).catch(() => null));
    }
    if (tasks.length > 0) {
      const results = await Promise.all(tasks);
      refreshed = results.some((result) => result?.ok === true);
      row = (await loadRow()) ?? row;
    }
    const origin = new URL(c.req.url).origin;
    return c.json({
      ok: true,
      item: serializeHighlightRow(row, origin),
      owner: LTX_HIGHLIGHT_OWNER,
      tag: LTX_HIGHLIGHT_TAG,
      refreshed,
    });
  });

  router.get("/api/admin/ltx-highlights", async (c) => {
    const env = c.env as unknown as LtxHighlightBindings & { DB: D1Database };
    const syncedAt = await readAppConfigNumber(env.DB, JC_SYNCED_AT_KEY);
    let rows: LtxHighlightRow[] = [];
    try {
      rows = await loadAllRows(env.DB);
    } catch {
      return c.json({ ok: false, error: "LTX_HIGHLIGHT_TABLE_NOT_READY", items: [], total: 0, synced_at: 0 }, 503);
    }
    const origin = new URL(c.req.url).origin;
    const items = rows.map((row) => serializeHighlightRow(row, origin));
    return c.json({
      ok: true,
      items,
      total: items.length,
      synced_at: syncedAt,
      links_ready: items.filter((item) => item.has_links).length,
      owner: LTX_HIGHLIGHT_OWNER,
      tag: LTX_HIGHLIGHT_TAG,
    });
  });

  router.post("/api/admin/ltx-highlights/sync", async (c) => {
    const env = c.env as unknown as LtxHighlightBindings & { DB: D1Database };
    let body: Record<string, unknown> = {};
    try {
      body = await c.req.json<Record<string, unknown>>();
    } catch {
      body = {};
    }
    const pages = typeof body.pages === "number" ? body.pages : undefined;
    const details = typeof body.details === "number" ? body.details : undefined;
    const linkLimit = typeof body.link_limit === "number"
      ? body.link_limit
      : (typeof body.linkLimit === "number" ? body.linkLimit : undefined);
    const forceLinks = body.force_links === true || body.forceLinks === true;
    const forceDetails = body.force_details === true || body.forceDetails === true;
    try {
      const result = await syncLtxHighlights(env, { pages, details, linkLimit, forceLinks, forceDetails });
      return c.json(result, result.ok ? 200 : 502);
    } catch (error) {
      return c.json({
        ok: false,
        error: errorMessage(error),
        list_items: 0, details_fetched: 0, detail_errors: 0, links_fetched: 0,
        links_available: 0, link_errors: 0, saved: 0, synced_at: Date.now(), auth_refreshed: false,
      }, 502);
    }
  });

  router.post("/api/admin/ltx-highlights/:workId/links", async (c) => {
    const env = c.env as unknown as LtxHighlightBindings & { DB: D1Database };
    const workID = (c.req.param("workId") ?? "").replace(/[^0-9]/g, "");
    if (!workID) return c.json({ ok: false, error: "INVALID_WORK_ID" }, 400);
    const result = await refreshOneHighlightLinks(env, workID);
    return c.json(result, result.ok ? 200 : (result.error === "LTX_HIGHLIGHT_NOT_FOUND" ? 404 : 502));
  });

  router.post("/api/admin/ltx-highlights/refresh-stale-links", async (c) => {
    const env = c.env as unknown as LtxHighlightBindings & { DB: D1Database };
    let body: Record<string, unknown> = {};
    try {
      body = await c.req.json<Record<string, unknown>>();
    } catch {
      body = {};
    }
    const limit = typeof body.limit === "number" ? body.limit : 16;
    const result = await refreshStaleHighlightLinks(env, limit);
    return c.json(result, result.ok ? 200 : 502);
  });

  router.post("/api/admin/ltx-highlights/auth", async (c) => {
    const env = c.env as unknown as LtxHighlightBindings & { DB: D1Database };
    let body: Record<string, unknown> = {};
    try {
      body = await c.req.json<Record<string, unknown>>();
    } catch {
      body = {};
    }
    const cookie = typeof body.cookie === "string" ? body.cookie.trim() : "";
    if (!cookie) return c.json({ ok: false, error: "MISSING_COOKIE" }, 400);
    await storeAuthCookie(env, cookie);
    return c.json({ ok: true, stored: true, length: cookie.length });
  });

  return router;
}