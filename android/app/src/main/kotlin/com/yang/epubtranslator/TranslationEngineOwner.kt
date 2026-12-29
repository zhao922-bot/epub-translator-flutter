package com.yang.epubtranslator

/**
 * Main-thread ownership of an engine. A screen and a user-started translation
 * hold independent references. An interrupted run still needs to save progress.
 */
internal class TranslationEngineOwner<T : Any> {
    var current: T? = null
        private set
    private var runId: String? = null
    private var interrupted = false

    val canRelease get() = current == null && runId == null

    fun bind(host: T) {
        current = host
    }

    fun clearIfBound(host: T) {
        if (current === host) current = null
    }

    fun start(id: String): Boolean {
        if (current == null || id.isBlank()) return false
        runId = id
        interrupted = false
        return true
    }

    fun accepts(id: String?): Boolean = !interrupted && id != null && id == runId

    fun interrupt(id: String): Boolean {
        if (!accepts(id)) return false
        interrupted = true
        return true
    }

    fun finish(id: String?): Boolean {
        if (id == null || id != runId) return false
        runId = null
        return true
    }
}
