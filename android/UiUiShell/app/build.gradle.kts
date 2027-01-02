// UiUiShell：UiUi 框架的空壳 Android 应用（Kotlin DSL，版本来自 gradle/libs.versions.toml）。
// 整体 UI 框架使用 UiUi（C++20 / Vulkan / SurfaceView）；其余分层（UI / Domain / Data）、状态容器、
// 单向数据流、协程与 Flow、依赖注入遵循 Android 应用架构指南（见 docs/architecture.md）。
// UiUi 与 IPR 源码位于本工程同级的 ../UiUi 目录（可用 -PuiuiRoot=/path/to/UiUi 覆盖）。
import java.io.File
import java.nio.file.Files
import java.nio.file.Path
import java.security.MessageDigest
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.ksp)
    alias(libs.plugins.hilt)
}

val uiuiRoot: String = file(providers.gradleProperty("uiuiRoot").getOrElse("${rootDir}/../UiUi")).canonicalPath

// 同版本重建标识：对 app/src/main 全部源码/资源 + 根构建文件 + app 构建文件做确定性 SHA-256，
// 取前 16 位十六进制写入 BuildConfig.UPDATE_BUILD_ID 与更新清单 build_id。
// 这样不滚动 versionName/versionCode 也能让客户端识别同版本新构建；同源码的 debug/release 标识一致。
fun computeUpdateBuildId(): String {
    val base = rootDir.toPath()
    val inputs = linkedSetOf<Path>()
    listOf(
        rootProject.file("gradle/libs.versions.toml"),
        rootProject.file("build.gradle.kts"),
        rootProject.file("settings.gradle.kts"),
        file("build.gradle.kts"),
    ).filter { it.isFile }.forEach { inputs.add(it.toPath()) }
    val sourceMain = file("src/main")
    if (sourceMain.isDirectory) {
        sourceMain.walkTopDown()
            .filter { it.isFile && it.name != ".DS_Store" }
            .forEach { inputs.add(it.toPath()) }
    }
    // UiUi / IPR 源码直接编译进 APK（CMake 与 Java srcDirs），也必须进入同版本重建标识；
    // 只改框架宿主/Vulkan 栅格器而不改 app/src/main 时，旧 build_id 会让客户端误判为同一构建。
    listOf(
        File(uiuiRoot, "Source"),
        File(uiuiRoot, "include"),
        File(uiuiRoot, "Platform/Android"),
        File(uiuiRoot, "External/IPR/Source"),
        File(uiuiRoot, "External/IPR/include"),
    ).filter { it.isDirectory }.forEach { directory ->
        directory.walkTopDown()
            .filter { it.isFile && it.name != ".DS_Store" }
            .forEach { inputs.add(it.toPath()) }
    }
    val sorted = inputs.distinct().sortedBy {
        base.relativize(it).toString().replace(File.separatorChar, '/')
    }
    val digest = MessageDigest.getInstance("SHA-256")
    for (path in sorted) {
        val relative = base.relativize(path).toString().replace(File.separatorChar, '/')
        digest.update(relative.toByteArray(Charsets.UTF_8))
        digest.update(0)
        digest.update(Files.readAllBytes(path))
        digest.update(0)
    }
    return digest.digest().joinToString("") { "%02x".format(it.toInt() and 0xff) }.take(16)
}

val updateBuildId: String = computeUpdateBuildId()

android {
    namespace = "com.hzs.mo"
    compileSdk = libs.versions.compileSdk.get().toInt()
    ndkVersion = libs.versions.ndk.get()

    defaultConfig {
        applicationId = "com.hzs.mo"
        minSdk = libs.versions.minSdk.get().toInt()
        targetSdk = libs.versions.targetSdk.get().toInt()
        versionCode = 8
        versionName = "0.4.4"
        buildConfigField("String", "UPDATE_BUILD_ID", "\"$updateBuildId\"")

        ndk {
            // 只保留 arm64-v8a（与 UiUi 官方 Android 目标一致，避免 IPR/UiUi 静态库让包体翻倍）。
            abiFilters += "arm64-v8a"
        }

        externalNativeBuild {
            cmake {
                arguments += listOf(
                    "-DUIUI_BUILD_TESTS=OFF",
                    "-DUIUI_BUILD_ANDROID=ON",
                    "-DUIUI_ROOT_DIR=$uiuiRoot",
                )
            }
        }
    }

    buildFeatures {
        buildConfig = true
    }

    buildTypes {
        release {
            // 发布变体：R8 代码缩减/混淆 + 资源压缩（keep 规则见 proguard-rules.pro）。
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    testOptions {
        unitTests {
            // FlashViewModel 构造期会建立 Handler/HandlerThread（真机才真正运行 GL）；JVM 单测只验证状态机，
            // 允许 Android 框架方法返回默认值，不把 JVM stub 异常当成业务失败。
            isReturnDefaultValues = true
        }
    }

    packaging {
        jniLibs {
            // 空壳应用不含画廊：即使 UiUi 的 CMake 仍产出 KitGalleryAndroid，也不打进 APK。
            excludes += "**/libKitGalleryAndroid.so"
            // 下载包体积控制：MPV/FFmpeg 原生库随包会显著放大 APK；采用旧式打包让 .so 在 APK 内压缩，
            // 由系统安装时解压到应用私有目录。功能与安装后体积不变，只降低下载包体积。
            useLegacyPackaging = true
        }
    }

    sourceSets {
        getByName("main") {
            // 复用 UiUi 的 Android 平台 Java 层：UiUiHostView 与 AndroidPlatformGraphics。
            java.srcDirs("$uiuiRoot/Platform/Android/java")
        }
    }

    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
            version = libs.versions.cmake.get()
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
    }
}

dependencies {
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.webkit)
    implementation(libs.androidx.activity.ktx)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.androidx.lifecycle.viewmodel.ktx)
    implementation(libs.androidx.datastore.preferences)
    // WeBox 0.2.4(175) ExoPlayer 播放内核：Media3 1.11.1（与随包官方源码版本一致）。
    implementation(libs.androidx.media3.exoplayer)
    implementation(libs.androidx.media3.exoplayer.hls)
    implementation(libs.androidx.media3.exoplayer.dash)
    implementation(libs.androidx.media3.common)
    implementation(libs.kotlinx.coroutines.android)
    implementation(libs.hilt.android)
    ksp(libs.hilt.android.compiler)

    testImplementation(libs.junit)
    testImplementation(libs.kotlinx.coroutines.test)
    // JVM 单测需要真实 org.json 实现（Android stub 在 isReturnDefaultValues 下全部返回 null/0）。
    testImplementation("org.json:json:20240303")
}
// 实网抽样探针（默认跳过）：把本机环境变量透传给 JVM 单测。
tasks.withType<Test>().configureEach {
    System.getenv("MOM_LIVE_PROBE")?.let { environment("MOM_LIVE_PROBE", it) }
    System.getenv("MOM_LIVE_UPDATE")?.let { environment("MOM_LIVE_UPDATE", it) }
    System.getenv("MOM_LIVE_OUT")?.let { environment("MOM_LIVE_OUT", it) }
}

tasks.register("printUpdateBuildId") {
    doLast {
        println("UPDATE_BUILD_ID=$updateBuildId")
    }
}