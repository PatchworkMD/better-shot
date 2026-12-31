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
            VStack(alignment: .leading, spacing: 18) {
                ProgressView(value: Double(step.rawValue), total: Double(Step.allCases.count))
                    .accessibilityLabel("Step \(step.rawValue) of \(Step.allCases.count)")
                Text(step.title)
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)

                switch step {
                case .reel: reelCard
                case .redaction: redactionCard
                case .shortcuts: shortcutsCard
                }
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .id(step)
        .safeAreaInset(edge: .bottom) {
            controls
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(.regularMaterial)
        }
        .navigationTitle("BetterShot")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: finish) {
                    Text("Skip").frame(minWidth: 44, minHeight: 44)
                }
            }
        }
    }

    private var reelCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "photo.stack")
                    .font(.title)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Screenshots appear automatically").font(.headline)
                    Text("Take a screenshot and open BetterShot to find it in your reel.")
                        .foregroundStyle(.secondary)
                }
            }
            Label("BetterShot reads your screenshots on this device and never writes to Photos. Copy stays on this device. Tap Send or Share to deliver a copy.", systemImage: "lock.shield")
                .font(.subheadline)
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
                        .frame(minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(requestingAccess)
            }
        }
        .modifier(OnboardingCard())
    }

    private var redactionCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Smart Auto-Redact detects and covers API keys, emails, phone numbers, and tokens on your device before export.")
            VStack(alignment: .leading, spacing: 8) {
                Label("Example preview", systemImage: autoRedact ? "checkmark.shield.fill" : "shield.slash")
                    .font(.caption.weight(.semibold))
                ForEach(["API key", "Email", "Phone", "Token"], id: \.self) { field in
                    LabeledContent(field) {
                        if autoRedact {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(.primary)
                                .frame(width: 78, height: 12)
                                .accessibilityLabel("Redacted")
                        } else {
                            Text("Visible").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .font(.subheadline)
            .padding(12)
            .background(.background, in: RoundedRectangle(cornerRadius: 12))
            Toggle("Smart Auto-Redact", isOn: $autoRedact)
                .frame(minHeight: 44)
            Text("Compact bundles can be around 85–95% smaller for Claude, ChatGPT, Gemini, and Codex. Savings depend on the screenshot.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .modifier(OnboardingCard())
    }

    private var shortcutsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("In Shortcuts, create a shortcut with BetterShot’s Open BetterShot or Markup Latest Screenshot action. Then assign it to a control you use.")
            shortcutRow("Action Button", icon: "button.programmable",
                        detail: "On supported iPhones, go to Settings → Action Button → Shortcut and choose your shortcut.")
            shortcutRow("Back Tap", icon: "hand.tap",
                        detail: "Go to Settings → Accessibility → Touch → Back Tap. Pick Double Tap or Triple Tap, then choose your BetterShot shortcut.")
            shortcutRow("Control Center", icon: "switch.2",
                        detail: "On iOS 18 or later, edit Control Center, tap Add a Control → Shortcut, and choose your BetterShot shortcut.")
            shortcutRow("Quick Markup", icon: "pencil.tip",
                        detail: "Tap the reel preview or run Markup Latest Screenshot. Draw with a finger or supported Apple Pencil, then add numbered Voice Pins with 2× detail crops.")
        }
        .modifier(OnboardingCard())
    }

    private func shortcutRow(_ title: String, icon: String, detail: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: icon)
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
        }
    }

    private var controls: some View {
        HStack {
            if let previous = Step(rawValue: step.rawValue - 1) {
                Button {
                    step = previous
                } label: {
                    Image(systemName: "chevron.left")
                        .frame(minWidth: 44, minHeight: 44)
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
            .padding(16)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
    }
}
