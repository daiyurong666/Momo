package com.hzs.mo.data.discover

import android.content.Context
import java.io.File

/**
 * 发现页品牌图标（MOM 0.12.1 DiscoverSection 的 OneMark / HuangguoMark / JavMark / BuyGuaMark）：
 * APK assets 中的 PNG 首次启动复制到应用内部 files/discover_marks，native UiUi 页用 Image::fromFile 加载。
 * 不用通用图标或彩色底块替代品牌 mark。
 */
object BrandAssets {
    val names: List<String> = listOf(
        "OneMark.png",
        "HuangguoMark.png",
        "JavMark.png",
        "JavMarkLight.png",
        "BuyGuaMark.png",
        "BuyGuaMarkLight.png",
    )

    fun ensure(context: Context): String {
        val dir = File(context.filesDir, "discover_marks")
        if (!dir.exists()) dir.mkdirs()
        for (name in names) {
            val target = File(dir, name)
            if (target.exists() && target.length() > 0L) continue
            runCatching {
                context.assets.open("discover_marks/$name").use { input ->
                    target.outputStream().use { output ->
                        input.copyTo(output)
                    }
                }
            }
        }
        return dir.absolutePath
    }
}