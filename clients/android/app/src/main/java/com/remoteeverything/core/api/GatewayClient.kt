package com.remoteeverything.core.api

import com.remoteeverything.core.identity.IdentityVault
import com.remoteeverything.core.identity.Pkcs12
import com.remoteeverything.core.model.ServerPin

interface GatewayClient {
    val origin: String

    suspend fun pair(request: PairRequest): PairingResponse

    suspend fun activate(nodeId: String): CatalogResponse

    suspend fun nodes(): NodesResponse

    suspend fun catalog(nodeId: String): CatalogResponse

    suspend fun status(nodeId: String, appId: String): ControlResponse

    suspend fun start(nodeId: String, appId: String): ControlResponse

    suspend fun stop(nodeId: String, appId: String): ControlResponse

    suspend fun open(nodeId: String, appId: String): String
}

data class PairRequest(
    val origin: String,
    val invitation: String,
    val deviceName: String,
    val credentialPassword: String,
)

object GatewayClients {
    fun pairing(origin: String, serverPin: ServerPin?): GatewayClient =
        OkHttpGatewayClient(origin, material = null, serverPin = serverPin)

    fun device(origin: String, material: Pkcs12.Material, serverPin: ServerPin?): GatewayClient =
        OkHttpGatewayClient(origin, material = material, serverPin = serverPin)

    fun device(origin: String, vault: IdentityVault, serverPin: ServerPin?): GatewayClient? {
        val material = vault.load(origin) ?: return null
        return device(origin, material, serverPin)
    }

    fun rawTransport(origin: String, material: Pkcs12.Material, serverPin: ServerPin?): okhttp3.OkHttpClient =
        gatewayOkHttpClient(origin, material, serverPin, followRedirects = true, readTimeoutSeconds = 600)
}
