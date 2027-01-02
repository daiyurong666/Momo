# LTX 全量内置目录与监控同步

## 数据来源与边界

- 公开 SSR：`https://ltxlib.dpdns.org/`、`/sitemap.xml`、`/movie/{code}`，全部通过 `__LTX_INIT__` JSON 解析。
- 全量抓取入库字段：`code / title / title_zh / actors / date / maker / cover / shot / url / score / size / link / linkType / genres / subtitle / added_at / pending`。
- **已知缺口**：公开 SSR 的 `link` 字段为空，`/api/items` 等加密接口需要 Turnstile 人机验证；因此内置目录不包含磁力 / ed2k 直链，不编造缺失字段。若历史版本/运行期已有直链，合并时自动保留。

## 工具用法

```bash
# 全量补齐缺失条目（断点续抓，写入 MOM/Resources/LTXCatalog.json）
python3 tools/ltx_sync/ltx_sync.py --full

# 增量同步（仅抓 sitemap 新增番号）
python3 tools/ltx_sync/ltx_sync.py --sync

# 常驻监控（每 300 秒检查一次，写回同一份目录）
python3 tools/ltx_sync/ltx_sync.py --watch --interval 300 --no-rotate --min-interval 0.4

# 查看当前目录统计
python3 tools/ltx_sync/ltx_sync.py --check
```

- `--full` 默认通过 mihomo `良心云` Selector 在低延迟节点间轮换（每批 25 页）以降低 429；可加 `--no-rotate --min-interval 0.4` 单出口限速。
- 本机守护启动/停止：`./tools/ltx_sync/run_monitor.sh start|stop|status`，日志在 `tools/ltx_sync/logs/monitor.log`。

## App 侧

- `LTXCatalogStore` 优先读取 `Bundle.main` 内 `LTXCatalog.json`，启动后每 5 分钟通过公开 sitemap 检查新增番号并抓详情页 SSR，合并写入 `Application Support/MOM/LTXCatalog-merged.json`，保留已有直链。
- `LTXService.catalog` 与详情直接走内置目录，不再将 Turnstile 过门作为浏览前置；只有本机存在历史过门凭证时才尝试在线补链。
- 构建脚本 `build_unsigned_ipa.sh` 会把 `Resources/LTXCatalog.json` 拷入 `.app` 根目录。

## 实测

```bash
./tools/ltx_catalog_sim/build_and_run.sh          # 同源编译 LTXModels + LTXCatalogCodec 校验解析/合并/分页/全量目录
python3 tools/ltx_catalog_sim/cover_probe.py      # 随机 50 条封面的真实网络加载校验
```