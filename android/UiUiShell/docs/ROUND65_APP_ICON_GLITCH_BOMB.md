# 第六十五轮：启动图标替换为最新「故障炸弹」深/浅模式

日期：2026-12-31  
版本：0.4.4（build 8，同版本重建，未滚动版本）  
门禁：BH79（新增，正反夹具）

## 来源

- 取自会话「色彩渲染」（38463110618850562）最新一轮（2026-12-31 12:22–12:24）生成的故障炸弹双版本：
  - 浅色：`mom-icon-candidates/05_bomb_glitch_light.png`（1024×1024，冷调淡粉紫→淡青底，洋红/青色错位描边）。
  - 深色：`mom-icon-candidates/05_bomb_glitch_dark.png`（1024×1024，近黑深紫底，左上洋红光晕、右下青色光晕）。
- 主体未重绘、未裁切，仅按 Android 启动图标各密度等比缩放。

## 实现

- 浅色版本覆盖 `app/src/main/res/mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher.png`（48/72/96/144/192 px）。
- 深色版本写入 `app/src/main/res/mipmap-night-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher.png`（48/72/96/144/192 px，`-night` 资源限定符）。
- `AndroidManifest.xml` 保持 `android:icon="@mipmap/ic_launcher"` 与 `android:roundIcon="@mipmap/ic_launcher"` 不变；系统处于深色模式时由 Android 资源系统自动选用 `mipmap-night-*` 图标，浅色模式使用默认 `mipmap-*` 图标。
- 所有生成图均为 1024 源图 LANCZOS 等比缩放的不透明 RGBA PNG，无透明边、无拉伸。

## 资源哈希（写入 BH79 门禁锁定）

| 密度 | 浅色 SHA-256 | 深色 SHA-256 |
| --- | --- | --- |
| mdpi 48 | `f4a88dc06812d56ba0b8d230e5e5be3affe77ef5b580f089d877a1e4003f77b0` | `b970f3f0331e73ac24f85cba3678fe4ec9c09bcd405711f9eac1bec5fb0effd7` |
| hdpi 72 | `4402f47d66c83737190fe96eb7a99255ff41482958216dadee9530a38f38c5eb` | `ffe4c70de626288dc70c09d99449938ff4c2ad51f838aaf1b274b69371a1a160` |
| xhdpi 96 | `b8bd550e3d4325c23b16afbda9b3bfc9cfa458a2ec73bf90e18c662be60ca3ad` | `6b3b8fdfa9d52ed492c5b896d0702d9d32dacad1bb57fd1cb53f0cacea902f08` |
| xxhdpi 144 | `a91a94ddcac95e2d41e249a216b2cbc45b74ec78a0318385133fb5fa18ba7416` | `152a48ddb03c4770da3548d0a3f59714372ca76dcdd68a58dfd155ef9a4c5c9f` |
| xxxhdpi 192 | `04526e5471e7dcd6dde899b1f776061b32620f8d395385364c6d07f957a9d0b0` | `d5bf74bb277a63d2908730e7bde287608e08ee4b9c93de2fbe8062c19f1b1f77` |

## 真机未验收（显性标记）

- 已完成：资源生成、Manifest 引用核查、静态门禁（含 10 张图尺寸/哈希）、全量构建与 APK 打包验证。
- 未完成：真机/模拟器安装后桌面图标实际渲染、切换系统深浅模式时启动器是否即时刷新为 night 图标，仍需真机确认。
