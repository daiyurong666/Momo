# 第五十七轮整改记录：原生库压缩打包（降低 APK 下载体积）

## 用户要求
- 安装包体积从约 13 MB 涨到 44 MB 后，选择方案一：保留 MPV/FFmpeg 播放内核，只压缩 APK 内原生库以降低下载体积。

## 原因与方案
- 第四十八轮接入 WeBox MPV/FFmpeg 双内核后，`libavcodec.so`、`libmpv.so`、`libavfilter.so`、`libavformat.so`、`libswscale.so` 等 10 个原生库随包进入 `arm64-v8a`；Android Gradle 默认 `useLegacyPackaging = false`，`.so` 在 APK 内以 Stored 方式未压缩存放，Release APK 变成 44.16 MiB。
- `app/build.gradle.kts` 的 `packaging.jniLibs` 增加 `useLegacyPackaging = true`：构建时把 `.so` 以 DEFLATE 压缩后写入 APK，安装时由系统解压到应用私有目录。
- 该改动只影响 APK 下载包体积；MPV/FFmpeg/ExoPlayer 播放能力与安装后的应用占用空间保持不变。

## 验证与边界
- 静态检查（宿主机）：重构建后检查 Release APK 内 `lib/arm64-v8a/*.so` 全部为 `ZIP_DEFLATED`，Release APK 体积从 46,309,675 字节降至约 21.9 MB（20.88 MiB）。
- 门禁：新增 `BH70`（`apk_native_legacy_packaging_round57`），同时校验 Gradle 配置、Release APK 原生库压缩方式与体积上限，并在 `run_gates.py --selftest` 增加正反夹具。
- 未做：真机首次安装解压耗时、安装后启动与 MPV/FFmpeg 播放回归——当前环境无 adb 设备与 `/dev/kvm`，以上为**真机未验收**。