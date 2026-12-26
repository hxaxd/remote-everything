package com.remoteeverything.core.api

import com.remoteeverything.core.json.Strict
import com.remoteeverything.core.setup.SetupUri
import com.remoteeverything.core.update.UpdateChecker
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class WireCasesTest {
    private val json = Json { ignoreUnknownKeys = false }
    private val fixtures = File("../../behavior/fixtures")

    @Serializable
    private data class WireCases(val cases: List<WireCase>)

    @Serializable
    private data class WireCase(
        val name: String,
        val kind: String,
        val payload: JsonElement,
        val expect: String,
        val reason: String,
    )

    @Test
    fun `the wire is as strict here as the fixture says`() {
        val document = json.decodeFromString(
            WireCases.serializer(),
            File(fixtures, "wire-cases.json").readText(Charsets.UTF_8),
        )
        assertTrue(document.cases.isNotEmpty())
        var exercised = 0
        for (case in document.cases) {
            val accepted = runCatching { decode(case.kind, case.payload.toString()) }.isSuccess
            when (case.expect) {
                "accept" -> assertTrue("${case.name}: ${case.reason}", accepted)
                "reject" -> assertFalse("${case.name}: ${case.reason}", accepted)
                else -> error("unknown expectation in ${case.name}")
            }
            exercised += 1
        }
        assertTrue("expected at least the fixture's cases to run", exercised == document.cases.size)
    }

    private fun decode(kind: String, text: String) {
        when (kind) {
            "nodes" -> json.decodeFromString(NodesResponse.serializer(), text).also { Wire.validateNodes(it) }
            "catalog", "apps" -> json.decodeFromString(CatalogResponse.serializer(), text).also { Wire.validateCatalog(it) }
            "control" -> json.decodeFromString(ControlResponse.serializer(), text).also { Wire.validateControl(it) }
            "pairing" -> json.decodeFromString(PairingResponse.serializer(), text).also { Wire.validatePairing(it) }
            "error" -> json.decodeFromString(ErrorResponse.serializer(), text).also { Wire.validateError(it) }
            "activation" -> decodeActivation(text)
            "release" -> decodeRelease(text)
            "setup" -> {
                val uri = json.decodeFromString(JsonObject.serializer(), text)["uri"]?.jsonPrimitive?.content
                    ?: error("setup case needs a uri")
                SetupUri.parse(uri)
            }
            else -> error("unknown wire kind $kind")
        }
    }

    private fun decodeActivation(text: String) {
        val asCatalog = runCatching {
            json.decodeFromString(CatalogResponse.serializer(), text).also { Wire.validateCatalog(it) }
        }
        if (asCatalog.isSuccess) return
        json.decodeFromString(ErrorResponse.serializer(), text).also { Wire.validateError(it) }
    }

    private fun decodeRelease(text: String) {
        val manifest = json.decodeFromString(UpdateChecker.ReleaseManifest.serializer(), text)
        Strict.validateRelease(
            manifest.schema,
            manifest.versionName,
            manifest.buildNumber,
            manifest.protocolVersion,
            setOf("androidSdk", "ios", "harmonyApi"),
        )
    }
}
