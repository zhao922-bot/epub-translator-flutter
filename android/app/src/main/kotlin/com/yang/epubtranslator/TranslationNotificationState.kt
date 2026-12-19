package com.yang.epubtranslator

/** The last progress and pause state confirmed by Dart, including during service startup. */
internal data class TranslationNotificationState(
    val runId: String,
    val text: String,
    val progress: Int = 0,
    val paused: Boolean = false,
    val pauseRevision: Int = 0,
) {
    fun updatedBy(update: TranslationNotificationState): TranslationNotificationState {
        if (update.runId != runId || update.pauseRevision < pauseRevision) return this
        return update.copy(text = update.text.ifBlank { text })
    }

    fun acceptsPauseRequest(runId: String, revision: Int, target: Boolean): Boolean =
        runId.isNotEmpty() && runId == this.runId && revision == pauseRevision && target != paused
}
