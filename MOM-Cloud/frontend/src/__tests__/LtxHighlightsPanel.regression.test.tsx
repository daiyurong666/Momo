// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import LtxHighlightsPanel from "../LtxHighlightsPanel";
import type { LtxHighlightItem, LtxHighlightListResponse } from "../types";

function highlight(code: string): LtxHighlightItem {
  return {
    work_id: code,
    code,
    title: `${code} 标题`,
    title_ja: "",
    score: 9.1,
    release_date: "",
    duration_minutes: 0,
    maker: "",
    series: "",
    actresses: [],
    genres: [],
    tags: ["ltx"],
    owner: "LTX",
    cover_url: "",
    raw_cover_url: "",
    stills: [],
    raw_stills: [],
    detail_url: "https://example.com/detail",
    magnet: "",
    ed2k: "",
    resources: [],
    has_links: false,
    has_subtitles: false,
    links_checked_at: 0,
    link_error: "",
    updated_at: 1,
  };
}

function payload(code: string): LtxHighlightListResponse {
  return { ok: true, items: [highlight(code)], total: 1, synced_at: 1, owner: "LTX", tag: "ltx" };
}

function response(body: unknown): Response {
  return { ok: true, status: 200, json: async () => body } as Response;
}

function deferred<T>() {
  let resolve!: (value: T) => void;
  const promise = new Promise<T>((done) => { resolve = done; });
  return { promise, resolve };
}

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

describe("LTX 高分推荐异步归属", () => {
  it("切换登录态后，较旧请求不得覆盖新登录态已经显示的数据", async () => {
    const oldResponse = deferred<Response>();
    const newResponse = deferred<Response>();
    const oldRequest = deferred<void>();
    const newRequest = deferred<void>();
    const fetchMock = vi.fn((_input: RequestInfo | URL, init?: RequestInit) => {
      const authorization = new Headers(init?.headers).get("Authorization");
      if (authorization === "Bearer old-token") {
        oldRequest.resolve();
        return oldResponse.promise;
      }
      if (authorization === "Bearer new-token") {
        newRequest.resolve();
        return newResponse.promise;
      }
      throw new Error(`Unexpected authorization: ${authorization}`);
    });
    vi.stubGlobal("fetch", fetchMock);

    const view = render(<LtxHighlightsPanel token="old-token" />);
    await oldRequest.promise;
    view.rerender(<LtxHighlightsPanel token="new-token" />);
    await newRequest.promise;

    await act(async () => { newResponse.resolve(response(payload("NEW-001"))); });
    expect(await screen.findByText("NEW-001")).toBeTruthy();

    await act(async () => { oldResponse.resolve(response(payload("OLD-001"))); });
    await waitFor(() => {
      expect(screen.getByText("NEW-001")).toBeTruthy();
      expect(screen.queryByText("OLD-001")).toBeNull();
    });
  });

  it("旧同步动作完成后不得污染新登录态或卡住新页面按钮", async () => {
    const oldLoad = deferred<Response>();
    const newLoad = deferred<Response>();
    const oldSync = deferred<Response>();
    const oldLoadStarted = deferred<void>();
    const newLoadStarted = deferred<void>();
    const oldSyncStarted = deferred<void>();
    const fetchMock = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const path = String(input);
      const authorization = new Headers(init?.headers).get("Authorization");
      if (path === "/api/admin/ltx-highlights" && authorization === "Bearer old-token") {
        oldLoadStarted.resolve();
        return oldLoad.promise;
      }
      if (path === "/api/admin/ltx-highlights" && authorization === "Bearer new-token") {
        newLoadStarted.resolve();
        return newLoad.promise;
      }
      if (path === "/api/admin/ltx-highlights/sync" && authorization === "Bearer old-token") {
        oldSyncStarted.resolve();
        return oldSync.promise;
      }
      throw new Error(`Unexpected request: ${path} ${authorization}`);
    });
    vi.stubGlobal("fetch", fetchMock);

    const view = render(<LtxHighlightsPanel token="old-token" />);
    await oldLoadStarted.promise;
    await act(async () => { oldLoad.resolve(response(payload("OLD-001"))); });
    expect(await screen.findByText("OLD-001")).toBeTruthy();

    fireEvent.click(screen.getByRole("button", { name: "同步榜单" }));
    await oldSyncStarted.promise;
    view.rerender(<LtxHighlightsPanel token="new-token" />);
    await newLoadStarted.promise;
    await act(async () => { newLoad.resolve(response(payload("NEW-001"))); });
    expect(await screen.findByText("NEW-001")).toBeTruthy();

    await act(async () => {
      oldSync.resolve(response({
        ok: true,
        list_items: 1,
        details_fetched: 1,
        detail_errors: 0,
        links_fetched: 1,
        links_available: 1,
        link_errors: 0,
        saved: 1,
        synced_at: 1,
        auth_refreshed: false,
        first_error: "",
      }));
    });
    await waitFor(() => {
      const syncButton = screen.getByRole("button", { name: "同步榜单" }) as HTMLButtonElement;
      expect(syncButton.disabled).toBe(false);
      expect(screen.queryByText(/同步完成：榜单/)).toBeNull();
      expect(screen.getByText("NEW-001")).toBeTruthy();
      expect(screen.queryByText("OLD-001")).toBeNull();
    });
  });
});
