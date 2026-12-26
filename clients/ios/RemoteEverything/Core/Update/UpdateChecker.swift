import Foundation

enum AppVersion {
    static let protocolVersion = 1

    static var versionName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    static var buildNumber: Int {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return 0 }
        return Int(raw) ?? 0
    }
}

enum UpdateResult: Equatable {
    case upToDate
    case available(versionName: String, buildNumber: Int)
    // A protocol change requires pairing again.
    case protocolChanged(protocolVersion: Int)
    case unreachable
}

final class UpdateChecker {
    static var manifestURLString: String {
        #if DEBUG
        if let override = ProcessInfo.processInfo.environment["RE_UPDATE_MANIFEST_URL"], !override.isEmpty {
            return override
        }
        #endif
        return "https://raw.githubusercontent.com/hxaxd/remote-everything/main/clients/release.json"
    }

    private let session: URLSession
    private let manifestURLString: String

    init(session: URLSession? = nil, manifestURLString: String = UpdateChecker.manifestURLString) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = Cadence.requestTimeout
            configuration.timeoutIntervalForResource = Cadence.requestTimeout * 2
            configuration.waitsForConnectivity = false
            self.session = URLSession(configuration: configuration)
        }
        self.manifestURLString = manifestURLString
    }

    func check(currentBuildNumber: Int, currentProtocolVersion: Int) async -> UpdateResult {
        guard let url = URL(string: manifestURLString) else { return .unreachable }
        var request = URLRequest(url: url)
        request.timeoutInterval = Cadence.requestTimeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request) else { return .unreachable }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return .unreachable }
        guard let manifest = try? JSONDecoder().decode(ReleaseManifest.self, from: data) else { return .unreachable }

        if manifest.protocolVersion != currentProtocolVersion {
            return .protocolChanged(protocolVersion: manifest.protocolVersion)
        }
        if manifest.buildNumber > currentBuildNumber {
            return .available(versionName: manifest.versionName, buildNumber: manifest.buildNumber)
        }
        return .upToDate
    }
}
