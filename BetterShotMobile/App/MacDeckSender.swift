import Combine
import Foundation
import Network
import SwiftUI

/// The wire contract shared with the BetterShot Mac deck receiver.
enum BetterShotDeckContract {
    static let serviceType = "_bettershot-deck._tcp"
    static let manifestFile = "manifest.json"
    static let batchPath = "/v1/batch"
    static let healthPath = "/v1/health"
    static let pairPath = "/v1/pair"
    static let version = 1
}

/// Bonjour discovery of BetterShot decks on the local network. No addresses
/// are hardcoded: decks announce themselves through `_bettershot-deck._tcp`
/// and the TXT record's deck id.
@MainActor
final class DeckDiscovery: ObservableObject {
    struct Deck: Identifiable, Equatable {
        let id: String
        let name: String
        let endpoint: NWEndpoint
    }

    @Published private(set) var decks: [Deck] = []
    @Published private(set) var browsing = false

    private var browser: NWBrowser?

    func start() {
        guard browser == nil else { return }
        let parameters = NWParameters()
        parameters.includePeerToPeer = false
        let browser = NWBrowser(for: .bonjour(type: BetterShotDeckContract.serviceType, domain: nil),
                                using: parameters)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap { result -> Deck? in
                guard case let .service(name, _, _, _) = result.endpoint else { return nil }
                return Deck(id: name, name: name, endpoint: result.endpoint)
            }
            Task { @MainActor in
                self?.decks = found
            }
        }
        browser.stateUpdateHandler = { [weak self] state in
            let ready: Bool
            if case .ready = state { ready = true } else { ready = false }
            Task { @MainActor in
                self?.browsing = ready
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stop() {
        browser?.cancel()
        browser = nil
        decks = []
        browsing = false
    }
}

enum DeckSendError: Error {
    case connectionFailed
    case rejected
    case malformedResponse
}

/// Sends verified mobile batches to a BetterShot Mac deck. Two routes:
/// a Bonjour-discovered deck endpoint over raw HTTP/1.1, or a generic relay
/// URL configured in Settings. Every part's sha256 is verified locally
/// before the first byte leaves the phone.
enum MacDeckSender {
    /// Resumes a continuation exactly once across repeated state updates.
    final class OnceResume: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false

        func run(_ body: () -> Void) {
            lock.lock()
            defer { lock.unlock() }
            guard !done else { return }
            done = true
            body()
        }
    }

    /// Sends to a Bonjour-resolved deck endpoint with a raw HTTP/1.1 POST.
    /// Returns the receiver's per-capture ack lines.
    static func send(_ batch: MobileBatchExporter.ExportedBatch, to deck: DeckDiscovery.Deck) async throws -> [String] {
        try batch.manifest.verify(parts: batch.images)
        let body = MultipartRelatedBody.build(manifest: batch.manifest, parts: batch.images)
        return try await post(body: body, to: deck.endpoint, host: deck.name, bearer: nil)
    }

    /// Sends through a generic relay URL configured at runtime, for example
    /// an HTTPS relay endpoint. Bearer authentication is optional.
    static func send(_ batch: MobileBatchExporter.ExportedBatch, to url: URL,
                     bearer: String?) async throws -> [String] {
        try batch.manifest.verify(parts: batch.images)
        let body = MultipartRelatedBody.build(manifest: batch.manifest, parts: batch.images)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("multipart/related; boundary=\(MultipartRelatedBody.boundary)",
                          forHTTPHeaderField: "Content-Type")
        request.setValue("\(body.count)", forHTTPHeaderField: "Content-Length")
        if let bearer, !bearer.isEmpty {
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = body
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw DeckSendError.rejected
        }
        guard let acks = ackLines(from: data), !acks.isEmpty else { return ["sent"] }
        return acks
    }

    private static func post(body: Data, to endpoint: NWEndpoint,
                             host: String, bearer: String?) async throws -> [String] {
        let connection = NWConnection(to: endpoint, using: .tcp)
        defer { connection.cancel() }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = OnceResume()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.run { continuation.resume() }
                case .failed(let error):
                    once.run { continuation.resume(throwing: error) }
                case .cancelled:
                    once.run { continuation.resume(throwing: DeckSendError.connectionFailed) }
                default:
                    break
                }
            }
            connection.start(queue: .global(qos: .userInitiated))
        }

        var request = "POST \(BetterShotDeckContract.batchPath) HTTP/1.1\r\n"
        request += "Host: \(host)\r\n"
        request += "Content-Type: multipart/related; boundary=\(MultipartRelatedBody.boundary)\r\n"
        request += "Content-Length: \(body.count)\r\n"
        request += "Connection: close\r\n"
        if let bearer, !bearer.isEmpty {
            request += "Authorization: Bearer \(bearer)\r\n"
        }
        request += "\r\n"
        var payload = Data(request.utf8)
        payload.append(body)

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: payload, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }

        let responseData: Data = try await withCheckedThrowingContinuation { continuation in
            connection.receiveMessage { content, _, _, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: content ?? Data())
                }
            }
        }

        guard let acks = ackLines(from: responseData) else {
            throw DeckSendError.malformedResponse
        }
        return acks
    }

    /// Parses an HTTP/1.1 response: the status line must be 2xx, then the
    /// body's non-empty lines are the per-capture acks.
    static func ackLines(from data: Data) -> [String]? {
        guard let headerEnd = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let header = String(decoding: data[..<headerEnd.lowerBound], as: UTF8.self)
        guard let statusLine = header.split(separator: "\r\n").first else { return nil }
        let parts = statusLine.split(separator: " ")
        guard parts.count >= 2, parts[1].count == 3, parts[1].hasPrefix("2") else { return nil }
        let body = String(decoding: data[headerEnd.upperBound...], as: UTF8.self)
        return body.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

/// Builds `multipart/related` bodies exactly as the deck receiver's wire
/// contract specifies: one `manifest.json` part first, then every binary
/// part with its parent image before its insets.
enum MultipartRelatedBody {
    static let boundary = "BetterShotBatchBoundary-v1"

    static func build(manifest: MobileBatchManifest, parts: [String: Data]) -> Data {
        var data = Data()
        let crlf = "\r\n"
        let manifestData = (try? manifest.encoded()) ?? Data()
        data.append(Data("--\(boundary)\(crlf)Content-Type: application/json\(crlf)Content-Disposition: attachment; filename=\"\(BetterShotDeckContract.manifestFile)\"\(crlf)Content-Length: \(manifestData.count)\(crlf)\(crlf)".utf8))
        data.append(manifestData)
        data.append(Data(crlf.utf8))
        for capture in manifest.captures {
            if let bytes = parts[capture.file] {
                data.append(part(filename: capture.file, contentType: "image/\(capture.codec)", bytes: bytes))
            }
            for inset in capture.insets {
                if let bytes = parts[inset.file] {
                    let ext = (inset.file as NSString).pathExtension
                    data.append(part(filename: inset.file, contentType: "image/\(ext.isEmpty ? "jpeg" : ext)",
                                     bytes: bytes))
                }
            }
        }
        data.append(Data("--\(boundary)--\(crlf)".utf8))
        return data
    }

    private static func part(filename: String, contentType: String, bytes: Data) -> Data {
        var data = Data()
        let crlf = "\r\n"
        data.append(Data("--\(boundary)\(crlf)Content-Type: \(contentType)\(crlf)Content-Disposition: attachment; filename=\"\(filename)\"\(crlf)Content-Length: \(bytes.count)\(crlf)\(crlf)".utf8))
        data.append(bytes)
        data.append(Data(crlf.utf8))
        return data
    }
}
