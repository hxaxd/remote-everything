package com.remoteeverything.core.store

import kotlinx.serialization.Serializable

enum class WebOrientation { SYSTEM, PORTRAIT, LANDSCAPE }

enum class WebUserAgent { MOBILE, DESKTOP }

@Serializable
data class WebAppPrefs(
    val orientation: WebOrientation = WebOrientation.SYSTEM,
    val userAgent: WebUserAgent = WebUserAgent.MOBILE,
)
