import Photos
import SwiftUI
import UIKit

struct MobileOnboardingView: View {
    let store: ScreenshotLibraryStore
    let finish: () -> Void

    @AppStorage(MobileAgentPreferences.autoRedactKey) private var autoRedact = true
    @State private var step: Step = .reel
    @State private var requestingAccess = false

    private enum Step: Int, CaseIterable {
        case reel = 1
        case redaction
        case shortcuts

        var title: String {
            switch self {
            case .reel: "Your instant screenshot reel"
            case .redaction: "Private, compact AI bundles"
            case .shortcuts: "One tap from anywhere"
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ProgressView(value: Double(step.rawValue), total: Double(Step.allCases.count))
                    .accessibilityLabel("Step \(step.rawValue) of \(Step.allCases.count)")
                Text(step.title)
                    .font(.title2.bold())
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .accessibilityAddTraits(.isHeader)

                switch step {
                case .reel: reelCard
                case .redaction: redactionCard
                case .shortcuts: shortcutsCard
                }
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
        }
        .id(step)
        .safeAreaInset(edge: .bottom) {
            controls
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(.regularMaterial)
        }
        .navigationTitle("BetterShot")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: finish) {
                    Text("Skip")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
            }
        }
    }

    private var reelCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "photo.stack")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Screenshots appear automatically").font(.headline)
                    Text("Take a screenshot and open BetterShot to see it here.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Label("Reads screenshots on device and never writes to Photos. Copy stays local until you Send or Share.", systemImage: "lock.shield")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if store.hasAccess {
                Label(store.authorization == .limited ? "Limited Photos access enabled" : "Photos access enabled",
                      systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.green)
            } else if store.authorization == .restricted {
                Label("Photos access is restricted on this device.", systemImage: "lock")
                    .font(.subheadline)
            } else {
                Button {
                    if store.authorization == .denied {
                        openSettings()
                    } else {
                        Task {
                            requestingAccess = true
                            defer { requestingAccess = false }
                            await store.requestAccess()
                        }
                    }
                } label: {
                    Text(store.authorization == .denied ? "Allow Access in Settings" : "Enable Photos Access")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(requestingAccess)
            }
        }
        .modifier(OnboardingCard())
    }

    private var redactionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Detects and covers API keys, emails, phone numbers, and tokens on device before export.")
                .font(.subheadline)
            VStack(alignment: .leading, spacing: 6) {
                Label("Example preview", systemImage: autoRedact ? "checkmark.shield.fill" : "shield.slash")
                    .font(.caption.weight(.semibold))
                ForEach(["API key", "Email", "Phone", "Token"], id: \.self) { field in
                    LabeledContent(field) {
                        if autoRedact {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(.primary)
                                .frame(width: 78, height: 11)
                                .accessibilityLabel("Redacted")
                        } else {
                            Text("Visible").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .font(.footnote)
            .padding(10)
            .background(.background, in: RoundedRectangle(cornerRadius: 12))
            Toggle("Smart Auto-Redact", isOn: $autoRedact)
                .frame(minHeight: 44)
            Text("Compact bundles are ~85–95% smaller for Claude, ChatGPT, Gemini, and Codex.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .modifier(OnboardingCard())
    }

    private var shortcutsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add BetterShot’s Open BetterShot or Markup Latest Screenshot action in Shortcuts, then assign it:")
                .font(.subheadline)
            shortcutRow("Action Button", icon: "button.programmable",
                        detail: "Settings → Action Button → Shortcut.")
            shortcutRow("Back Tap", icon: "hand.tap",
                        detail: "Settings → Accessibility → Touch → Back Tap.")
            shortcutRow("Control Center", icon: "switch.2",
                        detail: "iOS 18+: Add a Control → Shortcut.")
            shortcutRow("Quick Markup", icon: "pencil.tip",
                        detail: "Draw with finger or Pencil, plus numbered Voice Pins.")
        }
        .modifier(OnboardingCard())
    }

    private func shortcutRow(_ title: String, icon: String, detail: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: icon)
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            if let previous = Step(rawValue: step.rawValue - 1) {
                Button {
                    step = previous
                } label: {
                    Image(systemName: "chevron.left")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Back")
            }
            Button {
                if let next = Step(rawValue: step.rawValue + 1) {
                    step = next
                } else {
                    finish()
                }
            } label: {
                Text(step == .shortcuts ? "Start Using BetterShot" : "Continue")
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: 520)
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

private struct OnboardingCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
    }
}
