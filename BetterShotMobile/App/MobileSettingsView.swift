import SwiftUI

/// Settings for the mobile Agent Toolkit and deck delivery. The relay URL
/// is generic and user-configured at runtime; no addresses, hosts, or
/// tokens are hardcoded. The paired bearer token is kept only in the
/// device Keychain, never in UserDefaults.
struct MobileSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    let replayOnboarding: () -> Void

    @AppStorage(AgentToolkitSettings.longEdgeKey) private var longEdge = AgentToolkitSettings.defaultLongEdge
    @AppStorage(AgentToolkitSettings.includeOCRKey) private var includeOCR = true
    @AppStorage(AgentToolkitSettings.includeMetadataKey) private var includeMetadata = true
    @AppStorage(MobileAgentPreferences.autoRedactKey) private var autoRedact = true
    @AppStorage(MobileAgentPreferences.pencilOnlyKey) private var pencilOnly =
        MobileAgentPreferences.pencilOnlyDefault
    @AppStorage(MobileAgentPreferences.relayURLKey) private var relayURL = ""
    @AppStorage(MobileAgentPreferences.deckTLSKey) private var deckTLS = false
    /// Keychain-backed; @State seeds once from the Keychain and every
    /// edit stores straight back into it.
    @State private var relayToken = MobileAgentPreferences.pairedBearerToken ?? ""
    @State private var tokenSaveFailed = false
    @State private var target: AgentToolkitSettings.Target = MobileAgentPreferences.loadTarget()

    var body: some View {
        NavigationStack {
            Form {
                Section("Agent Toolkit") {
                    Picker("Target Agent", selection: $target) {
                        ForEach(AgentToolkitSettings.Target.allCases, id: \.self) { item in
                            Text(item.displayName).tag(item)
                        }
                    }
                    Stepper("Long edge \(longEdge) px", value: $longEdge, in: 768...3136, step: 256)
                    Toggle("Include OCR", isOn: $includeOCR)
                    Toggle("Include Metadata", isOn: $includeMetadata)
                    Toggle("Smart Auto-Redact", isOn: $autoRedact)
                }
                Section("Markup") {
                    Toggle("Pencil Only", isOn: $pencilOnly)
                    Text("Pencil-only inking keeps palms off the canvas; fingers stay for everything else.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Help") {
                    Button("Replay Onboarding") {
                        MobileAgentPreferences.storeTarget(target)
                        replayOnboarding()
                    }
                    .frame(minHeight: 44)
                }
                Section("Deck Relay") {
                    TextField("Batch endpoint URL", text: $relayURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !relayURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       MobileAgentPreferences.validatedRelayURL(relayURL) == nil {
                        Text("Enter a full http:// or https:// URL with a host.")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    SecureField("Bearer token", text: $relayToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: relayToken) { _, newValue in
                            tokenSaveFailed = !MobileAgentPreferences.storePairedToken(newValue)
                        }
                    if tokenSaveFailed {
                        Text("The Keychain refused the token; it was not saved.")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    } else {
                        Text("Stored only in this device's Keychain. Leave empty to use unauthenticated Bonjour decks on the local network.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Toggle("Prefer TLS for Decks", isOn: $deckTLS)
                    Text("On when your deck receiver listens for TLS connections.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        MobileAgentPreferences.storeTarget(target)
                        dismiss()
                    } label: {
                        Text("Done")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                }
            }
        }
    }
}
