import Foundation
import Security

// One Keychain item keeps the PKCS#12 and its password in sync.
protocol CredentialStorage {
    func store(alias: String, pkcs12: Data, password: String) throws
    func load(alias: String) -> (pkcs12: Data, password: String)?
    func exists(alias: String) -> Bool
    func delete(alias: String)
}

final class KeychainCredentialStore: CredentialStorage {
    enum Failure: Error, Equatable {
        case writeFailed(OSStatus)
        case malformedRecord
    }

    private struct Record: Codable {
        var schema: Int
        var password: String
        var pkcs12: String
    }

    private let service: String
    private let label: String

    init(service: String = "com.remoteeverything.credential") {
        self.service = service
        self.label = "Remote Everything device credential"
    }

    func store(alias: String, pkcs12: Data, password: String) throws {
        let record = Record(schema: 1, password: password, pkcs12: pkcs12.base64EncodedString())
        let encoder = JSONEncoder()
        guard let payload = try? encoder.encode(record) else { throw Failure.malformedRecord }

        delete(alias: alias)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: alias,
            kSecAttrLabel as String: label,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: payload,
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure.writeFailed(status) }
    }

    func load(alias: String) -> (pkcs12: Data, password: String)? {
        guard let payload = loadPayload(alias: alias) else { return nil }
        let decoder = JSONDecoder()
        guard let record = try? decoder.decode(Record.self, from: payload), record.schema == 1,
              let pkcs12 = Data(base64Encoded: record.pkcs12)
        else { return nil }
        return (pkcs12, record.password)
    }

    func exists(alias: String) -> Bool {
        loadPayload(alias: alias) != nil
    }

    func delete(alias: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: alias,
        ]
        _ = SecItemDelete(query as CFDictionary)
    }

    private func loadPayload(alias: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: alias,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let payload = item as? Data else { return nil }
        return payload
    }
}
