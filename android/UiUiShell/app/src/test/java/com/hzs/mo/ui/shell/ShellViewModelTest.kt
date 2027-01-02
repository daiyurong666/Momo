package com.hzs.mo.ui.shell

import com.hzs.mo.domain.model.ShellAppearance
import com.hzs.mo.domain.model.ShellTab
import com.hzs.mo.domain.usecase.ObserveSelectedTabUseCase
import com.hzs.mo.domain.usecase.ObserveShellAppearanceUseCase
import com.hzs.mo.domain.usecase.SetSelectedTabUseCase
import com.hzs.mo.domain.usecase.SetShellAppearanceUseCase
import com.hzs.mo.testing.FakeShellRepository
import com.hzs.mo.testing.MainDispatcherRule
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.cancel
import org.junit.After
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Rule
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class ShellViewModelTest {

    @get:Rule
    val mainDispatcherRule = MainDispatcherRule()

    private lateinit var repository: FakeShellRepository
    private lateinit var viewModel: ShellViewModel

    @Before
    fun setUp() {
        repository = FakeShellRepository()
        viewModel = ShellViewModel(
            observeAppearance = ObserveShellAppearanceUseCase(repository),
            observeSelectedTab = ObserveSelectedTabUseCase(repository),
            setAppearance = SetShellAppearanceUseCase(repository),
            setSelectedTab = SetSelectedTabUseCase(repository),
        )
    }

    @After
    fun tearDown() {
        // 取消 WhileSubscribed 的 5 秒保留计时器，避免 MainDispatcherRule 重置后残留协程在后续用例里恢复。
        viewModel.viewModelScope.cancel()
    }

    @Test
    fun `uiState starts with system appearance and discover tab before collection`() {
        assertEquals(
            ShellUiState(appearance = ShellAppearance.System, selectedTab = ShellTab.Discover),
            viewModel.uiState.value,
        )
    }

    @Test
    fun `repository values are pushed to uiState while subscribed`() = runTest {
        val collector = launch(UnconfinedTestDispatcher(testScheduler)) { viewModel.uiState.collect { } }
        repository.emit(ShellAppearance.Dark)
        repository.emitTab(ShellTab.Discover)
        advanceUntilIdle()

        assertEquals(ShellAppearance.Dark, viewModel.uiState.value.appearance)
        assertEquals(ShellTab.Discover, viewModel.uiState.value.selectedTab)
        collector.cancel()
    }

    @Test
    fun `onAppearanceSelected writes repository and updates state`() = runTest {
        val collector = launch(UnconfinedTestDispatcher(testScheduler)) { viewModel.uiState.collect { } }

        viewModel.onAppearanceSelected(ShellAppearance.Light)
        advanceUntilIdle()

        assertEquals(ShellAppearance.Light, repository.lastWritten)
        assertEquals(1, repository.writeCount)
        assertEquals(ShellAppearance.Light, viewModel.uiState.value.appearance)
        collector.cancel()
    }

    @Test
    fun `selecting the same appearance still persists the intent once`() = runTest {
        val collector = launch(UnconfinedTestDispatcher(testScheduler)) { viewModel.uiState.collect { } }

        viewModel.onAppearanceSelected(ShellAppearance.System)
        advanceUntilIdle()

        assertEquals(ShellAppearance.System, repository.lastWritten)
        assertEquals(ShellAppearance.System, viewModel.uiState.value.appearance)
        collector.cancel()
    }

    @Test
    fun `onTabSelected writes repository and updates selected tab`() = runTest {
        val collector = launch(UnconfinedTestDispatcher(testScheduler)) { viewModel.uiState.collect { } }

        viewModel.onTabSelected(ShellTab.Subscriptions)
        advanceUntilIdle()

        assertEquals(ShellTab.Subscriptions, repository.lastWrittenTab)
        assertEquals(1, repository.writeTabCount)
        assertEquals(ShellTab.Subscriptions, viewModel.uiState.value.selectedTab)
        // 选择 tab 不影响外观。
        assertNull(repository.lastWritten)
        assertEquals(ShellAppearance.System, viewModel.uiState.value.appearance)
        collector.cancel()
    }

    @Test
    fun `fromName maps unknown values back to system`() {
        assertEquals(ShellAppearance.System, ShellAppearance.fromName(null))
        assertEquals(ShellAppearance.System, ShellAppearance.fromName("Sepia"))
        assertEquals(ShellAppearance.Dark, ShellAppearance.fromName("Dark"))
        assertNotNull(ShellAppearance.entries)
    }

    @Test
    fun `tab order follows the bottom bar from left to right`() {
        assertEquals(5, ShellTab.entries.size)
        assertEquals(
            listOf(
                ShellTab.MediaLibrary,
                ShellTab.Flash,
                ShellTab.Discover,
                ShellTab.Subscriptions,
                ShellTab.Settings,
            ),
            ShellTab.entries.toList(),
        )
        assertEquals(
            listOf("media_library", "flash", "discover", "subscriptions", "settings"),
            ShellTab.entries.map { it.storageKey },
        )
        // ordinal 是 native 下标：0..4 依次对应底栏从左到右。
        assertEquals(0, ShellTab.MediaLibrary.ordinal)
        assertEquals(1, ShellTab.Flash.ordinal)
        assertEquals(2, ShellTab.Discover.ordinal)
        assertEquals(3, ShellTab.Subscriptions.ordinal)
        assertEquals(4, ShellTab.Settings.ordinal)
    }

    @Test
    fun `fromOrdinal rejects out of range native events`() {
        assertEquals(ShellTab.MediaLibrary, ShellTab.fromOrdinal(0))
        assertEquals(ShellTab.Settings, ShellTab.fromOrdinal(4))
        assertNull(ShellTab.fromOrdinal(-1))
        assertNull(ShellTab.fromOrdinal(5))
    }

    @Test
    fun `fromStorageKey maps unknown keys back to discover`() {
        assertEquals(ShellTab.Discover, ShellTab.fromStorageKey(null))
        assertEquals(ShellTab.Discover, ShellTab.fromStorageKey("unknown"))
        assertEquals(ShellTab.Flash, ShellTab.fromStorageKey("flash"))
        assertEquals(ShellTab.Settings, ShellTab.fromStorageKey("settings"))
    }
}