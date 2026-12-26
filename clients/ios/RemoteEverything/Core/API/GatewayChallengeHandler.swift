import Foundation

/// Pairing, navigation, and downloads must apply the same certificate and host checks.
final class GatewayChallengeHandler {
    struct Answer {
        let disposition: URLSession.AuthChallengeDisposition
        let credential: URLCredential?
    }

    let gatewayHost: String
    let pin: ServerPin?
    let credential: DeviceCredential?

    init(gatewayOrigin: String, pin: ServerPin?, credential: DeviceCredential?) {
        self.gatewayHost = GatewayChallengeHandler.host(ofOrigin: gatewayOrigin)
        self.pin = pin
        self.credential = credential
    }

    static func host(ofOrigin origin: String) -> String {
        var value = origin
        if let schemeRange = value.range(of: "://") {
            value = String(value[schemeRange.upperBound...])
        }
        if let slash = value.firstIndex(of: "/") {
            value = String(value[value.startIndex..<slash])
        }
        if let at = value.lastIndex(of: "@") {
            value = String(value[value.index(after: at)...])
        }
        if value.hasPrefix("["), let close = value.firstIndex(of:"]") {
            return String(value[value.index(after:value.startIndex)..<close]).lowercased()
        }
        if let colon = value.lastIndex(of: ":") {
            let port = value[value.index(after: colon)...]
            if !port.isEmpty, port.allSatisfy({ $0.isNumber }) {
                value = String(value[value.startIndex..<colon])
            }
        }
        return value.lowercased()
    }

    // A domain gateway serves applications on subdomains. A LAN gateway assigns ports on the same host.
    func isGatewayHost(_ host: String) -> Bool {
        var candidate = host.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if candidate.hasPrefix("["),candidate.hasSuffix("]") { candidate = String(candidate.dropFirst().dropLast()) }
        guard !candidate.isEmpty, !gatewayHost.isEmpty else { return false }
        if candidate == gatewayHost { return true }
        if gatewayHost.contains(":") || gatewayHost.allSatisfy({ $0.isNumber || $0 == "." }) { return false }
        return candidate.hasSuffix("." + gatewayHost)
    }

    func answer(_ challenge: URLAuthenticationChallenge) -> Answer {
        let space = challenge.protectionSpace
        switch space.authenticationMethod {
        case NSURLAuthenticationMethodServerTrust:
            guard let trust = space.serverTrust else { return Answer(disposition: .performDefaultHandling, credential: nil) }
            // Public certificates rotate. Only a self-signed gateway has a pin.
            guard let pin, isGatewayHost(space.host) else { return Answer(disposition: .performDefaultHandling, credential: nil) }
            if PinnedTrust.evaluate(trust, pin: pin) {
                return Answer(disposition: .useCredential, credential: URLCredential(trust: trust))
            }
            return Answer(disposition: .cancelAuthenticationChallenge, credential: nil)

        case NSURLAuthenticationMethodClientCertificate:
            guard let credential, isGatewayHost(space.host) else {
                return Answer(disposition: .performDefaultHandling, credential: nil)
            }
            return Answer(
                disposition: .useCredential,
                credential: URLCredential(
                    identity: credential.identity,
                    certificates: credential.certificates,
                    persistence: .forSession
                )
            )

        default:
            return Answer(disposition: .performDefaultHandling, credential: nil)
        }
    }

    func respond(
        to challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let answer = answer(challenge)
        completionHandler(answer.disposition, answer.credential)
    }
}
