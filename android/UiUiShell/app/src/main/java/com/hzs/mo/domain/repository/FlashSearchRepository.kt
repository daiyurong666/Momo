package com.hzs.mo.domain.repository

import com.hzs.mo.domain.model.FlashJavSearchPage
import com.hzs.mo.domain.model.FlashLtxSearchItem

/**
 * 识图搜索仓库（Domain 接口）：
 *  - JAV：JavRanking 官方全站搜索索引（12 小时磁盘缓存，首次需下载约 22MB）；
 *  - LTX：随包内置全量目录（约 9905 条）离线检索，最多 200 条。
 */
interface FlashSearchRepository {
    suspend fun searchJav(query: String, page: Int = 1): FlashJavSearchPage

    suspend fun searchLtx(query: String, limit: Int = 200): List<FlashLtxSearchItem>
}