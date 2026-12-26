package com.remoteeverything.app.web

import kotlinx.coroutines.withTimeoutOrNull

// Surface resolution timeouts but let navigation cancel silently.
internal suspend fun <T : Any> withWebResolutionTimeout(
    timeoutMs: Long = 60_000,
    resolve: suspend () -> T,
): T = withTimeoutOrNull(timeoutMs) { resolve() }
    ?: error("application resolution timed out")
