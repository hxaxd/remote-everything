package com.remoteeverything.core.identity

import com.remoteeverything.core.model.Digest
import java.security.KeyStore
import java.security.PrivateKey
import java.security.SecureRandom
import java.security.Signature
import java.security.cert.X509Certificate

object Pkcs12 {
    class InvalidCredential(message: String, cause: Throwable? = null) : Exception(message, cause)

    data class Material(val privateKey: PrivateKey, val chain: List<X509Certificate>) {
        val certificate: X509Certificate get() = chain.first()
    }

    fun load(pkcs12: ByteArray, password: String): Material {
        val store = try {
            KeyStore.getInstance("PKCS12").apply { load(pkcs12.inputStream(), password.toCharArray()) }
        } catch (e: Exception) {
            throw InvalidCredential("the credential could not be opened", e)
        }
        val alias = try {
            store.aliases().toList().firstOrNull { store.isKeyEntry(it) }
        } catch (e: Exception) {
            throw InvalidCredential("the credential could not be read", e)
        } ?: throw InvalidCredential("the credential holds no private key")
        val privateKey = try {
            store.getKey(alias, password.toCharArray()) as? PrivateKey
        } catch (e: Exception) {
            throw InvalidCredential("the private key could not be read", e)
        } ?: throw InvalidCredential("the credential holds no private key")
        val chain = try {
            store.getCertificateChain(alias).orEmpty().mapNotNull { it as? X509Certificate }
        } catch (e: Exception) {
            throw InvalidCredential("the certificate chain could not be read", e)
        }
        if (chain.isEmpty()) {
            throw InvalidCredential("the credential holds no certificate")
        }
        return Material(privateKey, chain)
    }

    fun fingerprint(certificate: X509Certificate): String = Digest.fingerprint(certificate)

    fun verifyKeyPair(material: Material) {
        val algorithm = when (material.privateKey.algorithm.uppercase()) {
            "EC" -> "SHA256withECDSA"
            "RSA" -> "SHA256withRSA"
            else -> throw InvalidCredential("unsupported key algorithm ${material.privateKey.algorithm}")
        }
        val challenge = ByteArray(32).also { SecureRandom().nextBytes(it) }
        val signature = try {
            Signature.getInstance(algorithm).apply {
                initSign(material.privateKey)
                update(challenge)
            }.sign()
        } catch (e: Exception) {
            throw InvalidCredential("the private key could not sign", e)
        }
        val matches = try {
            Signature.getInstance(algorithm).apply {
                initVerify(material.certificate.publicKey)
                update(challenge)
            }.verify(signature)
        } catch (e: Exception) {
            throw InvalidCredential("the certificate could not verify", e)
        }
        if (!matches) {
            throw InvalidCredential("the private key does not match its certificate")
        }
    }
}
