export type Announcement = {
  id: number;
  title: string;
  body: string;
  published: number;
  created_at: number;
  updated_at: number;
};

export type SourceStatus =
  | "usable"
  | "partial"
  | "gate_passed"
  | "restricted"
  | "miss"
  | "failed"
  | "untested";

export const SOURCE_STATUS_LABELS: Record<SourceStatus, string> = {
  usable: "可用",
  partial: "部分可用",
  gate_passed: "自动过门可用",
  restricted: "受限",
  miss: "样本未命中",
  failed: "失效",
  untested: "未测",
};

export const SOURCE_STATUSES = Object.keys(SOURCE_STATUS_LABELS) as SourceStatus[];

export type ProbeResult = "untested" | "ok" | "blocked" | "error" | "skipped";

export const PROBE_RESULT_LABELS: Record<ProbeResult, string> = {
  untested: "未探测",
  ok: "探测正常",
  blocked: "需浏览器过门",
  error: "探测失败",
  skipped: "已跳过",
};

export type SourceHealth = {
  source_id: string;
  name: string;
  status: SourceStatus;
  detail: string;
  latency_ms: number | null;
  checked_at: number;
  updated_at: number;
  check_url?: string;
  enabled: number;
  category: string;
  kind: string;
  weight: number;
  probe_result: ProbeResult;
  probe_http_status: number | null;
  probe_error: string;
  last_probed_at: number | null;
  auto_gate?: boolean;
  gate_passed?: boolean;
  gate_mode?: "auto_browser" | "off";
};

export type ConfigEntry = {
  key: string;
  value: string;
  updated_at: number;
};

export type Health = {
  ok: boolean;
  service: string;
  version?: string;
  time: number;
};

export type JavPlaybackSource = {
  source_id: string;
  provider?: string;
  url?: string;
  play_url?: string;
  quality?: string;
  headers?: Record<string, string>;
  streams?: { url: string; quality: string; resolution?: string; bandwidth?: number | null }[];
  [key: string]: unknown;
};

export type JavWorkSource = {
  source_id: string;
  title: string;
  cover_url: string;
  release_date: string;
  play_url?: string;
  playback?: Record<string, unknown> | null;
  updated_at: number;
};

export type JavReview = {
  id: string;
  author: string;
  rating: number | null;
  likes: number;
  content: string;
  date: string;
};

export type JavWork = {
  code: string;
  title: string;
  actresses: string[];
  genres: string[];
  studio: string;
  release_date: string;
  cover_url: string;
  stills: string[];
  reviews?: JavReview[];
  review_count?: number;
  source_id: string;
  primary_source?: string;
  sources?: JavWorkSource[];
  playback?: JavPlaybackSource[];
  payload: unknown;
  expires_at: number | null;
  created_at: number;
  updated_at: number;
};

export type JavStats = {
  works: number;
  actresses: number;
  last_updated: number | null;
};

export type JavSourceError = {
  code: string;
  source_id: string;
  error: string;
};

export type JavFetchResponse = {
  requested: number;
  fetched: number;
  source_hits?: number;
  failed: { code: string; error: string }[];
  source_errors?: JavSourceError[];
  items: JavWork[];
};

export type JavQueueStats = {
  pending: number;
  done: number;
  failed: number;
  total: number;
};

export type JavQueueItem = {
  code: string;
  status: "pending" | "done" | "failed" | string;
  attempts: number;
  last_error: string;
  source_id: string;
  cover_url: string;
  created_at: number;
  updated_at: number;
  synced_at: number | null;
};

export type JavQueueResponse = {
  stats: JavQueueStats;
  items: JavQueueItem[];
};

export type JavQueueProcessResponse = {
  processed: number;
  succeeded: number;
  failed: number;
  items: { code: string; ok: boolean; source_id: string; cover_url: string; error: string }[];
  stats: JavQueueStats;
};

export type LtxItem = {
  item_id: string;
  code: string;
  title: string;
  category: string;
  actresses: string[];
  tags: string[];
  cover_url: string;
  detail_url: string;
  magnet: string;
  ed2k: string;
  published_at: number | null;
  active: number;
  payload: unknown;
  created_at: number;
  updated_at: number;
};

export type LtxClaimQuota = {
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

export type LtxItemResponse = {
  item: LtxItem;
  fetched: boolean;
  stale?: boolean;
  fetch_error?: string;
  link_claim_error?: string;
  link_quota?: LtxClaimQuota;
};

export type LtxRun = {
  id: number;
  started_at: number;
  finished_at: number;
  mode: string;
  total: number;
  upserted: number;
  deactivated: number;
  message: string;
};

export type LtxStats = {
  items: number;
  active_items: number;
  links_ready_items?: number;
  last_updated: number | null;
  catalog_codes: number;
  catalog_synced_at: number | null;
  catalog_snapshot?: string;
  sync_in_progress?: boolean;
  sync_offset?: number;
  sync_total?: number;
  gate_configured?: boolean;
  link_quota?: LtxClaimQuota | null;
  categories: { category: string; count: number }[];
  last_run: LtxRun | null;
};

export type LtxCode = {
  code: string;
  cached: boolean;
};

export type LtxCodesResponse = {
  total_codes: number;
  matched: number;
  synced_at: number | null;
  limit: number;
  offset: number;
  items: LtxCode[];
};

export type LtxGatedSyncResponse = {
  ok: boolean;
  complete: boolean;
  total: number;
  offset: number;
  pages: number;
  upserted: number;
  deactivated: number;
  active_items: number;
  snapshot: string;
  message: string;
};

export type LtxHeadRefreshResponse = {
  ok: boolean;
  total: number;
  remote_total: number;
  snapshot: string;
  fetched_items: number;
  upserted: number;
};

export type LtxSyncResponse = {
  run: LtxRun | null;
  sitemap_codes: number;
  homepage_items: number;
  details_fetched: number;
  upserted: number;
  catalog_total: number;
  active_items: number;
  sitemap_ok: boolean;
  homepage_ok: boolean;
};
export type LtxHighlightResource = {
  link: string;
  type: string;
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

export type LtxHighlightListResponse = {
  ok: boolean;
  items: LtxHighlightItem[];
  total: number;
  synced_at: number;
  links_ready?: number;
  stale?: boolean;
  source?: string;
  source_url?: string;
  owner?: string;
  tag?: string;
  error?: string;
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
  error?: string;
};
