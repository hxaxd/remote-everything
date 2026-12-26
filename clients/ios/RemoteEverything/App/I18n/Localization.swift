import Foundation

enum Localization {
    private(set) static var bundle: Bundle = .main

    static func apply(_ language: Language) {
        let code = language.resolved == .zh ? "zh-Hans" : "en"
        if let path = Bundle.main.path(forResource: code, ofType: "lproj"), let localised = Bundle(path: path) {
            bundle = localised
        } else {
            bundle = .main
        }
    }
}

func l10n(_ key: String) -> String {
    NSLocalizedString(key, tableName: nil, bundle: Localization.bundle, value: key, comment: "")
}

// Use %@ for Swift strings. %s would treat the object as a C string pointer.
func l10n(_ key: String, _ first: CVarArg, _ rest: CVarArg...) -> String {
    String(format: l10n(key), arguments: [first] + rest)
}

enum ErrorText {
    static func text(for code: ErrorCode) -> String {
        l10n(MessageKeys.forError(code))
    }

    static func key(for code: ErrorCode) -> String {
        MessageKeys.forError(code)
    }

    static var network: String { l10n(MessageKeys.ERROR_NETWORK) }

    static func text(for failure: PairingFailure) -> String {
        switch failure {
        case .refusal(let error): return text(for: error.code)
        case .network: return l10n(MessageKeys.PAIR_NETWORK)
        case .client: return l10n(MessageKeys.ERROR_CLIENT)
        }
    }
}

enum NoticeText {
    static func text(for notice: Notice) -> String {
        switch notice {
        case .busy: return l10n(MessageKeys.ERROR_BUSY)
        case .appGone: return l10n(MessageKeys.ERROR_APP_GONE)
        case .stopFailed: return l10n(MessageKeys.ERROR_STOP_FAILED)
        case .controlFailed: return l10n(MessageKeys.ERROR_CONTROL_FAILED)
        case .network: return ErrorText.network
        case .nodeGone: return l10n(MessageKeys.ERROR_NODE_GONE)
        case .invitationExpired: return l10n(MessageKeys.PAIR_EXPIRED)
        case .credentialLost(let origin): return l10n(MessageKeys.ERROR_CREDENTIAL_LOST, origin)
        }
    }

    static func usesErrorColor(_ notice: Notice) -> Bool {
        switch notice {
        case .stopFailed, .credentialLost, .controlFailed:
            return true
        case .busy, .appGone, .network, .nodeGone, .invitationExpired:
            return false
        }
    }
}
