import Foundation

public enum WireStrict {
    public struct AnyKey: CodingKey, Hashable {
        public let stringValue: String
        public var intValue: Int? { nil }

        public init(stringValue: String) {
            self.stringValue = stringValue
        }

        public init?(intValue: Int) {
            return nil
        }
    }

    public static func requireOnly(_ decoder: Decoder, _ allowed: Set<String>, _ context: String) throws {
        let container = try decoder.container(keyedBy: AnyKey.self)
        for key in container.allKeys where !allowed.contains(key.stringValue) {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "unknown field \"\(key.stringValue)\" in \(context)"
                )
            )
        }
    }

    // Protocol lengths count Unicode scalars, matching Go runes.
    public static func codePoints(_ value: String, maximum: Int, allowEmpty: Bool) -> Bool {
        let count = value.unicodeScalars.count
        guard count <= maximum else { return false }
        guard allowEmpty || count > 0 else { return false }
        return true
    }
}
