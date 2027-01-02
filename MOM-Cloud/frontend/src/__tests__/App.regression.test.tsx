// @vitest-environment jsdom
import { cleanup, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import App from "../App";
import { useAppStore } from "../store";

function response(body: unknown, status = 200): Response {
  return {
    ok: status >= 200 && status < 300,
    status,
    json: async () => body,
  } as Response;
}

const ltxItem = {
  item_id: "ltx-regression-1",
  code: "LTX-001",
  title: "保留的 LTX 条目",
  category: "测试",
  actresses: [],
  tags: [],
  cover_url: "",
  detail_url: "",
  magnet: "",
  ed2k: "",
  published_at: null,
  active: 1,
  payload: {},
  created_at: 1,
  updated_at: 1,
};

function installFetchMock(options: { zeroStats?: boolean; failLtxStats?: boolean } = {}) {
  const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
    const path = String(input);
    if (path === "/api/health") return response({ ok: true, service: "MOM-Cloud", version: "test", time: 1 });
    if (path === "/api/sources") return response({ items: [] });
    if (path === "/api/config") return response({ items: {} });
    if (path === "/api/announcements") return response({ items: [] });
    if (path === "/api/jav/stats") {
      if (options.failLtxStats) return response({ error: "JAV_STATS_UNAVAILABLE" }, 503);
      return response({ works: options.zeroStats ? 0 : 7 });
    }
    if (path === "/api/ltx/stats") {
      if (options.failLtxStats) return response({ error: "LTX_STATS_UNAVAILABLE" }, 503);
      return response({
        items: options.zeroStats ? 0 : 9,
        active_items: options.zeroStats ? 0 : 9,
        last_updated: 1,
        catalog_codes: 0,
        catalog_synced_at: null,
        categories: [],
        last_run: null,
      });
    }
    if (path.startsWith("/api/ltx/items")) return response({ items: [ltxItem], total: 1 });
    throw new Error(`Unexpected request: ${path}`);
  });
  vi.stubGlobal("fetch", fetchMock);
  return fetchMock;
}

beforeEach(() => {
  window.localStorage.clear();
  useAppStore.setState({
    tab: "overview",
    token: "",
    adminEmail: "",
    health: null,
    announcements: [],
    sources: [],
    configs: [],
    javCount: 7,
    ltxCount: 9,
    loading: false,
    error: "",
  });
});

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

describe("Cloud 概览刷新回归", () => {
  it("辅助统计失败时保留上次成功计数，不把读取失败显示成零", async () => {
    installFetchMock({ failLtxStats: true });
    render(<App />);

    await screen.findAllByText("JAV_STATS_UNAVAILABLE");
    const javCard = screen.getByRole("button", { name: /JAV 已缓存作品/ });
    const ltxCard = screen.getByRole("button", { name: /^LTX 条目/ });
    expect(within(javCard).getByText("7")).toBeTruthy();
    expect(within(ltxCard).getByText("9")).toBeTruthy();
  });

  it("统计成功返回零时仍接受真实的零值", async () => {
    installFetchMock({ zeroStats: true });
    render(<App />);

    const javCard = await screen.findByRole("button", { name: /JAV 已缓存作品/ });
    const ltxCard = screen.getByRole("button", { name: /^LTX 条目/ });
    await waitFor(() => {
      expect(within(javCard).getByText("0")).toBeTruthy();
      expect(within(ltxCard).getByText("0")).toBeTruthy();
    });
  });

  it("LTX 辅助统计失败不丢弃已成功读取的目录列表", async () => {
    useAppStore.setState({ tab: "ltx" });
    installFetchMock({ failLtxStats: true });
    render(<App />);

    expect(await screen.findByText("保留的 LTX 条目")).toBeTruthy();
  });
});
