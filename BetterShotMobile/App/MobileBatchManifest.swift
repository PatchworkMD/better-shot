import CryptoKit
import Foundation

/// One mobile batch's manifest, matching the BetterShot deck receiver wire
/// contract: coordinates are normalized 0-1 with a top-left origin, voice
/// pins are numbered in speaking order, detail insets follow their parent
/// image in pin order, and every part carries a sha256 the receiver
/// verifies before accepting the batch.
struct MobileBatchManifest: Codable, Equatable, Sendable {
    struct Pin: Codable, Equatable, Sendable {
        let n: Int
        let x: Double
        let y: Double
        let text: String
    }

    struct Inset: Codable, Equatable, Sendable {
        let forPin: Int
        let rect: [Double]
        let scale: Int
        let file: String
    }

    struct Capture: Codable, Equatable, Sendable {
        let id: String
        let file: String
        let codec: String
        let width: Int
        let height: Int
        let bytes: Int
        let sha256: String
        let longEdge: Int
        var pins: [Pin]
        var insets: [Inset]
    }

    /// Contract version; the receiver rejects mismatches.
    let version: Int
    /// Unique per batch; the receiver deduplicates retried batches by it.
    let batchId: String
    /// Sender name, like "iPhone".
    let device: String
    /// Whole-second creation time, kept exact through ISO 8601 round trips.
    let createdAt: Date
    var captures: [Capture]

    init(batchId: String = UUID().uuidString.lowercased(),
         device: String, captures: [Capture]) {
        self.version = 1
        self.batchId = batchId
        self.device = device
        self.createdAt = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded())
        self.captures = captures
    }

    /// The synthesized keys already match the wire contract; the encoder
    /// only pins the date format and a deterministic key order.
    nonisolated static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    nonisolated static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    nonisolated func encoded() throws -> Data {
        try Self.encoder().encode(self)
    }

    nonisolated static func decoded(from data: Data) throws -> MobileBatchManifest {
        try decoder().decode(MobileBatchManifest.self, from: data)
    }

    /// Lowercase hex sha256 of part bytes.
    nonisolated static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    enum IntegrityError: Error, Equatable {
        case missingPart(String)
        case mismatch(String)
    }

    /// Verifies every capture's recorded sha256 against its part bytes and
    /// that every inset part is present, before the batch leaves the
    /// sender. The receiver re-checks.
    nonisolated func verify(parts: [String: Data]) throws {
        for capture in captures {
            guard let bytes = parts[capture.file] else {
                throw IntegrityError.missingPart(capture.file)
            }
            guard Self.sha256Hex(bytes) == capture.sha256 else {
                throw IntegrityError.mismatch(capture.file)
            }
            for inset in capture.insets where parts[inset.file] == nil {
                throw IntegrityError.missingPart(inset.file)
            }
        }
    }

    /// Sender device family from `utsname`: "iPhone" for "iPhone17,1",
    /// "iPad" for iPad models, "Mobile" anywhere else. No serial numbers,
    /// names, or other personal data.
    nonisolated static func deviceName() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        let machine = Mirror(reflecting: systemInfo.machine).children.compactMap { child -> Character? in
            guard let value = child.value as? Int8, value > 0,
                  let scalar = UnicodeScalar(UInt8(value)) else { return nil }
            return Character(scalar)
        }
        let name = String(machine)
        if name.hasPrefix("iPhone") { return "iPhone" }
        if name.hasPrefix("iPad") { return "iPad" }
        return "Mobile"
    }
}
