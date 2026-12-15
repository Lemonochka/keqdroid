package com.keqdroid.keqdroid

import org.junit.Assert.*
import org.junit.Test

class Round9VpnScopeTest {
    private val ops = mutableListOf<String>()

    private fun scope(selected: List<String> = emptyList(), excluded: List<String> = emptyList()): Boolean =
        installVpnAppScope(
            "self", selected.isNotEmpty(), selected, excluded,
            allow = {
                if (it == "error") throw SecurityException()
                if (it == "gone") false else ops.add("+$it")
            },
            disallow = { ops.add("-$it") },
        )

    @Test fun noInferredExclusions() {
        assertFalse(scope())
        assertEquals(listOf("-self"), ops)
    }

    @Test fun includeAndExcludeModesNeverMix() {
        assertTrue(scope(listOf("a", "gone", "self", "a", "b"), listOf("c")))
        assertEquals(listOf("+a", "+b"), ops)
    }

    @Test fun disappearedSelectionCannotCaptureEveryApp() {
        val error = runCatching { scope(listOf("gone", "", "self")) }.exceptionOrNull()
        assertTrue(error is IllegalStateException)
        assertTrue(ops.isEmpty())
    }

    @Test fun scopeFailureDoesNotSilentlyAcceptPartialPolicy() {
        val error = runCatching { scope(listOf("a", "error")) }.exceptionOrNull()
        assertTrue(error is SecurityException)
    }

    @Test fun cannotLoopOwnSocketsBackIntoTun() {
        val error = runCatching {
            installVpnAppScope("self", false, emptyList(), emptyList(), { true }, { false })
        }.exceptionOrNull()
        assertTrue(error is IllegalStateException)
    }

    @Test fun onlyExplicitlyExcludedPackagesLeaveTun() {
        assertFalse(scope(excluded = listOf("self", "a", "a")))
        assertEquals(listOf("-self", "-a"), ops)
    }
}
