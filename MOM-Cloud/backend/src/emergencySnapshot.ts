/**
 * D1 免费版日读额度耗尽时的应急只读快照层。
 *
 * 背景：Cloudflare D1 的 5,000,000 行/日读取额度是账号级限制，耗尽后当天所有 D1 查询都会失败。
 * 这里在 Worker 入口拦截后台首页与各面板的只读接口，从 KV 返回当天早些时候导出的快照；
 * 公告与云端配置支持写入 KV 覆盖，其余写操作明确返回只读提示。
 *
 * 到期时间由 D1_EMERGENCY_UNTIL 控制（ISO 时间），到期后自动回到真实 D1，不需要再次发版。
 */

import type { Context, MiddlewareHandler } from "hono";

type EmergencyEnv = {
  LTX_CACHE?: KVNamespace;
  D1_EMERGENCY_UNTIL?: string;
};

const PREFIX = "emergency:v1:";
const READONLY_MESSAGE = "Cloudflare D1 每日额度恢复中（北京时间 08:00 自动恢复），当前后台为只读快照模式。";

function emergencyActive(env: EmergencyEnv): boolean {
  const raw = env.D1_EMERGENCY_UNTIL?.trim() ?? "";
  if (!raw) return false;
  const until = Date.parse(raw);
  return Number.isFinite(until) && Date.now() < until;
}

async function kvGetJson<T = unknown>(env: EmergencyEnv, key: string): Promise<T | null> {
  try {
    const text = await env.LTX_CACHE?.get(PREFIX + key);
    if (!text) return null;
    return JSON.parse(text) as T;
  } catch {
    return null;
  }
}

async function kvPutJson(env: EmergencyEnv, key: string, value: unknown): Promise<boolean> {
  try {
    await env.LTX_CACHE?.put(PREFIX + key, JSON.stringify(value));
    return true;
  } catch {
    return false;
  }
}

async function snapshotJson(c: Context, env: EmergencyEnv, key: string, fallback: unknown, status = 200): Promise<Response> {
  const data = await kvGetJson(env, key);
  if (data === null) return c.json(fallback as object, status as 200);
  return c.json(data as object, status as 200);
}

type Announcement = {
  id: number;
  title: string;
  body: string;
  published: number;
  created_at: number;
  updated_at: number;
};

async function readAnnouncements(env: EmergencyEnv): Promise<Announcement[]> {
  const list = await kvGetJson<Announcement[]>(env, "announcements");
  return Array.isArray(list) ? list : [];
}

async function readConfigMap(env: EmergencyEnv): Promise<Record<string, string>> {
  const map = await kvGetJson<Record<string, string>>(env, "config_items");
  if (!map || typeof map !== "object") return {};
  const output: Record<string, string> = {};
  for (const [key, value] of Object.entries(map)) {
    if (typeof value === "string") output[key] = value;
  }
  return output;
}

function unauthorized(c: Context): Response {
  return c.json({ ok: false, error: "UNAUTHORIZED" }, 401);
}

/**
 * 后台已通过 /api/admin/* 鉴权后调用；非 admin 路径只处理公开只读接口。
 */
export function createEmergencySnapshotMiddleware(): MiddlewareHandler {
  return async (c, next) => {
    const env = c.env as unknown as EmergencyEnv;
    if (!emergencyActive(env)) return next();
    const path = c.req.path;
    if (path.startsWith("/api/admin/")) return next();
    if (c.req.method !== "GET") return next();

    switch (path) {
      case "/api/health":
      case "/api":
        return next();
      case "/api/sources":
        return snapshotJson(c, env, "sources", { ok: true, items: [] });
      case "/api/config": {
        const items = await readConfigMap(env);
        return c.json({ ok: true, items });
      }
      case "/api/announcements": {
        const items = (await readAnnouncements(env))
          .filter((item) => item.published === 1)
          .sort((a, b) => b.created_at - a.created_at || b.id - a.id);
        return c.json({ ok: true, items });
      }
      case "/api/jav/stats":
        return snapshotJson(c, env, "jav_stats", { ok: true, works: 0, actresses: 0, last_updated: 0 });
      case "/api/ltx/stats":
        return snapshotJson(c, env, "ltx_stats", { ok: true, items: 0, active_items: 0, links_ready_items: 0 });
      case "/api/jav/works": {
        const q = (c.req.query("q") ?? "").trim();
        const actress = (c.req.query("actress") ?? "").trim();
        const genre = (c.req.query("genre") ?? "").trim();
        if (q || actress || genre) return c.json({ ok: false, error: READONLY_MESSAGE }, 503);
        return snapshotJson(c, env, "jav_works", { ok: true, items: [], total: 0, limit: 30, offset: 0 });
      }
      case "/api/ltx/items": {
        const q = (c.req.query("q") ?? "").trim();
        const category = (c.req.query("category") ?? "").trim();
        const actress = (c.req.query("actress") ?? "").trim();
        if (q || category || actress) return c.json({ ok: false, error: READONLY_MESSAGE }, 503);
        return snapshotJson(c, env, "ltx_items", { ok: true, items: [], total: 0, catalog_total: 0 });
      }
      case "/api/ltx/export/meta":
        return snapshotJson(c, env, "ltx_export_meta", { ok: false, version: 0, total_items: 0, d1_items: 0 }, 503);
      case "/api/remote-config":
        return snapshotJson(c, env, "remote_config", { ok: true, version: 0, item: null, updated_at: 0 });
      case "/api/cloud-features/meta":
        return snapshotJson(c, env, "cloud_features_meta", { ok: true, version: "0.12.2", features: {}, endpoints: {} });
      case "/api/ltx/highlights":
        return c.json({
          ok: true,
          items: [],
          total: 0,
          limit: 24,
          offset: 0,
          synced_at: 0,
          stale: true,
          source: "javcosmos",
          source_url: "https://javcosmos.com/zones/ltx?sort=rated",
          owner: "LTXLTX 无码（推荐）",
          tag: "ltx",
          links_ready: 0,
        });
      default:
        return next();
    }
  };
}

/**
 * 挂在 /api/admin/* 鉴权中间件之后，先返回只读快照；公告与云端配置的写入落到 KV。
 */
export function createEmergencyAdminMiddleware(): MiddlewareHandler {
  return async (c, next) => {
    const env = c.env as unknown as EmergencyEnv;
    if (!emergencyActive(env)) return next();
    const path = c.req.path;
    const method = c.req.method;
    const auth = c.req.header("Authorization") ?? "";
    if (!/^Bearer\s+\S+/i.test(auth)) return unauthorized(c);

    if (method === "GET") {
      switch (path) {
        case "/api/admin/sources":
          return snapshotJson(c, env, "admin_sources", { ok: true, items: [] });
        case "/api/admin/announcements": {
          const items = (await readAnnouncements(env))
            .slice()
            .sort((a, b) => b.created_at - a.created_at || b.id - a.id);
          return c.json({ ok: true, items });
        }
        case "/api/admin/jav/queue":
          return snapshotJson(c, env, "admin_jav_queue", { ok: true, stats: {}, items: [] });
        case "/api/admin/ltx/runs":
          return snapshotJson(c, env, "admin_ltx_runs", { ok: true, items: [] });
        case "/api/admin/ltx/accounts":
          return snapshotJson(c, env, "admin_ltx_accounts", { ok: true, pool_enabled: true, summary: {}, total: 0, limit: 0, offset: 0, items: [] });
        case "/api/admin/ltx-highlights":
          return c.json({
            ok: true,
            items: [],
            total: 0,
            synced_at: 0,
            links_ready: 0,
            owner: "LTXLTX 无码（推荐）",
            tag: "ltx",
          });
        default:
          return next();
      }
    }

    // 公告 CRUD（KV 覆盖）
    if (path === "/api/admin/announcements" && method === "POST") {
      let body: Record<string, unknown> = {};
      try { body = await c.req.json<Record<string, unknown>>(); } catch { body = {}; }
      const title = typeof body.title === "string" ? body.title.trim() : "";
      const content = typeof body.body === "string" ? body.body.trim() : "";
      if (!title || title.length > 120) return c.json({ ok: false, error: "INVALID_TITLE" }, 400);
      if (!content || content.length > 5000) return c.json({ ok: false, error: "INVALID_BODY" }, 400);
      const items = await readAnnouncements(env);
      const ts = Date.now();
      const item: Announcement = {
        id: items.reduce((max, row) => Math.max(max, row.id), 0) + 1,
        title,
        body: content,
        published: body.published === false ? 0 : 1,
        created_at: ts,
        updated_at: ts,
      };
      items.push(item);
      if (!(await kvPutJson(env, "announcements", items))) return c.json({ ok: false, error: READONLY_MESSAGE }, 503);
      return c.json({ ok: true, item }, 201);
    }
    const announcementMatch = /^\/api\/admin\/announcements\/(\d+)$/.exec(path);
    if (announcementMatch) {
      const id = Number(announcementMatch[1]);
      const items = await readAnnouncements(env);
      const index = items.findIndex((row) => row.id === id);
      if (index < 0) return c.json({ ok: false, error: "ANNOUNCEMENT_NOT_FOUND" }, 404);
      if (method === "DELETE") {
        items.splice(index, 1);
        if (!(await kvPutJson(env, "announcements", items))) return c.json({ ok: false, error: READONLY_MESSAGE }, 503);
        return c.json({ ok: true });
      }
      if (method === "PUT") {
        let body: Record<string, unknown> = {};
        try { body = await c.req.json<Record<string, unknown>>(); } catch { body = {}; }
        const title = typeof body.title === "string" ? body.title.trim() : "";
        const content = typeof body.body === "string" ? body.body.trim() : "";
        if (!title || title.length > 120) return c.json({ ok: false, error: "INVALID_TITLE" }, 400);
        if (!content || content.length > 5000) return c.json({ ok: false, error: "INVALID_BODY" }, 400);
        const updated: Announcement = {
          ...items[index],
          title,
          body: content,
          published: body.published === false ? 0 : 1,
          updated_at: Date.now(),
        };
        items[index] = updated;
        if (!(await kvPutJson(env, "announcements", items))) return c.json({ ok: false, error: READONLY_MESSAGE }, 503);
        return c.json({ ok: true, item: updated });
      }
    }

    // 云端配置写操作（KV 覆盖）
    const configMatch = /^\/api\/admin\/config\/(.+)$/.exec(path);
    if (configMatch && (method === "PUT" || method === "DELETE")) {
      const key = decodeURIComponent(configMatch[1] ?? "").trim();
      if (!/^[a-zA-Z0-9_.-]{1,80}$/.test(key)) return c.json({ ok: false, error: "INVALID_CONFIG_KEY" }, 400);
      const map = await readConfigMap(env);
      if (method === "DELETE") {
        delete map[key];
        if (!(await kvPutJson(env, "config_items", map))) return c.json({ ok: false, error: READONLY_MESSAGE }, 503);
        return c.json({ ok: true });
      }
      let body: Record<string, unknown> = {};
      try { body = await c.req.json<Record<string, unknown>>(); } catch { body = {}; }
      if (typeof body.value !== "string") return c.json({ ok: false, error: "INVALID_CONFIG_VALUE" }, 400);
      if (body.value.length > 10000) return c.json({ ok: false, error: "CONFIG_VALUE_TOO_LONG" }, 400);
      map[key] = body.value;
      if (!(await kvPutJson(env, "config_items", map))) return c.json({ ok: false, error: READONLY_MESSAGE }, 503);
      return c.json({ ok: true, item: { key, value: body.value, updated_at: Date.now() } });
    }

    if (method !== "GET") {
      return c.json({ ok: false, error: READONLY_MESSAGE }, 503);
    }
    return next();
  };
}
