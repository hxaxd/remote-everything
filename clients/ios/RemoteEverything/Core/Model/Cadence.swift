import Foundation

enum Cadence {
    static let nodeRefreshMs: Int = 60_000

    static let catalogRefreshMs: Int = 30_000

    static let controlPollMs: Int = 1_000
    static let controlPollFactor: Double = 1.5
    static let controlPollCeilingMs: Int = 5_000

    static let controlPollTimeoutMs: Int = 60_000

    static let approvalPollMs: Int = 5_000
    static let approvalFeedbackMinMs: Int = 1_500

    static let probeTimeoutMs: Int = 2_000

    static let requestTimeoutMs: Int = 10_000

    static var controlPoll: TimeInterval { seconds(controlPollMs) }
    static var controlPollCeiling: TimeInterval { seconds(controlPollCeilingMs) }
    static var controlPollTimeout: TimeInterval { seconds(controlPollTimeoutMs) }
    static var probeTimeout: TimeInterval { seconds(probeTimeoutMs) }
    static var requestTimeout: TimeInterval { seconds(requestTimeoutMs) }

    static var nodeRefreshNanos: UInt64 { nanoseconds(nodeRefreshMs) }
    static var catalogRefreshNanos: UInt64 { nanoseconds(catalogRefreshMs) }
    static var approvalPollNanos: UInt64 { nanoseconds(approvalPollMs) }

    static func seconds(_ milliseconds: Int) -> TimeInterval { TimeInterval(milliseconds) / 1_000 }

    static func nanoseconds(_ milliseconds: Int) -> UInt64 { UInt64(milliseconds) * 1_000_000 }

    static func nanoseconds(seconds: TimeInterval) -> UInt64 { UInt64(seconds * 1_000_000_000) }
}
