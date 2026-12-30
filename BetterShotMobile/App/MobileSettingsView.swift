import SwiftUI

/// Settings for the mobile Agent Toolkit and deck delivery. The relay URL
/// is generic and user-configured at runtime; no addresses, hosts, or
/// tokens are hardcoded.
struct MobileSettingsView: View {
    @Environment(\.dismiss) private var dismiss

    @AppStorage(AgentToolkitSettings.longEdgeKey) private var longEdge = AgentToolkitSettings.defaultLongEdge
    @AppStorage(AgentToolkitSettings.includeOCRKey) private var includeOCR = true
    @AppStorage(AgentToolkitSettings.includeMetadataKey) private var includeMetadata = true
    @AppStorage(MobileAgentPreferences.autoRedactKey) private var autoRedact = true
    @AppStorage(MobileAgentPreferences.pencilOnlyKey) private var pencilOnlyDefault = true
    @AppStorage(MobileAgentPreferences.relayURLKey) private var relayURL = ""
    @AppStorage(MobileAgentPreferences.relayTokenKey) private var relayToken = ""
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
                    Toggle("Auto-Redact", isOn: $autoRedact)
                }
                Section("Markup") {
                    Toggle("Pencil Only", isOn: $pencilOnlyDefault)
                    Text("Pencil-only inking keeps palms off the canvas; fingers stay for everything else.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Deck Relay") {
                    TextField("Batch endpoint URL", text: $relayURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Bearer token", text: $relayToken)
                    Text("Leave empty to use Bonjour decks on the local network.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        MobileAgentPreferences.storeTarget(target)
                        dismiss()
                    }
                }
            }
        }
    }
}
