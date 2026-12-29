import Foundation
import UniformTypeIdentifiers

/// Off-by-default preferences for the Agent Toolkit, which prepares compact
/// derived copies of captures for language-model paste targets. Agent output
/// never rewrites raw masters, the library, or normal exports.
enum AgentToolkitSettings {
    static let enabledKey = "agentToolkit.enabled"
    static let longEdgeKey = "agentToolkit.longEdge"
    static let includeOCRKey = "agentToolkit.includeOCR"
    static let includeMetadataKey = "agentToolkit.includeMetadata"
    static let targetKey = "agentToolkit.target"

    static let defaultLongEdge = 1568

    enum Target: String, CaseIterable {
        case generic = "Generic LLM"
        case claude = "Claude"
        case codex = "Codex"
        case gemini = "Gemini"
        case custom = "Custom"

        /// Containers beyond JPEG and PNG that this destination reliably
        /// accepts. JPEG and PNG are always tried when ImageIO can write them;
        /// these are offered only when the destination also takes them.
        nonisolated var additionalCodecs: [UTType] {
            switch self {
            case .generic: []
            case .claude, .codex: [.webP]
            case .gemini, .custom: [.webP, .heic]
            }
        }
    }
}
