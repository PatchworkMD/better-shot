import SwiftUI

@main
struct BetterShotMobileApp: App {
    init() {
        // A pre-Keychain build may have left the bearer token in
        // UserDefaults; move it once and purge the plaintext copy.
        MobileAgentPreferences.migrateLegacyBearerToken()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(MobileAgentPreferences.onboardingCompleteKey) private var onboardingComplete =
        MobileAgentPreferences.onboardingCompleteDefault
    @State private var store = ScreenshotLibraryStore()
    @State private var settingsPresented = false
    @State private var settingsVisible = false
    @State private var showOnboardingAfterSettings = false
    @State private var shortcut = MobileShortcutRoute.shared

    var body: some View {
        NavigationStack {
            if onboardingComplete {
                ScreenshotReelView(
                    store: store, settingsPresented: settingsPresented,
                    markupRequest: scenePhase == .active && !settingsVisible ? shortcut.markupRequest : nil
                )
                    .navigationTitle("BetterShot")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                settingsVisible = true
                                settingsPresented = true
                            } label: {
                                Label("Settings", systemImage: "gearshape")
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                        }
                    }
            } else {
                MobileOnboardingView(store: store) { onboardingComplete = true }
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { store.refresh() }
        }
        .onChange(of: shortcut.markupRequest) { _, request in
            if request != nil { settingsPresented = false }
        }
        .sheet(isPresented: $settingsPresented, onDismiss: {
            settingsVisible = false
            if showOnboardingAfterSettings {
                showOnboardingAfterSettings = false
                onboardingComplete = false
            }
        }) {
            MobileSettingsView {
                showOnboardingAfterSettings = true
                settingsPresented = false
            }
        }
    }
}

extension View {
    /// Liquid Glass on iOS 26, ultra-thin material everywhere else, so the
    /// app keeps its depth on current systems and adopts the newest look
    /// the day it runs there.
    @ViewBuilder
    func liquidGlass() -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect()
        } else {
            self.background(.ultraThinMaterial)
        }
    }
}
