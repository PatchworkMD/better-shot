import Foundation
import Network

enum DeckConnection {
    static func connect(_ connection: NWConnection, timeout: TimeInterval = 10) async throws {
        defer { connection.stateUpdateHandler = nil }
        try await waitUntilReady(timeout: timeout, cancel: { connection.cancel() }) { queue, update in
            connection.stateUpdateHandler = update
            connection.start(queue: queue)
        }
    }

    static func waitUntilReady(
        timeout: TimeInterval,
        cancel: @escaping @Sendable () -> Void,
        start: @escaping @Sendable (DispatchQueue, @escaping @Sendable (NWConnection.State) -> Void) -> Void
    ) async throws {
        let attempt = Attempt(cancel: cancel)
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    attempt.begin(continuation, timeout: timeout, start: start)
                }
            } onCancel: {
                attempt.cancel()
            }
        } catch {
            try Task.checkCancellation()
            throw error
        }
        try Task.checkCancellation()
    }

    /// The serial queue arbitrates readiness, cancellation, and the deadline.
    /// It also records cancellation that arrives before the waiter is installed.
    private final class Attempt: @unchecked Sendable {
        private let queue = DispatchQueue(label: "BetterShot.DeckConnection", qos: .userInitiated)
        private let cancelConnection: @Sendable () -> Void
        private var continuation: CheckedContinuation<Void, any Error>?
        private var result: Result<Void, any Error>?

        init(cancel: @escaping @Sendable () -> Void) {
            cancelConnection = cancel
        }

        func begin(
            _ continuation: CheckedContinuation<Void, any Error>,
            timeout: TimeInterval,
            start: @escaping @Sendable (DispatchQueue, @escaping @Sendable (NWConnection.State) -> Void) -> Void
        ) {
            queue.async { [self] in
                if let result = self.result {
                    continuation.resume(with: result)
                    return
                }
                self.continuation = continuation
                self.queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                    self?.finish(.failure(DeckSendError.timeout))
                }
                start(self.queue) { [weak self] state in
                    guard let self else { return }
                    self.queue.async { self.handle(state) }
                }
            }
        }

        func cancel() {
            queue.async { self.finish(.failure(CancellationError())) }
        }

        private func handle(_ state: NWConnection.State) {
            switch state {
            case .ready:
                finish(.success(()))
            case .waiting(let error), .failed(let error):
                finish(.failure(error))
            case .cancelled:
                finish(.failure(DeckSendError.connectionFailed))
            default:
                break
            }
        }

        private func finish(_ result: Result<Void, any Error>) {
            guard self.result == nil else { return }
            self.result = result
            if case .failure = result { cancelConnection() }
            continuation?.resume(with: result)
            continuation = nil
        }
    }
}
