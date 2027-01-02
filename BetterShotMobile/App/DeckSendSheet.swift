import SwiftUI

/// Sending a batch: pick a nearby Bonjour deck, or send to the relay URL
/// configured in Settings when one is set.
struct DeckSendSheet: View {
    let batch: MobileBatchExporter.ExportedBatch

    @Environment(\.dismiss) private var dismiss
    @StateObject private var discovery = DeckDiscovery()
    @AppStorage(MobileAgentPreferences.relayURLKey) private var relayURL = ""
    @State private var sendTask: Task<Void, Never>?
    @State private var activeDestination: String?
    @State private var outcome: SendOutcome?

    private enum SendOutcome {
        case success(String)
        case cancelled(String)
        case failure(String)

        var text: String {
            switch self {
            case .success(let message), .cancelled(let message), .failure(let message): message
            }
        }

        var color: Color {
            switch self {
            case .success: .green
            case .cancelled: .secondary
            case .failure: .red
            }
        }
    }

    private var trimmedRelayURL: String {
        relayURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var relayEndpoint: URL? {
        MobileAgentPreferences.validatedRelayURL(relayURL)
    }

    var body: some View {
        NavigationStack {
            List {
                if let relayEndpoint {
                    Section("Relay") {
                        sendRow(id: "relay", label: "Send to Relay",
                                icon: "antenna.radiowaves.left.and.right") {
                            try await MacDeckSender.send(batch, to: relayEndpoint,
                                                         bearer: MobileAgentPreferences.pairedBearerToken)
                        }
                    }
                } else if !trimmedRelayURL.isEmpty {
                    Section("Relay") {
                        Text("Relay URL must start with http:// or https:// and include a host. Check Settings.")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
                Section("Nearby Decks") {
                    if discovery.decks.isEmpty {
                        Text(discovery.browsing ? "Searching for decks…" : "No decks found")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(discovery.decks) { deck in
                        sendRow(id: deck.id, label: deck.name, icon: "macbook") {
                            try await MacDeckSender.send(batch, to: deck)
                        }
                    }
                }
                if sendTask != nil {
                    Section {
                        Button(role: .cancel) {
                            sendTask?.cancel()
                        } label: {
                            Text("Cancel Send")
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .center)
                                .contentShape(Rectangle())
                        }
                    }
                }
                if let outcome {
                    Section("Result") {
                        Text(outcome.text)
                            .foregroundStyle(outcome.color)
                    }
                }
            }
            .navigationTitle("Send to Deck")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Text("Done")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                }
            }
        }
        .task { discovery.start() }
        .onDisappear {
            sendTask?.cancel()
            discovery.stop()
        }
    }

    private func sendRow(id: String, label: String, icon: String,
                         action: @escaping () async throws -> [String]) -> some View {
        Button {
            activeDestination = id
            outcome = nil
            sendTask = Task { await send(action) }
        } label: {
            HStack(spacing: 12) {
                Label(label, systemImage: icon)
                if activeDestination == id && sendTask != nil {
                    Spacer()
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .disabled(sendTask != nil)
    }

    private func send(_ action: () async throws -> [String]) async {
        defer {
            sendTask = nil
            activeDestination = nil
        }
        do {
            let acks = try await action()
            let perCapture = acks.count == batch.manifest.captures.count
                ? "\(acks.count) captures acked"
                : "sent"
            outcome = .success("Batch \(perCapture)")
        } catch where Task.isCancelled || error is CancellationError {
            outcome = .cancelled("Send cancelled")
        } catch DeckSendError.timeout {
            outcome = .failure("Timed out waiting for the deck (10s connect / 20s response). Check that the receiver is running and reachable.")
        } catch {
            outcome = .failure("Send failed; check the deck receiver")
        }
    }
}
