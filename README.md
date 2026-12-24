MOM iOS 客户端公开更新仓库。

- 当前版本：0.11.0（内部构建号 127）
- 安装包：[MOM-0.11.0.ipa](https://github.com/daiyurong666/Momo/releases/download/v0.11.0/MOM-0.11.0.ipa)
- 飞书安装包：[MOM-0.11.0.ipa](https://my.feishu.cn/file/ClXpbg3IPoEUgMxJvcGcTsUr6sd)
- 实测报告：[MOM-0.11.0-实测报告.md](https://my.feishu.cn/file/PGQXb87N4oVXqQxNypfcym8761c)
- 源码包：[MOM 0.11.0 源码.zip](https://my.feishu.cn/file/PJPXbw20qowAG6xr1kncCBs06Oe)
- 实测 JSON：[MOM-0.11.0-实测报告.json](https://my.feishu.cn/file/INeGbwXxioZJHkxK2Pycpv3w6PU)
- qu.ax 镜像：[MOM-0.11.0.ipa.zip](https://qu.ax/x/0H7dA.zip)（Referer：https://qu.ax/0H7dA）
- Release：[v0.11.0](https://github.com/daiyurong666/Momo/releases/tag/v0.11.0)
- IPA SHA-256：`e726c2ff51cbc006f156f615e13199c0552be333b78f5052efe3e16b89304d14`
- 源码指纹：`01c01c5a13f39c220b58674b7f9a2c13480dbe4c51bd5ce04574b109c63656aa`

MOM 0.11.0 更新内容：
1. 媒体库翻牌三张卡改为独立原生弹簧浮动：每张卡各自随机振幅、响应与阻尼，由原生弹簧动画连续驱动上下浮动，三卡节奏互不同步，观感更自然顺滑。
2. 三张卡各自随机更换卡面，换成更柔和的纵向漂移与缩放交叉溶解过渡，代替原 3D 翻转，换面更轻盈优雅，并继续优先避开另外两张当前卡面。
3. 抽奖最终结果页的彩带、彩纸、星星与烟花移到放大卡片外侧全屏展示，不再被封面裁剪，围绕卡片四周绽放。
4. 庆祝特效配色升级为高饱和亮黄、玫红、电光青、亮橙、荧光绿与亮紫，全部从画面中心爆开，并取消原地呼吸明暗，改为持续向外扩散的放射光束与光环。
5. 金光揭晓阶段同步加入持续向外发散的柔光与光环，减少原地明暗造成的闪烁感；开启减弱动态效果时保留静态庆祝画面。

App 内“检查更新”读取仓库根的 `MOMUpdate.json`；同版本号时按 `build` → `source_hash` 判定内容更新。
