package com.yang.epubtranslator

import org.junit.Assert.*
import org.junit.Test

class TranslationEngineOwnerTest {
    private val owner = TranslationEngineOwner<Any>()
    private val first = Any()
    private val second = Any()

    @Test fun backgroundWorkHoldsOnlyTheEngineAndReattachesToTheSameRun() {
        owner.bind(first)
        assertTrue(owner.start("book"))
        owner.clearIfBound(first)
        assertNull(owner.current)
        assertFalse(owner.canRelease)
        assertTrue(owner.accepts("book"))
        owner.bind(second)
        owner.clearIfBound(first)
        assertSame(second, owner.current)
        assertTrue(owner.finish("book"))
        assertFalse(owner.canRelease)
        owner.clearIfBound(second)
        assertTrue(owner.canRelease)
    }

    @Test fun overlappingStopsAndDelayedTimeoutsCannotDropANewerRun() {
        owner.bind(first)
        assertTrue(owner.start("one"))
        assertTrue(owner.start("two"))
        owner.clearIfBound(first)
        assertFalse(owner.finish("one"))
        assertFalse(owner.interrupt("one"))
        assertFalse(owner.accepts("one"))
        assertTrue(owner.accepts("two"))
        assertFalse(owner.canRelease)
        assertTrue(owner.finish("two"))
        assertFalse(owner.finish("two"))
        assertTrue(owner.canRelease)
    }

    @Test fun aTimeoutDisablesActionsButKeepsTheEngineUntilDartFinishesSaving() {
        owner.bind(first)
        owner.start("one")
        owner.clearIfBound(first)
        assertTrue(owner.interrupt("one"))
        assertFalse(owner.interrupt("one"))
        assertFalse(owner.accepts("one"))
        assertFalse(owner.canRelease)
        assertTrue(owner.finish("one"))
        assertTrue(owner.canRelease)
    }

    @Test fun staleAndUnownedStartsCannotResurrectDetachedEngines() {
        assertFalse(owner.start("one"))
        owner.bind(first)
        assertFalse(owner.start(""))
        assertFalse(owner.accepts(null))
        assertFalse(owner.finish(null))
        assertFalse(owner.finish(""))
        assertFalse(owner.canRelease)
        owner.clearIfBound(first)
        assertTrue(owner.canRelease)
        assertFalse(owner.start("old"))
    }

    @Test fun anIdleReleaseMustRecheckForANewHost() {
        owner.bind(first)
        owner.clearIfBound(first)
        assertTrue(owner.canRelease)
        owner.bind(second)
        assertFalse(owner.canRelease)
        assertTrue(owner.start("two"))
        owner.clearIfBound(second)
        assertFalse(owner.canRelease)
        assertTrue(owner.finish("two"))
        owner.bind(first)
        assertFalse(owner.canRelease)
    }
}
