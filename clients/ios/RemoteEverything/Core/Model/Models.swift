import Foundation
import Security

struct Identity: Codable, Equatable, Identifiable {
    var origin: String
    var deviceName: String
    var certFingerprint: String
    var credentialRef: String
    var serverPin: ServerPin?
    var createdAt: Date

    var id: String { origin }
}

struct ServerPin: Codable, Equatable {
    var certFingerprint: String
    var publicKeyPin: String
}

struct Node: Identifiable, Equatable {
    var id: String
    var name: String
    var paths: [Path]
}

struct Path: Equatable {
    var origin: String
    var reachable: Bool?
    var latencyMs: Int?
    var isPrivate: Bool
    var lastCheckedAt: Date?
    var link: LinkKind

    init(
        origin: String,
        reachable: Bool? = nil,
        latencyMs: Int? = nil,
        isPrivate: Bool,
        lastCheckedAt: Date? = nil,
        link: LinkKind? = nil
    ) {
        self.origin = origin
        self.reachable = reachable
        self.latencyMs = latencyMs
        self.isPrivate = isPrivate
        self.lastCheckedAt = lastCheckedAt
        self.link = link ?? (isPrivate ? .local : .tunnel)
    }
}

enum LinkKind: String, Equatable {
    case local
    case tunnel
}

enum NodeStatus: Equatable {
    case unknown
    case onlineLan
    case onlineTunnel
    case offline
    case pendingApproval

    var isOnline: Bool {
        self == .onlineLan || self == .onlineTunnel
    }
}

enum AppState: String, Codable, Equatable {
    case ready
    case starting
    case stopping
    case stopped
    var isSteady: Bool {
        self == .ready || self == .stopped
    }
}

enum Language: String, Codable, CaseIterable, Identifiable {
    case system
    case zh
    case en

    var id: String { rawValue }

    var resolved: Language {
        switch self {
        case .system: return Language.systemResolved
        case .zh, .en: return self
        }
    }

    static var systemResolved: Language {
        resolveSystemLanguage(SystemLanguage.preferred)
    }

    static func resolveSystemLanguage(_ preferred: [String]) -> Language {
        for item in preferred {
            let tag = item.lowercased()
            if tag.hasPrefix("zh") { return .zh }
            if tag.hasPrefix("en") { return .en }
        }
        return .en
    }
}

// An app override also changes Locale.preferredLanguages. Capture the system setting first.
enum SystemLanguage {
    private static var captured: [String] = Locale.preferredLanguages
    static var preferred: [String] { captured }

    static func recapture() {
        UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        captured = Locale.preferredLanguages
    }
}

enum Appearance: String, Codable, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }
}

struct ClientSettings: Codable, Equatable {
    var language: Language = .system
    var appearance: Appearance = .system
}

struct AppInfo: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var description: String
    var icon: String
    var accent: String
    var launchFragment: String
    var enabled: Bool
    var running: Bool
    var code: AppState
}

enum ErrorCode: String, Codable, Equatable, CaseIterable {
    case nodeRequired = "node_required"
    case unauthorized
    case invitationDenied = "invitation_denied"
    case invitationExpired = "invitation_expired"
    case approvalPending = "approval_pending"
    case nodeNotFound = "node_not_found"
    case appNotFound = "app_not_found"
    case notFound = "not_found"
    case forbidden
    case computerOffline = "computer_offline"
    case activationFailed = "activation_failed"
    case invalidDeviceName = "invalid_device_name"
    case invalidCredentialPassword = "invalid_credential_password"
    case invalidBody = "invalid_body"
    case invalidJson = "invalid_json"
    case rateLimited = "rate_limited"
    case serverBusy = "server_busy"
    case pairingFailed = "pairing_failed"
    case internalError = "internal_error"
}

struct ClientError: Error, Equatable, CustomStringConvertible {
    let code: ErrorCode
    let httpStatus: Int?

    init(_ code: ErrorCode, httpStatus: Int? = nil) {
        self.code = code
        self.httpStatus = httpStatus
    }

    var description: String {
        "ClientError: refused: \(code.rawValue.uppercased())"
    }
}

struct NetworkFailure: Error, CustomStringConvertible {
    let underlying: Error?

    init(_ underlying: Error? = nil) {
        self.underlying = underlying
    }

    var description: String {
        if let underlying {
            return "NetworkFailure: \(underlying)"
        }
        return "NetworkFailure"
    }
}

struct UnreadableAnswer: Error, CustomStringConvertible, Equatable {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var description: String {
        message
    }
}

enum IdentityCondition: Equatable {
    case ok
    case unauthorized
    case needsPairing
    case unreachable
}

struct DeviceCredential {
    let identity: SecIdentity
    let certificates: [SecCertificate]
}
