import AppIntents
import SwiftUI

/// Opens the screenshot reel from the Action Button, Control Center, or
/// Back Tap, so a burst is always one press away.
struct OpenBetterShotIntent: AppIntent {
    static let title: LocalizedStringResource = "Open BetterShot"
    static let description = IntentDescription("Opens the latest screenshots reel.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some PerformResult {
        .result()
    }
}

struct BetterShotShortcuts: AppShortcutsProvider {
    @AppShortcutsBuilder
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenBetterShotIntent(),
            phrases: ["\(.applicationName) reel"],
            shortTitle: "Open Reel",
            systemImageName: "photo.on.rectangle.angled"
        )
    }
}
