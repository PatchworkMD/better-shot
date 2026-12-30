import Foundation

enum DeckSendError: Error {
    case connectionFailed
    case rejected
    case malformedResponse
    /// The receiver stayed silent past the read deadline; the connection
    /// was cancelled instead of hanging.
    case timeout
}

enum DeckHTTPBody {
    static func decodeChunked(_ body: Data) throws -> Data? {
        let bytes = [UInt8](body)
        var index = 0
        var decoded = Data()
        while true {
            guard let lineEnd = bytes[index...].indices.first(where: { $0 + 1 < bytes.count && bytes[$0] == 13 && bytes[$0 + 1] == 10 }) else { return nil }
            let line = String(decoding: bytes[index..<lineEnd], as: UTF8.self)
            let sizeText = line.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)[0]
            guard !sizeText.isEmpty, sizeText.allSatisfy({ $0.isHexDigit }), let size = Int(sizeText, radix: 16) else {
                throw DeckSendError.malformedResponse
            }
            index = lineEnd + 2
            if size == 0 {
                while true {
                    guard let end = bytes[index...].indices.first(where: { $0 + 1 < bytes.count && bytes[$0] == 13 && bytes[$0 + 1] == 10 }) else { return nil }
                    if end == index { return decoded }
                    index = end + 2
                }
            }
            guard size <= bytes.count - index, bytes.count - index - size >= 2 else { return nil }
            decoded.append(contentsOf: bytes[index..<(index + size)])
            index += size
            guard bytes[index] == 13, bytes[index + 1] == 10 else { throw DeckSendError.malformedResponse }
            index += 2
        }
    }
}
