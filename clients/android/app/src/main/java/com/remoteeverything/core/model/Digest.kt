package com.remoteeverything.core.model

import java.security.MessageDigest
import java.security.cert.X509Certificate
import java.util.Base64

object Digest {
    fun sha256(bytes: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(bytes)

    fun toHex(bytes: ByteArray): String = bytes.joinToString("") { "%02x".format(it) }

    fun fingerprint(certificate: X509Certificate): String = toHex(sha256(certificate.encoded))

    fun publicKeyPin(certificate: X509Certificate): String =
        Base64.getEncoder().encodeToString(sha256(certificate.publicKey.encoded))
}
