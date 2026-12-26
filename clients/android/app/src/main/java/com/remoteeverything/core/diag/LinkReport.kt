package com.remoteeverything.core.diag

import com.remoteeverything.core.model.ClientError
import com.remoteeverything.core.model.MessageKeys
import com.remoteeverything.core.model.NetworkError
import com.remoteeverything.core.model.UnreadableAnswer

data class LinkTrouble(
    val kind: Kind,
    val at: Long,
    val since: Long,
    val attempts: Int,
    val code: String? = null,
    val httpStatus: Int? = null,
    val detail: String? = null,
    val lastGoodAt: Long? = null,
) {
    enum class Kind { NO_NETWORK, UNREACHABLE, REFUSED, BAD_ANSWER, UNKNOWN }
}

data class LinkAttempt(val at: Long, val kind: LinkTrouble.Kind)

data class LinkFailure(
    val kind: LinkTrouble.Kind,
    val code: String? = null,
    val httpStatus: Int? = null,
    val detail: String? = null,
)

data class LinkReportInput(
    val appName: String,
    val client: String,
    val protocol: String,
    val system: String,
    val origin: String,
    val deviceName: String,
    val network: String,
    val machines: List<String>,
    val trouble: LinkTrouble,
    val attempts: List<LinkAttempt>,
    val time: (Long) -> String,
)

const val LinkAttemptsKept = 4

private const val DetailChars = 200

fun classifyFailure(failure: Throwable, offline: Boolean): LinkFailure = when {
    offline -> LinkFailure(LinkTrouble.Kind.NO_NETWORK, detail = describe(failure))
    failure is ClientError -> LinkFailure(
        LinkTrouble.Kind.REFUSED,
        code = failure.code.name.lowercase(),
        httpStatus = failure.httpStatus,
        detail = describe(failure),
    )
    failure is UnreadableAnswer -> LinkFailure(LinkTrouble.Kind.BAD_ANSWER, detail = describe(failure))
    failure is NetworkError -> LinkFailure(
        LinkTrouble.Kind.UNREACHABLE,
        detail = describe(failure.cause ?: failure),
    )
    else -> LinkFailure(LinkTrouble.Kind.UNKNOWN, detail = describe(failure))
}

private fun describe(failure: Throwable): String {
    var deepest = failure
    while (true) {
        val next = deepest.cause ?: break
        if (next === deepest) break
        deepest = next
    }
    val message = deepest.message?.take(DetailChars)?.trim().orEmpty()
    return if (message.isEmpty()) deepest.javaClass.simpleName else "${deepest.javaClass.simpleName}: $message"
}

val LinkTrouble.Kind.messageKey: String
    get() = when (this) {
        LinkTrouble.Kind.NO_NETWORK -> MessageKeys.DIAG_CAUSE_NO_NETWORK
        LinkTrouble.Kind.UNREACHABLE -> MessageKeys.DIAG_CAUSE_UNREACHABLE
        LinkTrouble.Kind.REFUSED -> MessageKeys.DIAG_CAUSE_REFUSED
        LinkTrouble.Kind.BAD_ANSWER -> MessageKeys.DIAG_CAUSE_BAD_ANSWER
        LinkTrouble.Kind.UNKNOWN -> MessageKeys.DIAG_CAUSE_UNKNOWN
    }

fun LinkTrouble.Kind.phrase(say: (String, String?) -> String): String = say(messageKey, null)

fun buildLinkReport(input: LinkReportInput, say: (String, String?) -> String): String {
    val trouble = input.trouble
    val lines = mutableListOf<String>()

    lines += "${input.appName} · ${say(MessageKeys.DIAG_TITLE, null)}"
    lines += "${say(MessageKeys.DIAG_CLIENT, null)} ${input.client} · " +
        "${say(MessageKeys.SETTINGS_PROTOCOL_VERSION, null)} ${input.protocol}"
    lines += "${say(MessageKeys.DIAG_SYSTEM, null)} ${input.system}"
    lines += "${say(MessageKeys.DIAG_CONNECTION, null)} ${input.origin} · " +
        "${say(MessageKeys.DIAG_DEVICE_NAME, null)} ${input.deviceName}"

    val state = buildList {
        add(trouble.kind.phrase(say))
        add(say(MessageKeys.DIAG_FAILURES, trouble.attempts.toString()))
        add(say(MessageKeys.DIAG_SINCE, input.time(trouble.since)))
        trouble.lastGoodAt?.let { add(say(MessageKeys.DIAG_LAST_ANSWER, input.time(it))) }
    }
    lines += "${say(MessageKeys.DIAG_STATE, null)} ${state.joinToString(" · ")}"

    val cause = buildList {
        trouble.detail?.let { add(it) }
        trouble.httpStatus?.let { add("HTTP $it") }
        trouble.code?.let { add(it) }
    }
    lines += "${say(MessageKeys.DIAG_CAUSE, null)} ${cause.joinToString(" · ").ifEmpty { "—" }}"

    lines += "${say(MessageKeys.DIAG_NETWORK, null)} ${input.network}"
    val separator = if (
        input.appName.any { it.code in 0x4e00..0x9fff } ||
        say(MessageKeys.DIAG_TITLE, null).any { it.code in 0x4e00..0x9fff }
    ) "；" else "; "
    if (input.machines.isNotEmpty()) {
        lines += "${say(MessageKeys.DIAG_MACHINES, null)} ${input.machines.joinToString(separator)}"
    }
    if (input.attempts.isNotEmpty()) {
        val attempts = input.attempts.joinToString(separator) { "${input.time(it.at)} ${it.kind.phrase(say)}" }
        lines += "${say(MessageKeys.DIAG_ATTEMPTS, null)} $attempts"
    }
    return lines.joinToString("\n")
}
