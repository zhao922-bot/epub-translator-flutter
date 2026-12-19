package com.yang.epubtranslator

import org.junit.Assert.*
import org.junit.Test

class TranslationNotificationStateTest {
    private val initial = TranslationNotificationState("run", "book.epub")
    private val paused = TranslationNotificationState("run", "暂停 · 第二章", 30, true, 1)

    @Test fun startupConsumesOnlyMatchingProgressAndPauseState() {
        assertEquals(paused, initial.updatedBy(paused))
        assertSame(initial, initial.updatedBy(paused.copy(runId = "old")))
        assertSame(paused, paused.updatedBy(initial))
        assertSame(paused, paused.updatedBy(initial.copy(runId = "old", pauseRevision = 2)))
    }

    @Test fun progressPreservesChapterWhenTextIsBlankAndKeepsResumeValid() {
        val next = paused.updatedBy(paused.copy(text = " ", progress = 31))
        assertEquals(paused.copy(progress = 31), next)
        assertTrue(next.acceptsPauseRequest("run", 1, false))
        assertFalse(next.acceptsPauseRequest("run", 1, true))
    }

    @Test fun staleActionsCannotToggleAnotherRunOrLaterState() {
        assertTrue(initial.acceptsPauseRequest("run", 0, true))
        assertFalse(initial.acceptsPauseRequest("old", 0, true))
        assertFalse(initial.copy(runId = "").acceptsPauseRequest("", 0, true))
        val resumed = paused.updatedBy(initial.copy(pauseRevision = 2))
        assertFalse(resumed.acceptsPauseRequest("run", 0, true))
        assertFalse(resumed.acceptsPauseRequest("run", 1, false))
        assertTrue(resumed.acceptsPauseRequest("run", 2, true))
    }
}
