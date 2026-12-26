package com.remoteeverything.core.api

import com.remoteeverything.core.identity.IdentityVault
import com.remoteeverything.core.model.Identity
import com.remoteeverything.core.model.ServerPin
import com.remoteeverything.core.identity.Pkcs12

class GatewayClientPool {
    private data class Device(val fingerprint: String, val ref: String, val pin: ServerPin?, val client: GatewayClient)
    private data class PairingKey(val origin: String, val pin: ServerPin?)
    private val clients = mutableMapOf<String, Device>()
    private val pairing = mutableMapOf<PairingKey, GatewayClient>()

    @Synchronized
    fun deviceClient(identity: Identity, vault: IdentityVault): GatewayClient? {
        val material = vault.load(identity.credentialRef) ?: run {
            clients.remove(identity.origin)
            return null
        }
        val fingerprint = Pkcs12.fingerprint(material.certificate)
        clients[identity.origin]?.takeIf { it.fingerprint == fingerprint && it.ref == identity.credentialRef && it.pin == identity.serverPin }?.let { return it.client }
        val client = GatewayClients.device(identity.origin, material, identity.serverPin)
        clients[identity.origin] = Device(fingerprint, identity.credentialRef, identity.serverPin, client)
        return client
    }

    @Synchronized
    fun pairingClient(origin: String, pin: ServerPin?): GatewayClient {
        pairing.keys.removeAll { it.origin == origin && it.pin != pin }
        return pairing.getOrPut(PairingKey(origin, pin)) { GatewayClients.pairing(origin, pin) }
    }

    @Synchronized
    fun drop(origin: String) {
        clients.remove(origin)
        pairing.keys.removeAll { it.origin == origin }
    }
}
