package com.remoteeverything.core.json

import java.time.Instant
import java.util.Base64

object Strict {
    fun isHex64(value: String): Boolean =
        value.length == 64 && value.all { it in '0'..'9' || it in 'a'..'f' }

    fun isApplicationId(value: String): Boolean {
        if (value.isEmpty() || value.length > 63) return false
        if (value[0] !in 'a'..'z' && value[0] !in '0'..'9') return false
        if (value.length > 1 && value.last() == '-') return false
        return value.drop(1).all { it in 'a'..'z' || it in '0'..'9' || it == '-' }
    }

    // The wire limit counts Unicode code points, not UTF-16 units.
    fun codePoints(value: String): Int = value.codePointCount(0, value.length)

    fun hasNoControlCharacters(value: String): Boolean =
        value.none { it.code < 0x20 || it.code == 0x7f }

    fun isAccent(value: String): Boolean =
        value.length == 7 && value[0] == '#' && value.drop(1).all { it.isDigit() || it in 'a'..'f' || it in 'A'..'F' }

    fun isLaunchFragment(value: String): Boolean =
        value.isEmpty() || (value.startsWith("#") && codePoints(value) <= 2048)

    fun isBase64(value: String): Boolean =
        value.isNotEmpty() && runCatching { Base64.getDecoder().decode(value) }.isSuccess

    fun isRfc3339(value: String): Boolean = runCatching { Instant.parse(value) }.isSuccess

    fun isVersionName(value: String): Boolean {
        val parts = value.split('.')
        return parts.size == 3 && parts.all { it.isNotEmpty() && it.all(Char::isDigit) }
    }

    fun validateRelease(
        schema: Int,
        versionName: String,
        buildNumber: Int,
        protocolVersion: Int,
        platformFields: Set<String>,
    ) {
        require(schema == 1) { "release schema is not 1" }
        require(isVersionName(versionName)) { "release versionName is not semver" }
        require(buildNumber >= 1) { "release buildNumber is not positive" }
        require(protocolVersion >= 1) { "release protocolVersion is not positive" }
        require(platformFields == setOf("androidSdk", "ios", "harmonyApi")) { "release minimumPlatforms names the wrong platforms" }
    }
}
