/**
 * 应急 SQL 镜像：Cloudflare D1 当日行读取额度耗尽时，用 Durable Object 内置 SQLite
 * 承接现有 D1Database 的 prepare/bind/all/first/run/batch 语义，数据由 `wrangler d1 export`
 * 的完整 dump 一次性导入，保证后台与 App 在 D1 额度恢复前仍可读写。
 *
 * 启用方式：wrangler.toml 设置 SQL_MIRROR = "1" 且绑定 SQLDB；恢复 D1 后把 SQL_MIRROR 改回 "0"。
 */

type SqlRunResult = {
  rows: Record<string, unknown>[];
  changes: number;
  rowsRead: number;
  rowsWritten: number;
};

type QueryPayload = { sql: string; params?: unknown[] };

function normalizeValue(value: unknown): unknown {
  if (typeof value === "bigint") return Number(value);
  if (value instanceof Uint8Array) return Array.from(value);
  return value;
}

function normalizeRow(row: Record<string, unknown>): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  for (const [key, value] of Object.entries(row)) out[key] = normalizeValue(value);
  return out;
}

function normalizeParam(value: unknown): unknown {
  if (typeof value === "boolean") return value ? 1 : 0;
  if (value === undefined) return null;
  if (typeof value === "bigint") return Number(value);
  return value;
}

export class SqliteDatabase {
  private readonly sql: SqlStorage;

  constructor(private readonly state: DurableObjectState, _env: unknown) {
    this.sql = state.storage.sql;
  }

  private runOne(sql: string, params: unknown[] = []): SqlRunResult {
    const cursor = params.length > 0 ? this.sql.exec(sql, ...params.map(normalizeParam)) : this.sql.exec(sql);
    const rows = [...cursor].map((row) => normalizeRow(row as Record<string, unknown>));
    let changes = Number((cursor as unknown as { rowsWritten?: number }).rowsWritten ?? 0);
    let rowsRead = Number((cursor as unknown as { rowsRead?: number }).rowsRead ?? 0);
    if (rows.length === 0) {
      try {
        const info = [...this.sql.exec("SELECT changes() AS c, changes() AS c2")][0] as Record<string, unknown> | undefined;
        const c = Number(info?.c ?? 0);
        if (Number.isFinite(c)) changes = Math.max(changes, c);
      } catch {
        // 忽略统计查询失败，返回已有 changes。
      }
    }
    if (!Number.isFinite(rowsRead)) rowsRead = 0;
    if (!Number.isFinite(changes)) changes = 0;
    return { rows, changes, rowsRead, rowsWritten: changes };
  }

  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);
    try {
      if (url.pathname === "/query") {
        const payload = (await request.json()) as QueryPayload;
        const result = this.runOne(String(payload.sql ?? ""), Array.isArray(payload.params) ? payload.params : []);
        return Response.json(result);
      }
      if (url.pathname === "/batch") {
        const payload = (await request.json()) as { items?: QueryPayload[] };
        const items = Array.isArray(payload.items) ? payload.items : [];
        const results: SqlRunResult[] = [];
        for (const item of items) results.push(this.runOne(String(item.sql ?? ""), Array.isArray(item.params) ? item.params : []));
        return Response.json({ results });
      }
      if (url.pathname === "/import") {
        const payload = (await request.json()) as { statements?: string[] };
        const statements = Array.isArray(payload.statements) ? payload.statements : [];
        let executed = 0;
        for (const statement of statements) {
          const text = String(statement ?? "").trim();
          if (!text) continue;
          this.sql.exec(text);
          executed += 1;
        }
        return Response.json({ ok: true, executed });
      }
      if (url.pathname === "/reset") {
        const tables = [...this.sql.exec("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE '_cf_%'")]
          .map((row) => String((row as Record<string, unknown>).name ?? ""))
          .filter(Boolean);
        this.sql.exec("PRAGMA defer_foreign_keys = TRUE");
        for (const table of tables) {
          this.sql.exec(`DROP TABLE IF EXISTS "${table.replace(/"/g, '""')}"`);
        }
        return Response.json({ ok: true, dropped: tables.length });
      }
      return Response.json({ ok: false, error: "NOT_FOUND" }, { status: 404 });
    } catch (error) {
      return Response.json({ ok: false, error: error instanceof Error ? error.message : String(error) }, { status: 500 });
    }
  }
}

async function callStub<T>(stub: DurableObjectStub, path: string, body: unknown): Promise<T> {
  const response = await stub.fetch(`https://sql-mirror${path}`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(body),
  });
  const text = await response.text();
  if (!response.ok) throw new Error(text.slice(0, 240) || `SQL_MIRROR_HTTP_${response.status}`);
  return JSON.parse(text) as T;
}

class MirrorStatement {
  constructor(
    private readonly stub: DurableObjectStub,
    private readonly sql: string,
    private readonly params: unknown[] = [],
  ) {}

  bind(...params: unknown[]): MirrorStatement {
    return new MirrorStatement(this.stub, this.sql, params);
  }

  async all<T = Record<string, unknown>>(): Promise<{ results: T[]; success: boolean; meta: Record<string, unknown> }> {
    const result = await callStub<SqlRunResult>(this.stub, "/query", { sql: this.sql, params: this.params });
    return {
      results: result.rows as T[],
      success: true,
      meta: { changes: result.changes, rows_read: result.rowsRead, rows_written: result.rowsWritten, duration: 0 },
    };
  }

  async first<T = Record<string, unknown>>(columnName?: string): Promise<T | null> {
    const result = await this.all<Record<string, unknown>>();
    const row = result.results[0] ?? null;
    if (!row) return null;
    if (typeof columnName === "string") return (row[columnName] as T) ?? null;
    return row as T;
  }

  async run(): Promise<{ results: unknown[]; success: boolean; meta: Record<string, unknown> }> {
    const result = await callStub<SqlRunResult>(this.stub, "/query", { sql: this.sql, params: this.params });
    return {
      results: result.rows,
      success: true,
      meta: { changes: result.changes, rows_read: result.rowsRead, rows_written: result.rowsWritten, duration: 0 },
    };
  }

  async raw<T = unknown[]>(options?: { columnNames?: boolean }): Promise<T[]> {
    const result = await this.all<Record<string, unknown>>();
    if (options?.columnNames) {
      const keys = result.results[0] ? Object.keys(result.results[0]) : [];
      return [keys, ...result.results.map((row) => keys.map((key) => row[key]))] as T[];
    }
    return result.results.map((row) => Object.values(row)) as T[];
  }

  toStatement(): { sql: string; params: unknown[] } {
    return { sql: this.sql, params: this.params };
  }
}

export class SqlMirrorDatabase {
  constructor(private readonly stub: DurableObjectStub) {}

  prepare(sql: string): MirrorStatement {
    return new MirrorStatement(this.stub, sql, []);
  }

  async batch<T = unknown>(statements: MirrorStatement[]): Promise<Array<{ results: T[]; success: boolean; meta: Record<string, unknown> }>> {
    const items = statements.map((statement) => statement.toStatement());
    const payload = await callStub<{ results: SqlRunResult[] }>(this.stub, "/batch", { items });
    return (payload.results ?? []).map((result) => ({
      results: result.rows as T[],
      success: true,
      meta: { changes: result.changes, rows_read: result.rowsRead, rows_written: result.rowsWritten, duration: 0 },
    }));
  }

  async exec(sql: string): Promise<{ count: number; duration: number }> {
    const result = await callStub<{ executed?: number }>(this.stub, "/import", { statements: [sql] });
    return { count: result.executed ?? 0, duration: 0 };
  }
}

export function sqlMirrorStub(env: { SQLDB?: DurableObjectNamespace }): DurableObjectStub | null {
  if (!env.SQLDB) return null;
  return env.SQLDB.get(env.SQLDB.idFromName("main"));
}

export function createSqlMirrorDB(env: { SQLDB?: DurableObjectNamespace }): SqlMirrorDatabase | null {
  const stub = sqlMirrorStub(env);
  return stub ? new SqlMirrorDatabase(stub) : null;
}
