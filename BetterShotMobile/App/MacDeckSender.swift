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
            Task { @MainActor [weak self] in
                self?.decks = found
            }
        }
        browser.stateUpdateHandler = { [weak self] state in
            let ready: Bool
            if case .ready = state { ready = true } else { ready = false }
            Task { @MainActor [weak self] in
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
    /// The receiver stayed silent past the read deadline; the connection
    /// was cancelled instead of hanging.
    case timeout
}

/// Sends verified mobile batches to a BetterShot Mac deck. Two routes:
/// a Bonjour-discovered deck endpoint over HTTP/1.1 (optionally TLS when
/// the deck is configured for it), or a generic relay URL configured in
/// Settings. Every part's sha256 is verified locally before the first
/// byte leaves the phone, a paired Keychain bearer token authenticates
/// both routes when one exists, and every response read is bounded by an
/// explicit deadline so a silent receiver can never hang the send.
enum MacDeckSender {
    /// Ceiling for one deck response read, start to finish.
    static let readTimeout: TimeInterval = 20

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

    /// Latches when the read deadline fires, so a receive that fails
    /// because the watchdog cancelled the connection reports a timeout
    /// instead of a generic connection error.
    final class DeadlineLatch: @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false

        var didFire: Bool {
            lock.lock()
            defer { lock.unlock() }
            return fired
        }

        func fire() {
            lock.lock()
            fired = true
            lock.unlock()
        }
    }

    /// Sends to a Bonjour-resolved deck endpoint with a raw HTTP/1.1 POST
    /// (TLS when the deck TLS preference is on). A paired Keychain
    /// bearer token authenticates the send whenever one exists; the
    /// bearer is never forced to nil. Returns the receiver's per-capture
    /// ack lines.
    static func send(_ batch: MobileBatchExporter.ExportedBatch, to deck: DeckDiscovery.Deck) async throws -> [String] {
        try batch.manifest.verify(parts: batch.images)
        let body = MultipartRelatedBody.build(manifest: batch.manifest, parts: batch.images)
        let bearer = MobileAgentPreferences.pairedBearerToken
        return try await post(body: body, to: deck.endpoint, host: deck.name,
                              bearer: bearer, useTLS: MobileAgentPreferences.deckTLSEnabled)
    }

    /// Sends through a generic relay URL configured at runtime, for example
    /// an HTTPS relay endpoint. Bearer authentication is optional; HTTPS
    /// relays already ride TLS through URLSession.
    static func send(_ batch: MobileBatchExporter.ExportedBatch, to url: URL,
                     bearer: String?) async throws -> [String] {
        try batch.manifest.verify(parts: batch.images)
        let body = MultipartRelatedBody.build(manifest: batch.manifest, parts: batch.images)
        var request = URLRequest(url: url)
        request.timeoutInterval = readTimeout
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
        guard let acks = ackLines(fromBody: data), !acks.isEmpty else { return ["sent"] }
        return acks
    }

    private static func post(body: Data, to endpoint: NWEndpoint,
                             host: String, bearer: String?, useTLS: Bool) async throws -> [String] {
        let parameters = useTLS ? NWParameters.tls : NWParameters.tcp
        let connection = NWConnection(to: endpoint, using: parameters)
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

        let responseBody = try await readResponse(on: connection, timeout: readTimeout)
        guard let acks = ackLines(fromBody: responseBody), !acks.isEmpty else {
            throw DeckSendError.malformedResponse
        }
        return acks
    }

    // MARK: Bounded HTTP/1.1 response reading

    /// Reads one HTTP/1.1 response incrementally: the header block first,
    /// then the body by Content-Length, chunked framing, or
    /// connection-close. Every read is bounded by a hard deadline; the
    /// watchdog cancels the connection when it passes, so a silent
    /// receiver fails with `DeckSendError.timeout` instead of hanging
    /// forever.
    private static func readResponse(on connection: NWConnection,
                                      timeout: TimeInterval) async throws -> Data {
        let deadline = ContinuousClock.now + .seconds(timeout)
        let headerEnd = Data("\r\n\r\n".utf8)

        var buffer = Data()
        while buffer.range(of: headerEnd) == nil {
            buffer.append(try await receiveChunk(on: connection, deadline: deadline))
        }
        guard let headRange = buffer.range(of: headerEnd) else {
            throw DeckSendError.malformedResponse
        }
        let head = parseHead(String(decoding: buffer[..<headRange.lowerBound], as: UTF8.self))
        guard let statusCode = head.statusCode else { throw DeckSendError.malformedResponse }
        guard (200..<300).contains(statusCode) else { throw DeckSendError.rejected }
        var body = Data(buffer[headRange.upperBound...])

        if head.chunked {
            // Chunked framing: complete when the zero chunk terminator
            // arrives.
            let terminator = Data("0\r\n\r\n".utf8)
            while body.range(of: terminator) == nil {
                body.append(try await receiveChunk(on: connection, deadline: deadline))
            }
        } else if let length = head.contentLength {
            while body.count < length {
                body.append(try await receiveChunk(on: connection, deadline: deadline))
            }
            body = Data(body.prefix(length))
        } else {
            // No length and no chunking: read until the peer closes.
            while true {
                let chunk = try await receiveChunk(on: connection, deadline: deadline)
                if chunk.isEmpty { break }
                body.append(chunk)
            }
        }
        return body
    }

    /// One bounded receive: a watchdog cancels the connection at the
    /// deadline, which fails the pending receive instead of leaving it
    /// pending forever.
    private static func receiveChunk(on connection: NWConnection,
                                     deadline: ContinuousClock.Instant) async throws -> Data {
        let latch = DeadlineLatch()
        let watchdog = Task {
            let remaining = deadline - ContinuousClock.now
            if remaining > .zero {
                try? await Task.sleep(for: remaining)
            }
            guard !Task.isCancelled else { return }
            latch.fire()
            connection.cancel()
        }
        do {
            let chunk: Data = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { content, _, _, error in
                    if let error {
                        continuation.resume(throwing: latch.didFire ? DeckSendError.timeout : error)
                    } else {
                        continuation.resume(returning: content ?? Data())
                    }
                }
            }
            watchdog.cancel()
            return chunk
        } catch {
            watchdog.cancel()
            throw latch.didFire ? DeckSendError.timeout : error
        }
    }

    private struct HTTPHead {
        let statusCode: Int?
        let contentLength: Int?
        let chunked: Bool
    }

    /// Parses a status line plus headers: status code, Content-Length, and
    /// chunked transfer encoding.
    private static func parseHead(_ text: String) -> HTTPHead {
        var statusCode: Int?
        var contentLength: Int?
        var chunked = false
        for (index, line) in text.split(separator: "\r\n").enumerated() {
            if index == 0 {
                statusCode = Int(line.split(separator: " ").dropFirst().first ?? "")
                continue
            }
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let name = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            if name == "content-length" {
                contentLength = Int(value)
            } else if name == "transfer-encoding", value.lowercased().contains("chunked") {
                chunked = true
            }
        }
        return HTTPHead(statusCode: statusCode, contentLength: contentLength, chunked: chunked)
    }

    /// The body's non-empty lines are the per-capture acks.
    static func ackLines(fromBody body: Data) -> [String]? {
        let text = String(decoding: body, as: UTF8.self)
        let lines = text.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.isEmpty ? nil : lines
    }
}

/// Builds `multipart/related` bodies exactly as the deck receiver's wire
/// contract specifies: one `manifest.json` part first, then every binary
/// part with each capture's ordered tiles before its insets, so nothing
/// that left the phone is dropped on the way to the deck.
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
            // Every ordered tile in order, then every inset in pin order;
            // pre-tile manifests fall back to the single capture file.
            let tileFiles = (capture.tiles ?? []).map(\.file)
            let orderedFiles = tileFiles.isEmpty
                ? [capture.file] + capture.insets.map(\.file)
                : tileFiles + capture.insets.map(\.file)
            for file in orderedFiles {
                guard let bytes = parts[file] else { continue }
                let ext = (file as NSString).pathExtension
                data.append(part(filename: file,
                                 contentType: "image/\(ext.isEmpty ? "jpeg" : ext)",
                                 bytes: bytes))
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
