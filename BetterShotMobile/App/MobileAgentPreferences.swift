import Foundation

/// Mobile Agent Toolkit preferences, persisted through the same storage
/// keys and stable lowercase target IDs the Mac app uses, including the
/// legacy display-name migration. iOS sandboxes its own defaults, so the
/// keys never collide with a paired Mac. UserDefaults is thread-safe, so
/// these helpers stay callable from any context.
enum MobileAgentPreferences {
    static let autoRedactKey = "mobileAgent.autoRedact"
    static let pencilOnlyKey = "mobileAgent.pencilOnly"
    static let relayURLKey = "mobileAgent.relayURL"
    static let relayTokenKey = "mobileAgent.relayToken"

    /// Reads the persisted target through the shared migration, falling
    /// back to the generic destination.
    static func loadTarget() -> AgentToolkitSettings.Target {
        guard let raw = UserDefaults.standard.string(forKey: AgentToolkitSettings.targetKey),
              let target = AgentToolkitSettings.Target(persistedValue: raw) else { return .generic }
        return target
    }

    /// Stores the stable lowercase storage ID, never the display name.
    static func storeTarget(_ target: AgentToolkitSettings.Target) {
        UserDefaults.standard.set(target.rawValue, forKey: AgentToolkitSettings.targetKey)
    }
}
