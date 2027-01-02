// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "MOM",
    platforms: [
        .iOS(.v15),
    ],
    products: [
        .library(name: "MOM", targets: ["MOM"]),
    ],
    dependencies: [
        .package(path: "Vendor/SwiftSoup"),
    ],
    targets: [
        // C 安全核心：反调试/环境探测、字符串解密、内置锚点证书校验（控制流平坦化）
        .target(
            name: "MOMSecureCore",
            path: "Sources/MOMSecureCore",
            publicHeadersPath: "include",
            cSettings: [.unsafeFlags(["-O3", "-fvisibility=hidden"])],
            linkerSettings: [.linkedFramework("Security"), .linkedLibrary("z")]
        ),
        // 安全运行时：资源保险库、配置解密、完整性校验与运行环境对抗
        .target(
            name: "MOMSecurity",
            dependencies: ["MOMSecureCore"],
            path: "Sources/MOMSecurity",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // MOM-Cloud：云端只读客户端与本地开关（默认关闭，关闭时走原项目本机代码）
        .target(
            name: "MOMCloud",
            dependencies: ["MOMSecurity"],
            path: "Sources/MOMCloud",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // 设计系统：令牌、材质、外观，独立编译，公共 API 对外
        .target(
            name: "MOMDesign",
            path: "Sources/MOMDesign",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // 公共播放器：字幕、在线字幕、播放信息、网速、手势与失败恢复。
        // 只依赖设计系统；One / 黄果 / 订阅等模块各自调用，不反向依赖业务模块。
        .target(
            name: "MOMPlayer",
            dependencies: ["MOMDesign"],
            path: "Sources/MOMPlayer",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // GoSpeed：全局统一本机下载引擎（Gopeed 内核：HTTP Range 4 路并发 + HLS 分片合并 + 自定义请求头/代理），
        // 无 UI 依赖，所有模块的用户下载统一调用这里，成片默认保存到 Documents/Downloads。
        .target(
            name: "MOMGoSpeed",
            dependencies: [],
            path: "Sources/MOMGoSpeed",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // 快闪：自成一个模块，只依赖设计系统，对外仅暴露 FlashSection / FlashChrome
        .target(
            name: "MOMFlash",
            dependencies: ["MOMCloud", "MOMDesign", "MOMGoSpeed", "MOMJav", "MOMLTX"],
            path: "Sources/MOMFlash",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // One：第三方内容客户端移植，只依赖设计系统和公共播放器
        .target(
            name: "MOMOne",
            dependencies: ["MOMSecurity", "MOMCloud", "MOMDesign", "MOMPlayer", "MOMGoSpeed"],
            path: "Sources/MOMOne",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // 黄果：5.1 黄果短剧完整客户端移植，只依赖设计系统和公共播放器
        .target(
            name: "MOMHuangguo",
            dependencies: ["MOMSecurity", "MOMCloud", "MOMDesign", "MOMPlayer"],
            path: "Sources/MOMHuangguo",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // 过门能力：Cloudflare 挑战识别、浏览器通道、Turnstile 自动点击、
        // 统一真实 Safari UA / 干净 WebKit 指纹 / 12h 凭据复用，独立于具体站点。
        .target(
            name: "MOMGate",
            dependencies: ["MOMDesign"],
            path: "Sources/MOMGate",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // JAV：JavDay / JavRanking（播放来源 JavPlayPro）独立模块。
        .target(
            name: "MOMJav",
            dependencies: [
                "MOMSecurity",
                "MOMCloud",
                "MOMDesign",
                "MOMPlayer",
                "MOMGate",
                "MOMPikPak",
                "MOMPeach",
                "MOMBuyGua",
                .product(name: "SwiftSoup", package: "SwiftSoup"),
            ],
            path: "Sources/MOMJav",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // 买瓜：5.1 PeachBuyGua 独立移植模块（列表/搜索/详情/图片/点播/下载），
        // 只依赖设计系统与公共播放器，不反向依赖 App 或其他业务模块。
        .target(
            name: "MOMBuyGua",
            dependencies: ["MOMSecurity", "MOMCloud", "MOMDesign", "MOMPlayer", "MOMGoSpeed"],
            path: "Sources/MOMBuyGua",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // hub：独立 JSON 订阅运行时（只接收 JSON 订阅包，其他格式由后续独立模块承接）
        .target(
            name: "MOMHub",
            dependencies: [
                "MOMSecurity",
                "MOMCloud",
                "MOMDesign",
                "MOMPlayer",
                "MOMGate",
                .product(name: "SwiftSoup", package: "SwiftSoup"),
            ],
            path: "Sources/MOMHub",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // BOX：WeBox 0.2.4 独立订阅模块（WeBox 来源合集 / WeBox.define JS / WBXJS1 加密脚本）
        .target(
            name: "MOMBox",
            dependencies: [
                "MOMSecurity",
                "MOMCloud",
                "MOMDesign",
                "MOMPlayer",
                "MOMHub",
            ],
            path: "Sources/MOMBox",
            resources: [.process("Resources")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // PikPak：NihilDigit/piko 协议链路独立模块（登录 / 磁力解析 / 秒传与离线回退 / 文件管理 / 多清晰度播放）
        .target(
            name: "MOMPikPak",
            dependencies: [
                "MOMDesign",
                "MOMPlayer",
            ],
            path: "Sources/MOMPikPak",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // LTX：ltxlib.dpdns.org 独立专区（手动过门 + 加密 API + 资源/磁力/ed2k + PikPak 秒播 + 115 云播）
        .target(
            name: "MOMLTX",
            dependencies: [
                "MOMSecurity",
                "MOMCloud",
                "MOMDesign",
                "MOMPlayer",
                "MOMPikPak",
                "MOMPeach",
                "MOMGate",
                .product(name: "SwiftSoup", package: "SwiftSoup"),
            ],
            path: "Sources/MOMLTX",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Peach：5.1 115 网盘登录/扫描/识别/刮削/写回上传/抽奖/女优名库头像库资料库独立模块
        .target(
            name: "MOMPeach",
            dependencies: [
                "MOMSecurity",
                "MOMCloud",
                "MOMDesign",
                "MOMPlayer",
                "MOMGoSpeed",
                "MOMGate",
                "MOMPikPak",
                .product(name: "SwiftSoup", package: "SwiftSoup"),
            ],
            path: "Sources/MOMPeach",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // LTX精选：javcosmos 日热度榜 / 周热度榜 / 销量榜独立模块。
        // 只提供榜单瀑布流入口，详情与播放直接复用 JAV 模块，不反向依赖 App。
        .target(
            name: "MOMLTXSelect",
            dependencies: [
                "MOMDesign",
                "MOMJav",
            ],
            path: "Sources/MOMLTXSelect",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // 真后台：内建 ImmortalizerJailed（GPLv3）保活内核，源静态编入主程序，
        // 不生成也不加载独立 dylib；由 App 启动时显式调用 IMStart()。
        .target(
            name: "ImmortalizerJailed",
            path: "Sources/ImmortalizerJailed",
            exclude: ["Translations"],
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("Support"),
                .headerSearchPath("State"),
                .headerSearchPath("Hooks"),
                .headerSearchPath("KeepAlive"),
                .headerSearchPath("UI"),
                .unsafeFlags([
                    "-fobjc-arc", "-fblocks", "-O2", "-fvisibility=hidden",
                    "-Wall", "-Wextra", "-Wno-unused-parameter",
                    "-Wno-nullability-completeness", "-Wno-deprecated-declarations",
                    "-Wno-error",
                ]),
            ],
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("AVKit"),
                .linkedFramework("CoreLocation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("UIKit"),
            ]
        ),
        // App：只有页面与外壳
        .target(
            name: "MOM",
            dependencies: [
                "ImmortalizerJailed",
                "MOMSecurity",
                "MOMCloud",
                "MOMDesign",
                "MOMPlayer",
                "MOMGoSpeed",
                "MOMFlash",
                "MOMOne",
                "MOMHuangguo",
                "MOMHub",
                "MOMBox",
                "MOMGate",
                "MOMJav",
                "MOMBuyGua",
                "MOMPeach",
                "MOMPikPak",
                "MOMLTX",
                "MOMLTXSelect",
            ],
            path: "Sources/MOM",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)