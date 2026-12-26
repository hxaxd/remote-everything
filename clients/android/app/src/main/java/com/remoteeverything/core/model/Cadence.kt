package com.remoteeverything.core.model

object Cadence {
    const val nodeRefreshMs = 60_000L

    const val catalogRefreshMs = 30_000L

    const val controlPollMs = 1_000L
    const val controlPollFactor = 1.5
    const val controlPollCeilingMs = 5_000L

    const val controlPollTimeoutMs = 60_000L

    const val approvalPollMs = 5_000L
    const val approvalFeedbackMinMs = 1_500L

    const val probeTimeoutMs = 2_000L

    const val requestTimeoutMs = 10_000L
}
