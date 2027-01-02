// 顶层构建脚本：只声明插件版本（来自 gradle/libs.versions.toml），不在此处放构建逻辑。
// 构建逻辑尽量交给插件（AGP / Kotlin / KSP / Hilt）的声明式 DSL；自定义逻辑只放在 app/build.gradle.kts。
plugins {
    alias(libs.plugins.android.application) apply false
    alias(libs.plugins.kotlin.android) apply false
    alias(libs.plugins.ksp) apply false
    alias(libs.plugins.hilt) apply false
}