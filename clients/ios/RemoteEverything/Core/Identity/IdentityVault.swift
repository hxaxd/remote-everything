import Foundation
import Security

// Keep pending credentials separate so cancellation leaves the active identity intact. The cache is main-thread only.
final class IdentityVault {
    enum Failure: Error, Equatable {
        case missingCredential
        case unusableCredential
    }

    private let keychain: CredentialStorage
    private var imported: [String: DeviceCredential] = [:]
    private var versions: [String: Int] = [:]
    func version(origin: String) -> Int { versions[Self.alias(forOrigin:origin),default:0] }
    func version(aliasRef: String) -> Int { versions[aliasRef, default: 0] }

    init(keychain: CredentialStorage = KeychainCredentialStore()) {
        self.keychain = keychain
    }

    static func alias(forOrigin origin: String) -> String {
        Digest.originAlias(origin)
    }

    @discardableResult
    func store(origin: String, pkcs12: Data, password: String) throws -> String {
        let alias = IdentityVault.alias(forOrigin: origin)
        try keychain.store(alias: alias, pkcs12: pkcs12, password: password)
        versions[alias,default:0] += 1
        _ = imported.removeValue(forKey: alias)
        return alias
    }

    func hasCredential(origin: String) -> Bool {
        keychain.exists(alias: IdentityVault.alias(forOrigin: origin))
    }
    func hasCredential(aliasRef: String) -> Bool { keychain.exists(alias: aliasRef) }

    func storePending(pkcs12: Data, password: String) throws -> String {
        let alias = "pending-" + UUID().uuidString
        try keychain.store(alias: alias, pkcs12: pkcs12, password: password)
        return alias
    }

    func credential(origin: String) throws -> DeviceCredential {
        try credential(aliasRef: IdentityVault.alias(forOrigin: origin))
    }

    func credential(aliasRef alias: String) throws -> DeviceCredential {
        if let cached = imported[alias] { return cached }
        guard let record = keychain.load(alias: alias) else { throw Failure.missingCredential }
        do {
            let material = try CredentialMaterial.importPKCS12(record.pkcs12, password: record.password)
            let credential = material.credential
            imported[alias] = credential
            return credential
        } catch {
            throw Failure.unusableCredential
        }
    }

    @discardableResult
    func prepare(origin: String) -> DeviceCredential? {
        do {
            return try credential(origin: origin)
        } catch {
            return nil
        }
    }
    func prepare(aliasRef: String) -> DeviceCredential? { try? credential(aliasRef: aliasRef) }

    func forget(origin: String) {
        let alias = IdentityVault.alias(forOrigin: origin)
        versions[alias,default:0] += 1
        keychain.delete(alias: alias)
        _ = imported.removeValue(forKey: alias)
    }

    func forget(aliasRef: String) {
        versions[aliasRef,default:0] += 1
        keychain.delete(alias: aliasRef)
        _ = imported.removeValue(forKey: aliasRef)
    }
}
