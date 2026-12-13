import Foundation

public struct LatencyStats: Sendable, CustomStringConvertible {
    public private(set) var samples: [Double] = []

    public init(_ samples: [Double] = []) {
        self.samples = samples
    }

    public mutating func add(_ milliseconds: Double) {
        samples.append(milliseconds)
    }

    public var count: Int { samples.count }

    /// Nearest-rank percentile.
    public func percentile(_ p: Double) -> Double {
        guard !samples.isEmpty else { return .nan }
        let sorted = samples.sorted()
        let rank = Int((p / 100 * Double(sorted.count)).rounded(.up))
        return sorted[max(0, min(sorted.count - 1, rank - 1))]
    }

    public var description: String {
        String(format: "n=%d p50=%.2fms p95=%.2fms max=%.2fms", count, percentile(50), percentile(95), samples.max() ?? .nan)
    }
}
