package com.hzs.mo.data

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class StoragePermissionPromptTest {

    @Test
    fun payloadCarriesTitleMessageAndButtons() {
        val payload = StoragePermissionPromptCopy.payload(31)
        val lines = payload.lineSequence().toList()
        assertTrue(lines.contains("title=开启文件夹权限"))
        assertTrue(lines.contains("confirm=开启权限"))
        assertTrue(lines.contains("cancel=稍后再说"))
        assertTrue(lines.any { it.startsWith("message=") && it.contains("系统授权页面") })
    }

    @Test
    fun legacyPayloadMentionsSystemRuntimePrompt() {
        val payload = StoragePermissionPromptCopy.payload(29)
        assertTrue(payload.contains("系统授权提示"))
    }

    @Test
    fun shouldPromptOnlyForFileAccessActions() {
        assertTrue(
            StoragePermissionPromptCopy.shouldPrompt(
                listOf(MomStartupPermissionAction.OPEN_ALL_FILES_ACCESS)
            )
        )
        assertTrue(
            StoragePermissionPromptCopy.shouldPrompt(
                listOf(MomStartupPermissionAction.REQUEST_STORAGE)
            )
        )
        assertFalse(
            StoragePermissionPromptCopy.shouldPrompt(
                listOf(MomStartupPermissionAction.REQUEST_NETWORK)
            )
        )
        assertFalse(StoragePermissionPromptCopy.shouldPrompt(emptyList()))
    }

    @Test
    fun vendorPopupPayloadMentionsNativeSystemPermissionPopup() {
        val payload = StoragePermissionPromptCopy.payload(36, vendorPopup = true)
        assertTrue(payload.contains("本机系统权限弹窗"))
        assertFalse(payload.contains("系统授权页面"))
    }
}