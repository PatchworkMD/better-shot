import Foundation

struct ProofCardMetrics {
    let originalBytes: Int
    let compactBytes: Int
    let visionTokens: Int

    init(originalBytes: Int, compactBytes: Int, width: Int, height: Int) {
        self.originalBytes = max(0, originalBytes)
        self.compactBytes = max(0, compactBytes)
        let estimate = ceil(Double(max(0, width)) * Double(max(0, height)) / 750)
        self.visionTokens = Int(exactly: estimate) ?? Int.max
    }

    var percentChange: Double? {
        guard originalBytes > 0 else { return nil }
        return ((Double(compactBytes) - Double(originalBytes)) / Double(originalBytes) * 100).rounded()
    }

    var receipt: String {
        var items = ["\(Self.size(originalBytes)) → \(Self.size(compactBytes))"]
        if let percentChange {
            items.append(String(format: "%+.0f%%", percentChange == 0 ? 0 : percentChange))
        }
        items.append("~\(visionTokens.formatted()) vision tokens")
        return items.joined(separator: " · ")
    }

    private static func size(_ bytes: Int) -> String {
        guard bytes >= 1_000_000 else {
            return bytes >= 1_000 ? String(format: "%.0f KB", Double(bytes) / 1_000) : "\(bytes) B"
        }
        return String(format: "%.1f MB", Double(bytes) / 1_000_000)
    }
}
