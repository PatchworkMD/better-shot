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

/// One stack: the reel up front, the markup studio one push away, settings
/// a sheet. Unchanged from iPhone compact widths through Duo and Fold
/// widths to iPad regular widths.
struct RootView: View {
    @State private var settingsPresented = false

    var body: some View {
        NavigationStack {
            ScreenshotReelView(settingsPresented: $settingsPresented)
                .navigationTitle("BetterShot")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            settingsPresented = true
                        } label: {
                            Label("Settings", systemImage: "gearshape")
                        }
                    }
                }
        }
        .sheet(isPresented: $settingsPresented) {
            MobileSettingsView()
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
