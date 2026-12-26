package com.remoteeverything.core.pairing

import com.remoteeverything.core.model.ServerPin
import com.remoteeverything.core.store.AtomicFile
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.builtins.ListSerializer
import java.io.File

@Serializable
data class StagedSetup(
    val schema: Int = 1,
    val origin: String,
    val nodeId: String,
    val nodeName: String,
    val deviceName: String,
    val certificateFingerprint: String,
    val credentialRef: String,
    val serverPin: ServerPin? = null,
    val pendingExpiresAtEpochMs: Long,
    val createdAtEpochMs: Long,
)

class StagedSetupStore(private val file: File) {
    private val json = Json { ignoreUnknownKeys = false }

    @Synchronized
    fun stage(staged: StagedSetup) {
        save(listOf(staged))
    }

    @Synchronized
    fun loadAll(): List<StagedSetup> {
        val bytes = AtomicFile.read(file) ?: return emptyList()
        return try {
            json.decodeFromString(ListSerializer(StagedSetup.serializer()), bytes.toString(Charsets.UTF_8))
                .also { records -> require(records.all { it.schema == 1 } && records.map { it.origin }.distinct().size == records.size) }
        } catch (e: Exception) {
            emptyList()
        }
    }

    fun load(origin: String? = null): StagedSetup? = loadAll().firstOrNull { origin == null || it.origin == origin }

    fun resume(nowEpochMs: Long, origin: String? = null): StagedSetup? {
        val staged = load(origin) ?: return null
        if (nowEpochMs >= staged.pendingExpiresAtEpochMs) {
            clear(staged.origin)
            return null
        }
        return staged
    }

    @Synchronized
    fun clear(origin: String? = null) {
        if (origin != null) { save(loadAll().filterNot { it.origin == origin }); return }
        if (file.exists()) {
            AtomicFile.delete(file)
        }
    }

    private fun save(records: List<StagedSetup>) {
        if (records.isEmpty()) { clear(); return }
        AtomicFile.write(file, json.encodeToString(ListSerializer(StagedSetup.serializer()), records).toByteArray(Charsets.UTF_8))
    }
}

typealias SetupTransaction = StagedSetupStore
