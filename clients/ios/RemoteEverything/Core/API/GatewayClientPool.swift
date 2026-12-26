import Foundation

// Keep the connection pool across polls to reuse authenticated TLS sessions.
final class GatewayClientPool {
    private var clients: [String: GatewayClient] = [:]
    private var deviceIdentities: [String: Identity] = [:]
    private var deviceVersions: [String: Int] = [:]
    private var pairingClients: [String: (pin: ServerPin?, client: GatewayClient)] = [:]

    func deviceClient(for identity: Identity, vault: IdentityVault) -> GatewayClient? {
        if deviceIdentities[identity.origin] == identity, deviceVersions[identity.origin] == vault.version(aliasRef:identity.credentialRef), let existing = clients[identity.origin] { return existing }
        guard let credential = vault.prepare(aliasRef: identity.credentialRef) else { return nil }
        let client = GatewayClient(origin: identity.origin, credential: credential, pin: identity.serverPin)
        clients[identity.origin] = client
        deviceIdentities[identity.origin] = identity
        deviceVersions[identity.origin] = vault.version(aliasRef:identity.credentialRef)
        return client
    }

    func pairingClient(origin: String, pin: ServerPin?) -> GatewayClient {
        if let existing = pairingClients[origin], existing.pin == pin { return existing.client }
        let client = GatewayClient(origin: origin, credential: nil, pin: pin)
        pairingClients[origin] = (pin, client)
        return client
    }

    func drop(origin: String) {
        _ = clients.removeValue(forKey: origin)
        deviceIdentities.removeValue(forKey: origin)
        deviceVersions.removeValue(forKey:origin)
        pairingClients.removeValue(forKey: origin)
    }
}
