import AppIntents
import Foundation
import Observation

/// Opens the screenshot reel from the Action Button, Control Center, or
/// Back Tap, so a burst is always one press away.
struct OpenBetterShotIntent: AppIntent {
    static let title: LocalizedStringResource = "Open BetterShot"
    static let description = IntentDescription("Opens the latest screenshots reel.")
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        .result()
    }
}

struct MarkupLatestScreenshotIntent: AppIntent {
    static let title: LocalizedStringResource = "Markup Latest Screenshot"
    static let description = IntentDescription("Opens your newest screenshot in Markup Studio.")
    static let openAppWhenRun = true
    @available(iOS 26.0, *)
    static let supportedModes: IntentModes = .foreground(.immediate)

    @MainActor func perform() async throws -> some IntentResult {
        MobileShortcutRoute.shared.markupRequest = UUID()
        return .result()
    }
}

/// Retains a request even when the intent launches the app before its reel
/// is mounted. The reel consumes it when it can present the selected image.
@MainActor
@Observable
final class MobileShortcutRoute {
    static let shared = MobileShortcutRoute()
    var markupRequest: UUID?

    private init() {}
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
        AppShortcut(
            intent: MarkupLatestScreenshotIntent(),
            phrases: ["Markup latest screenshot with \(.applicationName)"],
            shortTitle: "Markup Latest Screenshot",
            systemImageName: "pencil.tip"
        )
    }
}
