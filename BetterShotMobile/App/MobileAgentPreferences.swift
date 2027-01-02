import Foundation
#if os(iOS)
import UIKit
#endif

/// Mobile Agent Toolkit preferences, persisted through the same storage
/// keys and stable lowercase target IDs the Mac app uses, including the
/// legacy display-name migration. iOS sandboxes its own defaults, so the
/// keys never collide with a paired Mac. UserDefaults is thread-safe, so
/// these helpers stay callable from any context. The one secret — the
/// paired deck/relay bearer token — never touches UserDefaults; it lives
/// in the Keychain through `MobileKeychain`.
enum MobileAgentPreferences {
    static let autoRedactKey = "mobileAgent.autoRedact"
    static let pencilOnlyKey = "mobileAgent.pencilOnly"
    static let onboardingCompleteKey = "bettershot.mobile.onboardingComplete"
    static let onboardingCompleteDefault = false
    static let relayURLKey = "mobileAgent.relayURL"
    /// Legacy UserDefaults key for the bearer token. New builds keep it
    /// only for the one-time Keychain migration, then purge it.
    static let relayTokenKey = "mobileAgent.relayToken"
    static let deckTLSKey = "mobileAgent.deckTLS"

    // MARK: Target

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

    // MARK: Live values

    static var autoRedact: Bool {
        UserDefaults.standard.object(forKey: autoRedactKey) as? Bool ?? true
    }

    #if os(iOS)
    @MainActor static var pencilOnlyDefault: Bool {
        pencilOnlyDefault(isPhone: UIDevice.current.userInterfaceIdiom == .phone)
    }
    #endif

    static func pencilOnlyDefault(isPhone: Bool) -> Bool {
        !isPhone
    }

    /// Validates a user-configured relay URL: must use http/https and include a host.
    static func validatedRelayURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    /// Prefer TLS for Bonjour deck connections; off by default because
    /// plain deck receivers announce themselves over TCP.
    static var deckTLSEnabled: Bool {
        UserDefaults.standard.object(forKey: deckTLSKey) as? Bool ?? false
    }

    // MARK: Paired bearer token

    /// The paired bearer token for deck and relay sends, kept only in the
    /// Keychain. Nil when nothing is paired.
    static var pairedBearerToken: String? {
        guard let token = MobileKeychain.readPairedToken(), !token.isEmpty else { return nil }
        return token
    }

    /// Stores the paired token in the Keychain; an empty value removes it.
    /// Returns false only when the Keychain refuses the write, so callers
    /// can tell the user instead of silently losing a secret.
    @discardableResult
    static func storePairedToken(_ token: String) -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            MobileKeychain.deletePairedToken()
            return true
        }
        do {
            try MobileKeychain.savePairedToken(trimmed)
            return true
        } catch {
            return false
        }
    }

    /// One-time migration: an older build kept the bearer token in
    /// UserDefaults; move it into the Keychain and purge the defaults
    /// entry so the secret never lingers in plaintext.
    static func migrateLegacyBearerToken() {
        let defaults = UserDefaults.standard
        guard let legacy = defaults.string(forKey: relayTokenKey), !legacy.isEmpty else { return }
        if pairedBearerToken == nil {
            try? MobileKeychain.savePairedToken(legacy)
        }
        defaults.removeObject(forKey: relayTokenKey)
    }
}

extension MobileAgentPreferences {
    /// Export options derived live from user preferences. The reel and
    /// markup studio build these at export time — never caching them —
    /// so every Settings toggle reaches the exporter immediately, without
    /// a relaunch.
    struct ExportOptions: Equatable, Sendable {
        let longEdge: Int
        let includeOCR: Bool
        let includeMetadata: Bool
        let autoRedact: Bool

        init(longEdge: Int = AgentToolkitSettings.defaultLongEdge,
             includeOCR: Bool = true,
             includeMetadata: Bool = true,
             autoRedact: Bool = true) {
            self.longEdge = longEdge
            self.includeOCR = includeOCR
            self.includeMetadata = includeMetadata
            self.autoRedact = autoRedact
        }

        /// Reads the live values from `defaults` (`.standard` in the app;
        /// an isolated suite in tests).
        init(defaults: UserDefaults) {
            self.init(
                longEdge: defaults.object(forKey: AgentToolkitSettings.longEdgeKey) as? Int
                    ?? AgentToolkitSettings.defaultLongEdge,
                includeOCR: defaults.object(forKey: AgentToolkitSettings.includeOCRKey) as? Bool ?? true,
                includeMetadata: defaults.object(forKey: AgentToolkitSettings.includeMetadataKey) as? Bool ?? true,
                autoRedact: defaults.object(forKey: MobileAgentPreferences.autoRedactKey) as? Bool ?? true)
        }

        /// The live app-wide values.
        static func live() -> ExportOptions {
            ExportOptions(defaults: UserDefaults.standard)
        }
    }
}

struct BatchCacheKey: Equatable {
    let selection: [String]
    let target: AgentToolkitSettings.Target
    let options: MobileAgentPreferences.ExportOptions
}
