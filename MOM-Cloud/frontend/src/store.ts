import { create } from "zustand";
import { persist } from "zustand/middleware";
import type { Announcement, ConfigEntry, Health, SourceHealth } from "./types";

export type TabId = "overview" | "announcements" | "sources" | "jav" | "ltx" | "ltxHighlights" | "config";

type AppState = {
  tab: TabId;
  token: string;
  adminEmail: string;
  health: Health | null;
  announcements: Announcement[];
  sources: SourceHealth[];
  configs: ConfigEntry[];
  javCount: number;
  ltxCount: number;
  loading: boolean;
  error: string;
  setTab: (tab: TabId) => void;
  setToken: (token: string) => void;
  setAdminEmail: (email: string) => void;
  setHealth: (health: Health | null) => void;
  setAnnouncements: (items: Announcement[]) => void;
  setSources: (items: SourceHealth[]) => void;
  setConfigs: (items: ConfigEntry[]) => void;
  setJavCount: (count: number) => void;
  setLtxCount: (count: number) => void;
  setLoading: (loading: boolean) => void;
  setError: (error: string) => void;
};

export const useAppStore = create<AppState>()(
  persist(
    (set) => ({
      tab: "overview",
      token: "",
      adminEmail: "",
      health: null,
      announcements: [],
      sources: [],
      configs: [],
      javCount: 0,
      ltxCount: 0,
      loading: false,
      error: "",
      setTab: (tab) => set({ tab }),
      setToken: (token) => set({ token }),
      setAdminEmail: (adminEmail) => set({ adminEmail }),
      setHealth: (health) => set({ health }),
      setAnnouncements: (announcements) => set({ announcements }),
      setSources: (sources) => set({ sources }),
      setConfigs: (configs) => set({ configs }),
      setJavCount: (javCount) => set({ javCount }),
      setLtxCount: (ltxCount) => set({ ltxCount }),
      setLoading: (loading) => set({ loading }),
      setError: (error) => set({ error }),
    }),
    {
      name: "mom-cloud-ui-v3",
      partialize: (state) => ({ tab: state.tab, token: state.token, adminEmail: state.adminEmail }),
    },
  ),
);