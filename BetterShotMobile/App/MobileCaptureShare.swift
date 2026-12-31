import Foundation

enum MobileCaptureShare {
    /// Uses the prepared image parts and one text item so a receiving app
    /// can import the entire batch's context together.
    static func items(from prepared: [AgentCaptureBatch.Item], decodeImage: (Data) -> Any?) -> [Any] {
        var items: [Any] = []
        var sections: [String] = []
        for (index, item) in prepared.enumerated() {
            guard case let .capture(capture) = item else { continue }
            for part in capture.image.parts {
                if let image = decodeImage(part.bytes) { items.append(image) }
            }
            if !capture.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sections.append(prepared.count == 1 ? capture.text : "## Capture \(index + 1)\n\n\(capture.text)")
            }
        }
        if !sections.isEmpty { items.append(sections.joined(separator: "\n\n")) }
        return items
    }
}
