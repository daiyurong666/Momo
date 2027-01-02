package com.hzs.mo.testing

import com.hzs.mo.domain.model.FlashJavSearchPage
import com.hzs.mo.domain.model.FlashJavSearchItem
import com.hzs.mo.domain.model.FlashLtxSearchItem
import com.hzs.mo.domain.repository.FlashSearchRepository
import kotlinx.coroutines.CompletableDeferred

/** 识图搜索仓库假实现：记录 LTX/JAV 调用顺序，可用门闩精确断言「先 LTX 后 JAV」。 */
class FakeFlashSearchRepository : FlashSearchRepository {

    var ltxResult: List<FlashLtxSearchItem> = emptyList()
    var ltxError: Exception? = null
    var ltxGate: CompletableDeferred<Unit>? = null
    var javPage: FlashJavSearchPage = FlashJavSearchPage(
        page = 1,
        items = emptyList<FlashJavSearchItem>(),
        hasMore = false,
    )
    var javError: Exception? = null
    var javGate: CompletableDeferred<Unit>? = null

    val calls = mutableListOf<String>()
    val ltxQueries = mutableListOf<Pair<String, Int>>()
    val javRequests = mutableListOf<Pair<String, Int>>()

    override suspend fun searchLtx(query: String, limit: Int): List<FlashLtxSearchItem> {
        calls.add("ltx")
        ltxQueries.add(query to limit)
        ltxGate?.await()
        ltxError?.let { throw it }
        return ltxResult
    }

    override suspend fun searchJav(query: String, page: Int): FlashJavSearchPage {
        calls.add("jav:$page")
        javRequests.add(query to page)
        javGate?.await()
        javError?.let { throw it }
        return javPage
    }
}