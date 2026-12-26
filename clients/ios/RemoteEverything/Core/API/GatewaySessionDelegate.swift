import Foundation

enum ActivationOutcome: Equatable {
    case approved(CatalogResponse)
    case pendingApproval
}

final class GatewaySessionDelegate: NSObject, URLSessionTaskDelegate {
    private let handler: GatewayChallengeHandler

    init(handler: GatewayChallengeHandler) {
        self.handler = handler
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        handler.respond(to: challenge, completionHandler: completionHandler)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        handler.respond(to: challenge, completionHandler: completionHandler)
    }

    // Following a redirect could present the client credential to another origin.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
