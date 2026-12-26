import Foundation

final class GatewayClient {
    enum Paths {
        static let pair = "/__remote_everything_pair"
        static let activate = "/__remote_everything_activate"
        static let nodes = "/__remote_everything/nodes"
        static let apps = "/__remote_everything/apps"
        static func status(_ id: String) -> String { "/__remote_everything/apps/\(id)/status" }
        static func start(_ id: String) -> String { "/__remote_everything/apps/\(id)/start" }
        static func stop(_ id: String) -> String { "/__remote_everything/apps/\(id)/stop" }
        static func open(_ id: String) -> String { "/__remote_everything/open/\(id)" }
    }

    static let nodeHeader = "X-Remote-Everything-Node"
    static let stopTimeout: TimeInterval = 30

    let origin: String
    let originURL: URL
    let handler: GatewayChallengeHandler

    private let session: URLSession
    private let sessionDelegate: GatewaySessionDelegate

    init(origin: String, credential: DeviceCredential?, pin: ServerPin?, configuration: URLSessionConfiguration = .ephemeral) {
        self.origin = origin
        self.originURL = GatewayClient.url(forOrigin: origin)
        let handler = GatewayChallengeHandler(gatewayOrigin: origin, pin: pin, credential: credential)
        self.handler = handler
        self.sessionDelegate = GatewaySessionDelegate(handler: handler)

        configuration.timeoutIntervalForRequest = Cadence.requestTimeout
        configuration.timeoutIntervalForResource = max(Cadence.requestTimeout * 2, Self.stopTimeout)
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        self.session = URLSession(
            configuration: configuration,
            delegate: sessionDelegate,
            delegateQueue: nil
        )
    }

    deinit {
        session.invalidateAndCancel()
    }

    func pair(invitation: String, deviceName: String, credentialPassword: String) async throws -> PairingResponse {
        let body = PairingRequest(deviceName: deviceName, credentialPassword: credentialPassword)
        var request = try makeRequest(method: "POST", path: Paths.pair, nodeID: nil, timeout: Cadence.requestTimeout)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Invitation \(invitation)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await perform(request)
        switch response.statusCode {
        case 200:
            return try decode(PairingResponse.self, from: data)
        default:
            throw try refusal(from: data, status: response.statusCode)
        }
    }

    func activate(nodeID: String) async throws -> ActivationOutcome {
        let request = try makeRequest(method: "POST", path: Paths.activate, nodeID: nodeID, timeout: Cadence.requestTimeout)
        let (data, response) = try await perform(request)
        switch response.statusCode {
        case 200:
            let catalog = try decode(CatalogResponse.self, from: data)
            guard catalog.computerConnected, catalog.code == .ready else {
                throw ClientError(.internalError, httpStatus: response.statusCode)
            }
            return .approved(catalog)
        case 202:
            let refusal = try refusal(from: data, status: 202)
            if refusal.code == .approvalPending { return .pendingApproval }
            throw UnreadableAnswer("invalid pending activation answer")
        default:
            throw try refusal(from: data, status: response.statusCode)
        }
    }

    func nodes(timeout: TimeInterval = Cadence.requestTimeout) async throws -> NodesResponse {
        let request = try makeRequest(method: "GET", path: Paths.nodes, nodeID: nil, timeout: timeout)
        let (data, response) = try await perform(request)
        guard response.statusCode == 200 else { throw try refusal(from: data, status: response.statusCode) }
        return try decode(NodesResponse.self, from: data)
    }

    func catalog(nodeID: String) async throws -> CatalogResponse {
        let request = try makeRequest(method: "GET", path: Paths.apps, nodeID: nodeID, timeout: Cadence.requestTimeout)
        let (data, response) = try await perform(request)
        guard response.statusCode == 200 else { throw try refusal(from: data, status: response.statusCode) }
        return try decode(CatalogResponse.self, from: data)
    }

    func status(nodeID: String, appID: String, timeout: TimeInterval = Cadence.requestTimeout) async throws -> ControlResponse {
        let request = try makeRequest(method: "GET", path: Paths.status(appID), nodeID: nodeID, timeout: timeout)
        return try await control(request)
    }

    func start(nodeID: String, appID: String) async throws -> ControlResponse {
        let request = try makeRequest(method: "POST", path: Paths.start(appID), nodeID: nodeID, timeout: Cadence.requestTimeout)
        return try await control(request)
    }

    func stop(nodeID: String, appID: String) async throws -> ControlResponse {
        let request = try makeRequest(method: "POST", path: Paths.stop(appID), nodeID: nodeID, timeout: Self.stopTimeout)
        return try await control(request)
    }

    func open(nodeID: String, appID: String) async throws -> URL {
        let request = try makeRequest(method: "GET", path: Paths.open(appID), nodeID: nodeID, timeout: Cadence.requestTimeout)
        let (data, response) = try await perform(request)
        switch response.statusCode {
        case 300...399:
            guard let location = response.value(forHTTPHeaderField: "Location") else {
                throw ClientError(.internalError, httpStatus: response.statusCode)
            }
            guard let url = URL(string: location, relativeTo: originURL)?.absoluteURL else {
                throw ClientError(.internalError, httpStatus: response.statusCode)
            }
            return url
        case 200:
            throw ClientError(.internalError, httpStatus: 200)
        default:
            throw try refusal(from: data, status: response.statusCode)
        }
    }

    private static func url(forOrigin origin: String) -> URL {
        URL(string: origin) ?? URL(fileURLWithPath: "/")
    }

    private func makeRequest(method: String, path: String, nodeID: String?, timeout: TimeInterval) throws -> URLRequest {
        guard let url = URL(string: path, relativeTo: originURL)?.absoluteURL else {
            throw NetworkFailure(nil)
        }
        guard handler.isGatewayHost(url.host ?? "") else { throw NetworkFailure(nil) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let nodeID {
            request.setValue(nodeID, forHTTPHeaderField: GatewayClient.nodeHeader)
        }
        return request
    }

    private func control(_ request: URLRequest) async throws -> ControlResponse {
        let (data, response) = try await perform(request)
        guard response.statusCode == 200 else { throw try refusal(from: data, status: response.statusCode) }
        return try decode(ControlResponse.self, from: data)
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw NetworkFailure(nil) }
            return (data, http)
        } catch let failure as ClientError {
            throw failure
        } catch let error as DecodingError {
            throw error
        } catch {
            throw NetworkFailure(error)
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        guard String(data:data,encoding:.utf8) != nil else { throw UnreadableAnswer("invalid response encoding") }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw UnreadableAnswer("the gateway answered a body this client does not understand")
        }
    }

    private func refusal(from data: Data, status: Int) throws -> ClientError {
        guard String(data:data,encoding:.utf8) != nil else { throw UnreadableAnswer("invalid response encoding") }
        guard let body = try? JSONDecoder().decode(ErrorResponse.self, from: data) else {
            throw UnreadableAnswer("HTTP \(status) without a refusal this client can read")
        }
        return ClientError(body.code, httpStatus: status)
    }

    static func code(forStatus status: Int) -> ErrorCode {
        switch status {
        case 400: return .invalidBody
        case 401: return .unauthorized
        case 403: return .forbidden
        case 404: return .notFound
        case 429: return .rateLimited
        case 503: return .serverBusy
        default: return .internalError
        }
    }
}
