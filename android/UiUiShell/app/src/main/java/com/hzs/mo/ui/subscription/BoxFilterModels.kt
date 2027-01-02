package com.hzs.mo.ui.subscription

import org.json.JSONObject

/** 对齐 MOM 0.12.1 Sources/MOMBox/BOXViews.swift 的 BOXSelectFilter / BOXFilterOption。 */
data class BoxFilterOption(
    val label: String,
    val value: String,
)

data class BoxSelectFilter(
    val key: String,
    val label: String,
    val options: List<BoxFilterOption>,
)

/** 上游 BOXCatalogViewModel.selectFilters 的纯 Kotlin 解析规则，供 BOX 来源页筛选菜单直接消费。 */
object BoxFilterParser {
    fun parse(definitions: List<JSONObject>): List<BoxSelectFilter> {
        val out = ArrayList<BoxSelectFilter>()
        for (definition in definitions) {
            if (definition.optString("type") != "select") continue
            val key = definition.optString("key").trim()
            if (key.isEmpty()) continue
            val rawOptions = definition.optJSONArray("options") ?: continue
            val options = ArrayList<BoxFilterOption>()
            for (i in 0 until rawOptions.length()) {
                val option = rawOptions.optJSONObject(i) ?: continue
                val rawValue = option.opt("value")
                if (rawValue == null || rawValue == JSONObject.NULL) continue
                val value = rawValue.toString()
                if (value.isEmpty()) continue
                val label = option.optString("label").takeIf { it.isNotBlank() } ?: value
                options.add(BoxFilterOption(label = label, value = value))
            }
            if (options.isEmpty()) continue
            val label = definition.optString("label").takeIf { it.isNotBlank() } ?: key
            out.add(BoxSelectFilter(key = key, label = label, options = options))
        }
        return out
    }

    fun toRequestObject(filters: List<BoxSelectFilter>, selected: Map<String, String>): JSONObject {
        val obj = JSONObject()
        for (filter in filters) {
            val value = selected[filter.key]?.takeIf { it.isNotBlank() } ?: continue
            obj.put(filter.key, value)
        }
        return obj
    }

    fun selectedCount(filters: List<BoxSelectFilter>, selected: Map<String, String>): Int =
        filters.count { !selected[it.key].isNullOrBlank() }
}