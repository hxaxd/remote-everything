package com.remoteeverything.core.pairing

import com.remoteeverything.core.api.GatewayClient
import com.remoteeverything.core.api.GatewayClients
import com.remoteeverything.core.api.PairRequest
import com.remoteeverything.core.api.PairingResponse
import com.remoteeverything.core.identity.IdentityVault
import com.remoteeverything.core.identity.Pkcs12
import com.remoteeverything.core.model.ClientError
import com.remoteeverything.core.model.ErrorCode
import com.remoteeverything.core.model.Identity
import com.remoteeverything.core.model.MessageKeys
import com.remoteeverything.core.model.ServerPin
import com.remoteeverything.core.setup.SetupUri
import com.remoteeverything.core.store.SettingsStore
import java.security.SecureRandom
import java.util.Base64
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

class PairingService(
    private val vault: IdentityVault,
    private val transaction: SetupTransaction,
    private val repository: com.remoteeverything.core.store.IdentityRepository,
    private val generatePassword: () -> String = ::randomCredentialPassword,
    private val clock: () -> Long = System::currentTimeMillis,
    private val clientFactory: ((origin: String, pin: ServerPin?, material: Pkcs12.Material?) -> GatewayClient)? = null,
) {
    private val originLocks = java.util.concurrent.ConcurrentHashMap<String, Mutex>()
    private val epochs = java.util.concurrent.ConcurrentHashMap<String, Long>()
    private data class RedeemAttempt(val invitation: SetupUri.Invitation, val deviceName: String, val password: String)
    private val attempts = java.util.concurrent.ConcurrentHashMap<String, RedeemAttempt>()
    private var generation = 0L
    private var currentInvitation: SetupUri.Invitation? = null

    fun cancelPending() {
        generation++
        currentInvitation = null
        attempts.clear()
        transaction.loadAll().forEach { abandon(it) }
    }

    fun pendingSetups(): List<StagedSetup> = transaction.loadAll()

    sealed interface Outcome {
        data class Activated(val identity: Identity, val nodeName: String = "") : Outcome
        data class ApprovalPending(val nodeName: String) : Outcome
        data class Failed(val code: ErrorCode?, val key: String? = null) : Outcome
    }

    suspend fun resume(origin: String? = null): Outcome? {
        val staged = transaction.load(origin) ?: return null
        return originLocks.getOrPut(staged.origin) { Mutex() }.withLock {
            val current = transaction.load(staged.origin) ?: return@withLock null
            if (clock() >= current.pendingExpiresAtEpochMs) {
                abandon(current)
                return@withLock Outcome.Failed(ErrorCode.INVITATION_EXPIRED)
            }
            activate(current)
        }
    }

    suspend fun run(invitation: SetupUri.Invitation, deviceName: String): Outcome {
        if (currentInvitation != invitation) {
            cancelPending()
            currentInvitation = invitation
        }
        val run = generation
        return originLocks.getOrPut(invitation.origin) { Mutex() }.withLock {
            if (run != generation) Outcome.Failed(ErrorCode.INVITATION_DENIED)
            else runLocked(invitation, deviceName, run)
        }
    }

    private suspend fun runLocked(invitation: SetupUri.Invitation, deviceName: String, run: Long): Outcome {
        val epoch = epochs[invitation.origin] ?: 0L
        // Redemption consumes the invitation. Retry activation with the staged credential while it remains valid.
        val stagedBefore = transaction.load(invitation.origin)
        if (stagedBefore != null && stagedBefore.origin == invitation.origin) {
            if (clock() < stagedBefore.pendingExpiresAtEpochMs) {
                return activate(stagedBefore)
            }
            abandon(stagedBefore)
        }
        val attempt = attempts[invitation.origin]?.takeIf { it.invitation == invitation }
            ?: RedeemAttempt(invitation,deviceName,generatePassword()).also { attempts[invitation.origin] = it }
        val password = attempt.password
        val client = clientFactory?.invoke(invitation.origin, pinOf(invitation), null)
            ?: GatewayClients.pairing(invitation.origin, pinOf(invitation))
        val pairing = try {
            client.pair(
                PairRequest(
                    origin = invitation.origin,
                    invitation = invitation.invitation,
                    deviceName = attempt.deviceName,
                    credentialPassword = password,
                ),
            )
        } catch (e: ClientError) {
            return Outcome.Failed(e.code)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            return Outcome.Failed(null)
        }
        val staged = try {
            if (run != generation || (epochs[invitation.origin] ?: 0L) != epoch) return Outcome.Failed(ErrorCode.INVITATION_DENIED)
            stage(invitation, attempt.deviceName, password, pairing).also { attempts.remove(invitation.origin) }
        } catch (e: Pkcs12.InvalidCredential) {
            return Outcome.Failed(null, MessageKeys.ERROR_CLIENT)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            return Outcome.Failed(null)
        }
        return activate(staged)
    }

    private fun stage(
        invitation: SetupUri.Invitation,
        deviceName: String,
        password: String,
        pairing: PairingResponse,
    ): StagedSetup {
        val credential = Base64.getDecoder().decode(pairing.credential_pkcs12)
        val material = Pkcs12.load(credential, password)
        val fingerprint = Pkcs12.fingerprint(material.certificate)
        if (fingerprint != pairing.certificate_fingerprint.lowercase()) {
            throw Pkcs12.InvalidCredential("the credential is not the certificate that was promised")
        }
        Pkcs12.verifyKeyPair(material)
        val credentialRef = "${invitation.origin}#pending/${java.util.UUID.randomUUID()}"
        vault.store(credentialRef, material)
        val staged = StagedSetup(
            origin = invitation.origin,
            nodeId = invitation.node,
            nodeName = invitation.nodeName,
            deviceName = deviceName,
            certificateFingerprint = fingerprint,
            credentialRef = credentialRef,
            serverPin = pinOf(invitation),
            pendingExpiresAtEpochMs = requireNotNull(parseInstant(pairing.pending_expires_at)) {
                "a pairing expiry the strict decoder accepted is not parseable here"
            },
            createdAtEpochMs = clock(),
        )
        try { transaction.stage(staged) }
        catch (error: Exception) { vault.delete(credentialRef); throw error }
        return staged
    }

    private suspend fun activate(staged: StagedSetup): Outcome {
        val material = vault.load(staged.credentialRef)
        val client = if (material != null) {
            clientFactory?.invoke(staged.origin, staged.serverPin, material)
                ?: GatewayClients.device(staged.origin, material, staged.serverPin)
        } else null
        if (client == null) {
            transaction.clear(staged.origin)
            return Outcome.Failed(null)
        }
        return try {
            client.activate(staged.nodeId)
            if (transaction.load(staged.origin) != staged) return Outcome.Failed(ErrorCode.INVITATION_DENIED)
            if (!promote(staged)) return Outcome.Failed(ErrorCode.INVITATION_DENIED)
            Outcome.Activated(
                Identity(
                    origin = staged.origin,
                    deviceName = staged.deviceName,
                    certFingerprint = staged.certificateFingerprint,
                    credentialRef = staged.credentialRef,
                    serverPin = staged.serverPin,
                    createdAtEpochMs = staged.createdAtEpochMs,
                ),
                nodeName = staged.nodeName,
            )
        } catch (e: ClientError) {
            when (e.code) {
                ErrorCode.APPROVAL_PENDING -> Outcome.ApprovalPending(staged.nodeName)
                ErrorCode.INVITATION_DENIED, ErrorCode.INVITATION_EXPIRED, ErrorCode.UNAUTHORIZED,
                ErrorCode.ACTIVATION_FAILED, ErrorCode.PAIRING_FAILED -> {
                    abandon(staged)
                    Outcome.Failed(e.code)
                }
                else -> Outcome.ApprovalPending(staged.nodeName)
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Outcome.ApprovalPending(staged.nodeName)
        }
    }

    private suspend fun promote(staged: StagedSetup): Boolean {
        val identity = Identity(
            origin = staged.origin,
            deviceName = staged.deviceName,
            certFingerprint = staged.certificateFingerprint,
            credentialRef = staged.credentialRef,
            serverPin = staged.serverPin,
            createdAtEpochMs = staged.createdAtEpochMs,
        )
        var replaced: Identity? = null
        var committed = false
        repository.updateIdentities { known ->
            if (transaction.load(staged.origin) != staged) return@updateIdentities known
            replaced = known.firstOrNull { it.origin == identity.origin }
            transaction.clear(staged.origin)
            committed = true
            if (known.any { it.origin == identity.origin }) known.map { if (it.origin == identity.origin) identity else it }
            else known + identity
        }
        if (committed) replaced?.takeIf { it.credentialRef != identity.credentialRef }?.let { vault.delete(it.credentialRef) }
        return committed
    }

    private fun abandon(staged: StagedSetup) {
        if (transaction.load(staged.origin) != staged) return
        vault.delete(staged.credentialRef)
        transaction.clear(staged.origin)
    }

    fun discardStaged(origin: String): Boolean {
        attempts.remove(origin)
        epochs.compute(origin) { _, previous -> (previous ?: 0L) + 1L }
        val staged = transaction.load(origin) ?: return false
        abandon(staged)
        return true
    }

    private fun pinOf(invitation: SetupUri.Invitation): ServerPin? =
        invitation.serverPin?.let { ServerPin(certFingerprint = it.certFingerprint, publicKeyPin = it.publicKeyPin) }

    companion object {
        fun randomCredentialPassword(): String {
            val bytes = ByteArray(32).also { SecureRandom().nextBytes(it) }
            return Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
        }

        fun parseInstant(value: String): Long? = try {
            java.time.Instant.parse(value).toEpochMilli()
        } catch (e: Exception) {
            null
        }
    }
}
