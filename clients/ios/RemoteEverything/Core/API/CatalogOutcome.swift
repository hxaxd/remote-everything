import Foundation

enum CatalogOutcome: Equatable {
    case apps([AppInfo])
    case offline
    case unauthorized
    case gatewayTrouble

    static func forAnswer(_ response: CatalogResponse) -> CatalogOutcome {
        guard response.computerConnected else { return .offline }
        return .apps(response.applicationInfos)
    }

    static func forRefusal(_ error: ClientError) -> CatalogOutcome {
        switch error.code {
        case .unauthorized, .nodeRequired, .nodeNotFound:
            return .unauthorized
        case .computerOffline:
            return .offline
        default:
            return .gatewayTrouble
        }
    }
}
