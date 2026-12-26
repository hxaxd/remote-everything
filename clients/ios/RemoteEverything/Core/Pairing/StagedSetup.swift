import Foundation

struct StagedSetup: Codable, Equatable {
    var schema: Int = 1
    var origin: String
    var nodeID: String
    var nodeName: String
    var deviceName: String
    var certificateFingerprint: String
    var credentialRef: String
    var serverPin: ServerPin?
    var pendingExpiresAt: Date
    var createdAt: Date

    var isExpired: Bool {
        pendingExpiresAt <= Date()
    }
}

final class StagedSetupStore {
    private let directory: URL

    init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func fileURL(origin: String) -> URL {
        directory.appendingPathComponent("\(Digest.originAlias(origin)).json")
    }

    func stage(_ setup: StagedSetup) throws {
        for previous in loadAll() where previous.origin != setup.origin { clear(origin: previous.origin) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(setup)
        try AtomicFile.write(data, to: fileURL(origin: setup.origin))
    }

    func load(origin: String) -> StagedSetup? {
        guard let setup = decode(AtomicFile.read(fileURL(origin: origin))) else { return nil }
        guard setup.origin == origin else { return nil }
        return setup
    }

    func loadAll() -> [StagedSetup] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var setups: [StagedSetup] = []
        for file in files where file.pathExtension == "json" {
            let alias = file.deletingPathExtension().lastPathComponent
            if let setup = decode(AtomicFile.read(file)), Digest.originAlias(setup.origin) == alias {
                setups.append(setup)
            }
        }
        return setups
    }

    func clear(origin: String) {
        AtomicFile.remove(fileURL(origin: origin))
    }

    private func decode(_ data: Data?) -> StagedSetup? {
        guard let data else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let setup = try? decoder.decode(StagedSetup.self, from: data) else { return nil }
        guard setup.schema == 1 else { return nil }
        return setup
    }
}
