package com.hzs.mo.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MomStartupPermissionsTest {

    @Test
    fun android11WithoutAllFilesAccessOpensSystemSettingsPage() {
        val actions = MomStartupPermissions.actions(
            sdkInt = 30,
            networkGranted = true,
            legacyStorageGranted = true,
            allFilesAccessGranted = false,
        )
        assertEquals(listOf(MomStartupPermissionAction.OPEN_ALL_FILES_ACCESS), actions)
    }

    @Test
    fun android11WithAllFilesAccessNeedsNoSystemUi() {
        val actions = MomStartupPermissions.actions(
            sdkInt = 34,
            networkGranted = true,
            legacyStorageGranted = true,
            allFilesAccessGranted = true,
        )
        assertEquals(emptyList<MomStartupPermissionAction>(), actions)
    }

    @Test
    fun android8To10WithoutLegacyStorageRequestsSystemDialog() {
        val actions = MomStartupPermissions.actions(
            sdkInt = 29,
            networkGranted = true,
            legacyStorageGranted = false,
            allFilesAccessGranted = false,
        )
        assertEquals(listOf(MomStartupPermissionAction.REQUEST_STORAGE), actions)
    }

    @Test
    fun android8To10WithLegacyStorageNeedsNoSystemUi() {
        val actions = MomStartupPermissions.actions(
            sdkInt = 26,
            networkGranted = true,
            legacyStorageGranted = true,
            allFilesAccessGranted = false,
        )
        assertEquals(emptyList<MomStartupPermissionAction>(), actions)
    }

    @Test
    fun missingNetworkIsRequestedBeforeFileAccessOnFirstLaunch() {
        val actions = MomStartupPermissions.actions(
            sdkInt = 33,
            networkGranted = false,
            legacyStorageGranted = true,
            allFilesAccessGranted = false,
        )
        assertEquals(
            listOf(
                MomStartupPermissionAction.REQUEST_NETWORK,
                MomStartupPermissionAction.OPEN_ALL_FILES_ACCESS,
            ),
            actions,
        )
    }

    @Test
    fun firstLaunchUsesAndroidDefaultSystemPermissionFlow() {
        val storage = listOf(
            java.io.File("app/src/main/java/com/hzs/mo/data/MomStorage.kt"),
            java.io.File("src/main/java/com/hzs/mo/data/MomStorage.kt"),
        ).first { it.exists() }.readText()
        assertTrue(storage.contains("launchAllFilesAccessSettings"))
        assertTrue(storage.contains("Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION"))
        assertFalse(storage.contains("prefersVendorPermissionPopup"))
        assertFalse(storage.contains("launchMiuiPermissionEditor"))
        assertFalse(storage.contains("PermissionsEditorActivity"))
        assertFalse(storage.contains("miui.intent.action.APP_PERM_EDITOR"))
        val startup = listOf(
            java.io.File("app/src/main/java/com/hzs/mo/data/MomStartupPermissions.kt"),
            java.io.File("src/main/java/com/hzs/mo/data/MomStartupPermissions.kt"),
        ).first { it.exists() }.readText()
        assertFalse(startup.contains("MomVendorPermission"))
        val main = listOf(
            java.io.File("app/src/main/java/com/hzs/mo/MainActivity.kt"),
            java.io.File("src/main/java/com/hzs/mo/MainActivity.kt"),
        ).first { it.exists() }.readText()
        assertTrue(main.contains("MomStorage.requestStartupPermissions(this)"))
        assertFalse(main.contains("showStoragePermissionPrompt"))
        assertFalse(main.contains("storagePermissionEventListener"))
        assertFalse(main.contains("handleStoragePermissionEvent"))
    }
}
