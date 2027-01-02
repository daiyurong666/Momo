package com.hzs.mo.ui.flash

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject

/**
 * 快闪详情页「复制」动作的系统剪贴板抽象（等价 MOM 0.12.1 LTXDetailView 的 UIPasteboard.general.string）。
 * 不引入任何 UI 框架；默认实现只走 Android 系统 ClipboardManager。
 */
interface FlashClipboard {
    /** 写入系统剪贴板；返回 false 表示系统剪贴板服务不可用。 */
    fun copy(label: String, text: String): Boolean
}

class AndroidFlashClipboard @Inject constructor(
    @param:ApplicationContext private val context: Context,
) : FlashClipboard {
    override fun copy(label: String, text: String): Boolean {
        val manager = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return false
        manager.setPrimaryClip(ClipData.newPlainText(label, text))
        return true
    }
}