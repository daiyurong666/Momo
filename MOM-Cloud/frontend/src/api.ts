import type {
  Announcement,
  ConfigEntry,
  Health,
  JavFetchResponse,
  JavQueueProcessResponse,
  JavQueueResponse,
  JavQueueStats,
  JavStats,
  JavWork,
  LtxCodesResponse,
  LtxGatedSyncResponse,
  LtxHeadRefreshResponse,
  LtxHighlightItem,
  LtxHighlightListResponse,
  LtxHighlightSyncResult,
  LtxItem,
  LtxItemResponse,
  LtxRun,
  LtxStats,
  LtxSyncResponse,
  SourceHealth,
  SourceStatus,
} from "./types";

export class ApiError extends Error {
  status: number;
  constructor(message: string, status: number) {
    super(message);
    this.name = "ApiError";
    this.status = status;
  }
}

type RequestOptions = Omit<RequestInit, "headers"> & {
  headers?: HeadersInit;
  token?: string;
};

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function buildQuery(params: Record<string, string | number | undefined | null>): string {
  const search = new URLSearchParams();
  for (const [key, value] of Object.entries(params)) {
    if (value === undefined || value === null || value === "") continue;
    search.set(key, String(value));
  }
  const text = search.toString();
  return text ? `?${text}` : "";
}

async function request<T>(path: string, options: RequestOptions = {}): Promise<T> {
  const { token, headers: inputHeaders, ...init } = options;
  const headers = new Headers(inputHeaders);
  if (token) headers.set("Authorization", `Bearer ${token}`);
  if (init.body !== undefined && !headers.has("Content-Type")) {
    headers.set("Content-Type", "application/json");
  }
  let response: Response;
  try {
    response = await fetch(path, { ...init, headers });
  } catch {
    throw new ApiError("无法连接云端服务，请检查网络或服务地址。", 0);
  }
  let payload: unknown = null;
  try {
    payload = await response.json();
  } catch {
    payload = null;
  }
  if (!response.ok) {
    const message = isRecord(payload) && typeof payload.error === "string"
      ? payload.error
      : `请求失败（HTTP ${response.status}）`;
    throw new ApiError(message, response.status);
  }
  return payload as T;
}

export type AnnouncementInput = {
  title: string;
  body: string;
  published: boolean;
};

export type SourceInput = {
  name: string;
  status: SourceStatus;
  detail: string;
  latency_ms: number | null;
  check_url: string;
  enabled: boolean;
  category: string;
  kind: string;
  weight: number;
};

export type JavWorkInput = {
  code: string;
  title?: string;
  actresses?: string[];
  genres?: string[];
  studio?: string;
  release_date?: string;
  cover_url?: string;
  stills?: string[];
  source_id?: string;
  payload?: unknown;
  ttl_seconds?: number;
};

export type LtxItemInput = {
  item_id: string;
  code?: string;
  title: string;
  category?: string;
  actresses?: string[];
  tags?: string[];
  cover_url?: string;
  detail_url?: string;
  magnet?: string;
  ed2k?: string;
  published_at?: number | string | null;
  active?: boolean;
  payload?: unknown;
};

export type LtxBulkInput = {
  items: LtxItemInput[];
  replace?: boolean;
  message?: string;
};

export const api = {
  health(): Promise<Health> {
    return request<Health>("/api/health");
  },

  login(email: string, password: string): Promise<{ ok: boolean; token: string; email: string; expires_at: number }> {
    return request<{ ok: boolean; token: string; email: string; expires_at: number }>("/api/admin/auth/login", {
      method: "POST",
      body: JSON.stringify({ email, password }),
    });
  },

  async announcements(): Promise<Announcement[]> {
    const result = await request<{ items: Announcement[] }>("/api/announcements");
    return result.items;
  },

  async sources(): Promise<SourceHealth[]> {
    const result = await request<{ items: SourceHealth[] }>("/api/sources");
    return result.items;
  },

  async adminSources(token: string): Promise<SourceHealth[]> {
    const result = await request<{ items: SourceHealth[] }>("/api/admin/sources", { token });
    return result.items;
  },

  async config(): Promise<ConfigEntry[]> {
    const result = await request<{ items: Record<string, string> }>("/api/config");
    const timestamp = Date.now();
    return Object.entries(result.items)
      .sort(([a], [b]) => a.localeCompare(b))
      .map(([key, value]) => ({ key, value, updated_at: timestamp }));
  },

  async adminAnnouncements(token: string): Promise<Announcement[]> {
    const result = await request<{ items: Announcement[] }>("/api/admin/announcements", { token });
    return result.items;
  },

  saveAnnouncement(token: string, input: AnnouncementInput, id?: number): Promise<Announcement> {
    const path = id ? `/api/admin/announcements/${id}` : "/api/admin/announcements";
    const method = id ? "PUT" : "POST";
    return request<{ item: Announcement }>(path, {
      method,
      token,
      body: JSON.stringify(input),
    }).then((result) => result.item);
  },

  deleteAnnouncement(token: string, id: number): Promise<void> {
    return request<{ ok: boolean }>(`/api/admin/announcements/${id}`, {
      method: "DELETE",
      token,
    }).then(() => undefined);
  },

  saveSource(token: string, sourceId: string, input: SourceInput): Promise<SourceHealth> {
    return request<{ item: SourceHealth }>(`/api/admin/sources/${encodeURIComponent(sourceId)}`, {
      method: "PUT",
      token,
      body: JSON.stringify(input),
    }).then((result) => result.item);
  },

  deleteSource(token: string, sourceId: string): Promise<void> {
    return request<{ ok: boolean }>(`/api/admin/sources/${encodeURIComponent(sourceId)}`, {
      method: "DELETE",
      token,
    }).then(() => undefined);
  },

  probeSource(token: string, sourceId: string): Promise<SourceHealth> {
    return request<{ item: SourceHealth }>(`/api/admin/sources/${encodeURIComponent(sourceId)}/probe`, {
      method: "POST",
      token,
    }).then((result) => result.item);
  },

  probeAllSources(token: string): Promise<{ probed: number; items: SourceHealth[] }> {
    return request<{ probed: number; items: SourceHealth[] }>("/api/admin/sources/probe", {
      method: "POST",
      token,
    });
  },

  seedSourceUrls(token: string, overwrite = false): Promise<{ updated: number; skipped: number; total: number; items: SourceHealth[] }> {
    return request<{ updated: number; skipped: number; total: number; items: SourceHealth[] }>("/api/admin/sources/seed-urls", {
      method: "POST",
      token,
      body: JSON.stringify({ overwrite }),
    });
  },

  saveConfig(token: string, key: string, value: string): Promise<ConfigEntry> {
    return request<{ item: ConfigEntry }>(`/api/admin/config/${encodeURIComponent(key)}`, {
      method: "PUT",
      token,
      body: JSON.stringify({ value }),
    }).then((result) => result.item);
  },

  deleteConfig(token: string, key: string): Promise<void> {
    return request<{ ok: boolean }>(`/api/admin/config/${encodeURIComponent(key)}`, {
      method: "DELETE",
      token,
    }).then(() => undefined);
  },

  javStats(): Promise<JavStats> {
    return request<JavStats>("/api/jav/stats");
  },

  javWorks(params: { q?: string; actress?: string; genre?: string; limit?: number; offset?: number } = {}): Promise<{ items: JavWork[]; total: number }> {
    return request<{ items: JavWork[]; total: number }>(`/api/jav/works${buildQuery(params)}`);
  },

  saveJavWorksBulk(token: string, items: JavWorkInput[]): Promise<{ saved: number; codes: string[] }> {
    return request<{ saved: number; codes: string[] }>("/api/admin/jav/works/bulk", {
      method: "POST",
      token,
      body: JSON.stringify({ items }),
    });
  },

  fetchJav(token: string, codes: string[], sources?: string[]): Promise<JavFetchResponse> {
    const payload: { codes: string[]; sources?: string[] } = { codes };
    if (sources && sources.length > 0) payload.sources = sources;
    return request<JavFetchResponse>("/api/admin/jav/fetch", {
      method: "POST",
      token,
      body: JSON.stringify(payload),
    });
  },

  deleteJavWork(token: string, code: string): Promise<void> {
    return request<{ ok: boolean }>(`/api/admin/jav/works/${encodeURIComponent(code)}`, {
      method: "DELETE",
      token,
    }).then(() => undefined);
  },

  javQueue(token: string, limit = 50, status?: string): Promise<JavQueueResponse> {
    return request<JavQueueResponse>(`/api/admin/jav/queue${buildQuery({ limit, status })}`, { token });
  },

  enqueueJavQueue(
    token: string,
    input: { codes?: string[]; code?: string; from_ltx?: boolean; limit?: number },
  ): Promise<{ queued: number; codes: string[]; stats: JavQueueStats }> {
    return request<{ queued: number; codes: string[]; stats: JavQueueStats }>("/api/admin/jav/queue", {
      method: "POST",
      token,
      body: JSON.stringify(input),
    });
  },

  processJavQueue(token: string, limit = 5): Promise<JavQueueProcessResponse> {
    return request<JavQueueProcessResponse>("/api/admin/jav/queue/process", {
      method: "POST",
      token,
      body: JSON.stringify({ limit }),
    });
  },

  retryJavQueue(token: string): Promise<{ retried: number; stats: JavQueueStats }> {
    return request<{ retried: number; stats: JavQueueStats }>("/api/admin/jav/queue/retry-failed", {
      method: "POST",
      token,
      body: JSON.stringify({}),
    });
  },

  deleteJavQueueItem(token: string, code: string): Promise<void> {
    return request<{ ok: boolean }>(`/api/admin/jav/queue/${encodeURIComponent(code)}`, {
      method: "DELETE",
      token,
    }).then(() => undefined);
  },

  ltxStats(): Promise<LtxStats> {
    return request<LtxStats>("/api/ltx/stats");
  },

  ltxItems(params: { q?: string; category?: string; actress?: string; since?: number; limit?: number; offset?: number } = {}): Promise<{ items: LtxItem[]; total: number }> {
    return request<{ items: LtxItem[]; total: number }>(`/api/ltx/items${buildQuery(params)}`);
  },

  ltxItem(itemId: string, refresh = false): Promise<LtxItemResponse> {
    return request<LtxItemResponse>(`/api/ltx/items/${encodeURIComponent(itemId)}${refresh ? "?refresh=1" : ""}`);
  },

  ltxCodes(params: { q?: string; limit?: number; offset?: number } = {}): Promise<LtxCodesResponse> {
    return request<LtxCodesResponse>(`/api/ltx/codes${buildQuery(params)}`);
  },

  saveLtxItems(token: string, input: LtxBulkInput): Promise<{ saved: number; deactivated: number; run: LtxRun | null }> {
    return request<{ saved: number; deactivated: number; run: LtxRun | null }>("/api/admin/ltx/items/bulk", {
      method: "POST",
      token,
      body: JSON.stringify(input),
    });
  },

  syncLtxPublic(token: string, options: { fetch_details?: boolean; max_details?: number } = {}): Promise<LtxSyncResponse> {
    return request<LtxSyncResponse>("/api/admin/ltx/sync", {
      method: "POST",
      token,
      body: JSON.stringify(options),
    });
  },

  refreshLtxHead(token: string): Promise<LtxHeadRefreshResponse> {
    return request<LtxHeadRefreshResponse>("/api/admin/ltx/refresh-head", {
      method: "POST",
      token,
    });
  },

  syncLtxGated(token: string, options: { max_pages?: number; restart?: boolean } = {}): Promise<LtxGatedSyncResponse> {
    return request<LtxGatedSyncResponse>("/api/admin/ltx/sync-gated", {
      method: "POST",
      token,
      body: JSON.stringify(options),
    });
  },

  deleteLtxItem(token: string, itemId: string): Promise<void> {
    return request<{ ok: boolean }>(`/api/admin/ltx/items/${encodeURIComponent(itemId)}`, {
      method: "DELETE",
      token,
    }).then(() => undefined);
  },

  ltxHighlights(params: { limit?: number; offset?: number } = {}): Promise<LtxHighlightListResponse> {
    return request<LtxHighlightListResponse>(`/api/ltx/highlights${buildQuery(params)}`);
  },

  adminLtxHighlights(token: string): Promise<LtxHighlightListResponse> {
    return request<LtxHighlightListResponse>("/api/admin/ltx-highlights", { token });
  },

  syncLtxHighlights(token: string, options: { pages?: number; details?: number; link_limit?: number; force_links?: boolean; force_details?: boolean } = {}): Promise<LtxHighlightSyncResult> {
    return request<LtxHighlightSyncResult>("/api/admin/ltx-highlights/sync", {
      method: "POST",
      token,
      body: JSON.stringify(options),
    });
  },

  refreshLtxHighlightLinks(token: string, workId: string): Promise<{ ok: boolean; item: LtxHighlightItem | null; error: string; refreshed: boolean }> {
    return request<{ ok: boolean; item: LtxHighlightItem | null; error: string; refreshed: boolean }>(`/api/admin/ltx-highlights/${encodeURIComponent(workId)}/links`, {
      method: "POST",
      token,
    });
  },

  async ltxRuns(token: string, limit = 10): Promise<LtxRun[]> {
    const result = await request<{ items: LtxRun[] }>(`/api/admin/ltx/runs${buildQuery({ limit })}`, { token });
    return result.items;
  },
};