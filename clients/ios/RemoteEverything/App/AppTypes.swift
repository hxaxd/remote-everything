import Foundation

enum AppRoute: Hashable {
    case node(String)
}

struct PresentedApplication: Identifiable {
    let nodeID: String
    let appID: String

    var id: String { "\(nodeID)/\(appID)" }
}

enum CatalogState: Equatable {
    case loading
    case ready([AppInfo])
    case offline
    case unauthorized
    case unreachable
    case refused(ClientError)

    var applications: [AppInfo] {
        if case .ready(let apps) = self { return apps }
        return []
    }
}

enum Notice: Equatable, Identifiable {
    case busy
    case appGone
    case stopFailed
    case controlFailed
    case network
    case nodeGone
    case invitationExpired
    case credentialLost(String)

    var id: String {
        switch self {
        case .busy: return "busy"
        case .appGone: return "appGone"
        case .stopFailed: return "stopFailed"
        case .controlFailed: return "controlFailed"
        case .network: return "network"
        case .nodeGone: return "nodeGone"
        case .invitationExpired: return "invitationExpired"
        case .credentialLost(let origin): return "credentialLost-\(origin)"
        }
    }
}

enum PairingPhase: Equatable {
    case idle
    case pairing
    case waitingApproval(StagedSetup)
    case failed(PairingFailure)
}

enum PairingFailure: Equatable {
    case refusal(ClientError)
    case network
    case client
}

enum UpdateState: Equatable {
    case idle
    case checking
    case result(UpdateResult)
}

struct WebTarget {
    let gatewayOrigin: String
    let url: URL
    let handler: GatewayChallengeHandler
    let isPrivate: Bool
}
