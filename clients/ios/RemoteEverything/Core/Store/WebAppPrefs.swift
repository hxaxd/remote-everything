import Foundation

enum WebOrientation: String, Codable, CaseIterable {
    case system
    case portrait
    case landscape
}

enum WebUserAgent: String, Codable, CaseIterable {
    case mobile
    case desktop
}

struct WebAppPrefs: Codable, Equatable {
    var orientation: WebOrientation = .system
    var userAgent: WebUserAgent = .mobile
}
