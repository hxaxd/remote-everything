import Foundation

@MainActor
final class PairingService {
    // Redemption can be retried with the same device name and password while the invitation is single-use.
    final class Attempt {
        let invitation: SetupURI.Invitation
        let deviceName: String
        let credentialPassword: String

        init(invitation: SetupURI.Invitation, deviceName: String) {
            self.invitation = invitation
            self.deviceName = deviceName
            self.credentialPassword = PairingService.makeCredentialPassword()
        }
    }

    enum Outcome: Equatable {
        case approved(identity: Identity, catalog: CatalogResponse)
        case pendingApproval(staged: StagedSetup)
    }

    private let vault: IdentityVault
    private let stages: StagedSetupStore
    private let store: ClientStore
    private let makeClient: (String, DeviceCredential?, ServerPin?) -> GatewayClient
    private var generation = 0
    private var currentAttempt: Attempt?

    func cancelPending() {
        generation += 1
        currentAttempt = nil
        for staged in stages.loadAll() { discard(staged) }
    }

    init(
        vault: IdentityVault,
        stages: StagedSetupStore,
        store: ClientStore,
        makeClient: @escaping (String, DeviceCredential?, ServerPin?) -> GatewayClient
    ) {
        self.vault = vault
        self.stages = stages
        self.store = store
        self.makeClient = makeClient
    }

    func run(_ attempt: Attempt) async throws -> Outcome {
        if currentAttempt !== attempt { cancelPending(); currentAttempt = attempt }
        let generation = self.generation
        let origin = attempt.invitation.origin
        if let staged = stages.load(origin: origin) {
            if !staged.isExpired { return try await resume(staged) }
            discard(staged)
        }
        let version = vault.version(origin:origin)
        let deviceName = attempt.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SetupURI.isValidNodeName(deviceName) else { throw ClientError(.invalidDeviceName) }

        let client = makeClient(origin, nil, attempt.invitation.serverPin)
        let response = try await client.pair(
            invitation: attempt.invitation.invitation,
            deviceName: deviceName,
            credentialPassword: attempt.credentialPassword
        )
        guard self.generation == generation, vault.version(origin:origin) == version else { throw CancellationError() }

        guard let pkcs12 = Data(base64Encoded: response.credentialPKCS12) else {
            throw ClientError(.pairingFailed)
        }
        let imported = try importCredential(pkcs12: pkcs12, password: attempt.credentialPassword)
        try CredentialMaterial.verifyFingerprint(imported, expected: response.certificateFingerprint)
        try CredentialMaterial.verifyKeyPair(imported)

        let credentialRef = try vault.storePending(
            pkcs12: pkcs12,
            password: attempt.credentialPassword
        )

        let staged = StagedSetup(
            origin: origin,
            nodeID: attempt.invitation.node,
            nodeName: attempt.invitation.nodeName,
            deviceName: deviceName,
            certificateFingerprint: response.certificateFingerprint,
            credentialRef: credentialRef,
            serverPin: attempt.invitation.serverPin,
            pendingExpiresAt: response.pendingExpiresAt,
            createdAt: Date()
        )
        do { try stages.stage(staged) }
        catch { vault.forget(aliasRef: credentialRef); throw error }

        return try await activate(staged, credential: imported.credential)
    }

    func activate(_ staged: StagedSetup, credential: DeviceCredential) async throws -> Outcome {
        let client = makeClient(staged.origin, credential, staged.serverPin)
        do {
            let answer = try await client.activate(nodeID: staged.nodeID)
            guard stages.load(origin:staged.origin) == staged else { throw CancellationError() }
            switch answer {
            case .pendingApproval:
                return .pendingApproval(staged: staged)
            case .approved(let catalog):
                guard stages.load(origin: staged.origin) == staged else { throw CancellationError() }
                let identity = Identity(
                    origin: staged.origin,
                    deviceName: staged.deviceName,
                    certFingerprint: staged.certificateFingerprint,
                    credentialRef: staged.credentialRef,
                    serverPin: staged.serverPin,
                    createdAt: staged.createdAt
                )
                var identities = store.loadIdentities()
                let previous = identities.first { $0.origin == identity.origin }
                if let index = identities.firstIndex(where: { $0.origin == identity.origin }) {
                    identities[index] = identity
                } else {
                    identities.append(identity)
                }
                store.saveIdentities(identities)
                stages.clear(origin: staged.origin)
                if let previous, previous.credentialRef != identity.credentialRef {
                    vault.forget(aliasRef: previous.credentialRef)
                }
                return .approved(identity: identity, catalog: catalog)
            }
        } catch let error as ClientError {
            if PairingCoordinator.endsTheAttempt(error.code) {
                discard(staged)
            }
            throw error
        }
    }

    /// An interrupted activation resumes with the staged credential because redemption consumes the invitation.
    func resume(_ staged: StagedSetup) async throws -> Outcome {
        guard !staged.isExpired else {
            discard(staged)
            throw ClientError(.invitationExpired)
        }
        let credential = try vault.credential(aliasRef: staged.credentialRef)
        return try await activate(staged, credential: credential)
    }

    func reconcileStages() -> (resumable: [StagedSetup], dropped: [StagedSetup]) {
        var resumable: [StagedSetup] = []
        var dropped: [StagedSetup] = []
        for staged in stages.loadAll() {
            if staged.isExpired || !vault.hasCredential(aliasRef: staged.credentialRef) {
                stages.clear(origin: staged.origin)
                dropped.append(staged)
            } else {
                resumable.append(staged)
            }
        }
        return (resumable, dropped)
    }

    @discardableResult
    func discard(_ staged: StagedSetup) -> Bool {
        guard stages.load(origin: staged.origin) == staged else { return false }
        stages.clear(origin: staged.origin)
        vault.forget(aliasRef: staged.credentialRef)
        return true
    }

    func staged(origin: String) -> StagedSetup? { stages.load(origin: origin) }
    func isCurrentIdentity(_ identity: Identity) -> Bool { store.loadIdentities().contains(identity) }

    nonisolated static func makeCredentialPassword() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        for index in bytes.indices {
            bytes[index] = UInt8.random(in: UInt8.min...UInt8.max)
        }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    nonisolated static func endsTheAttempt(_ code: ErrorCode) -> Bool {
        switch code {
        case .invitationExpired, .invitationDenied, .activationFailed, .pairingFailed, .unauthorized:
            return true
        default:
            return false
        }
    }

    private func importCredential(pkcs12: Data, password: String) throws -> CredentialMaterial.Imported {
        do {
            return try CredentialMaterial.importPKCS12(pkcs12, password: password)
        } catch {
            throw ClientError(.pairingFailed)
        }
    }
}

typealias PairingCoordinator = PairingService
