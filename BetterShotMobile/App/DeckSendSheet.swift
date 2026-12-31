import SwiftUI

/// Sending a batch: pick a nearby Bonjour deck, or send to the relay URL
/// configured in Settings when one is set.
struct DeckSendSheet: View {
    let batch: MobileBatchExporter.ExportedBatch

    @Environment(\.dismiss) private var dismiss
    @StateObject private var discovery = DeckDiscovery()
    @AppStorage(MobileAgentPreferences.relayURLKey) private var relayURL = ""
    @State private var sendTask: Task<Void, Never>?
    @State private var outcome: String?

    private var relayEndpoint: URL? {
        let trimmed = relayURL.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed)
    }

    var body: some View {
        NavigationStack {
            List {
                if let relayEndpoint {
                    Section("Relay") {
                        sendRow(label: "Send to Relay", icon: "antenna.radiowaves.left.and.right") {
                            try await MacDeckSender.send(batch, to: relayEndpoint,
                                                         bearer: MobileAgentPreferences.pairedBearerToken)
                        }
                    }
                }
                Section("Nearby Decks") {
                    if discovery.decks.isEmpty {
                        Text(discovery.browsing ? "Searching for decks…" : "No decks found")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(discovery.decks) { deck in
                        sendRow(label: deck.name, icon: "macbook") {
                            try await MacDeckSender.send(batch, to: deck)
                        }
                    }
                }
                if let outcome {
                    Section("Result") {
                        Text(outcome)
                    }
                }
            }
            .navigationTitle("Send to Deck")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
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

    private func sendRow(label: String, icon: String, action: @escaping () async throws -> [String]) -> some View {
        Button {
            sendTask = Task { await send(action) }
        } label: {
            HStack {
                Label(label, systemImage: icon)
                if sendTask != nil {
                    Spacer()
                    ProgressView()
                }
            }
        }
        .disabled(sendTask != nil)
    }

    private func send(_ action: () async throws -> [String]) async {
        defer { sendTask = nil }
        do {
            let acks = try await action()
            let perCapture = acks.count == batch.manifest.captures.count
                ? "\(acks.count) captures acked"
                : "sent"
            outcome = "Batch \(perCapture)"
        } catch where Task.isCancelled || error is CancellationError {
            outcome = "Send cancelled"
        } catch DeckSendError.timeout {
            outcome = "The deck did not answer in time; check the receiver"
        } catch {
            outcome = "Send failed; check the deck receiver"
        }
    }
}
