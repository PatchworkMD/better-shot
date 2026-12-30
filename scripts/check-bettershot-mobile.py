#!/usr/bin/env python3
"""Structural checks for the BetterShot Mobile iOS target.

Verifies the cross-platform Agent Toolkit shim, the mobile app target
definition, and the deck wire contract, everywhere the Swift checks cannot
run (for example on Linux) and before them where they can.
"""
import re
import sys
from pathlib import Path

PORTABLE_FILES = [
    "Sources/AgentToolkit/AgentImageEncoder.swift",
    "Sources/AgentToolkit/AgentOCRRecognizer.swift",
    "Sources/AgentToolkit/AgentToolkitSettings.swift",
    "Sources/AgentToolkit/DeckAgentSavings.swift",
    "Sources/AgentToolkit/AgentDerivativeStore.swift",
    "Sources/AgentToolkit/AgentVideoTranscoder.swift",
]
BATCH_FILE = "Sources/AgentToolkit/AgentCaptureBatch.swift"
APP_SWIFT_ROOT = Path("BetterShotMobile/App")
PROJECT = "BetterShotMobile/project.yml"
DECK_SENDER = "BetterShotMobile/App/MacDeckSender.swift"
RECORDER = "BetterShotMobile/App/VoicePinRecorder.swift"
CANVAS = "BetterShotMobile/App/PencilCanvasRepresentable.swift"
LIBRARY_STORE = "BetterShotMobile/App/ScreenshotLibraryStore.swift"
KEYCHAIN = "BetterShotMobile/App/MobileKeychain.swift"
APPICON = "BetterShotMobile/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png"
APPICON_CONTENTS = "BetterShotMobile/Resources/Assets.xcassets/AppIcon.appiconset/Contents.json"
ASSETS_CONTENTS = "BetterShotMobile/Resources/Assets.xcassets/Contents.json"
PRIVACY_MANIFEST = "BetterShotMobile/Resources/PrivacyInfo.xcprivacy"
INFO_KEYS = [
    "NSPhotoLibraryUsageDescription",
    "NSMicrophoneUsageDescription",
    "NSSpeechRecognitionUsageDescription",
    "NSLocalNetworkUsageDescription",
]
BONJOUR_SERVICE = "_bettershot-deck._tcp"


def guarded_imports(text):
    """Yield (line_number, import_target, guarded) for AppKit/UIKit imports."""
    lines = text.splitlines()
    guard_stack = []
    for number, line in enumerate(lines, 1):
        stripped = line.strip()
        if stripped.startswith("#if"):
            guard_stack.append(stripped)
        elif stripped.startswith("#endif"):
            if guard_stack:
                guard_stack.pop()
        match = re.match(r"import\s+(AppKit|UIKit)\b", stripped)
        if match:
            guards = " ".join(guard_stack)
            yield number, match.group(1), "os(" in guards


def main(root):
    problems = []

    # Every portable Agent Toolkit file compiles on both platforms without
    # any UI framework import at all.
    for relative in PORTABLE_FILES:
        path = root / relative
        text = path.read_text()
        for number, target, guarded in guarded_imports(text):
            problems.append(f"{relative}:{number}: portable file imports {target}")
        for framework in ("NSPasteboard", "UIPasteboard", "NSView", "UIView"):
            if framework in text:
                problems.append(f"{relative}: portable file references {framework}")

    # The batch writer: AppKit stays behind os(macOS), UIPasteboard behind
    # os(iOS), and both branches share one section builder.
    text = (root / BATCH_FILE).read_text()
    for number, target, guarded in guarded_imports(text):
        if not guarded:
            problems.append(f"{BATCH_FILE}:{number}: {target} import must sit inside an os() guard")
    if "#if os(macOS)" not in text:
        problems.append(f"{BATCH_FILE}: missing #if os(macOS) writer guard")
    if "#if os(iOS)" not in text:
        problems.append(f"{BATCH_FILE}: missing #if os(iOS) writer guard")
    if "UIPasteboard" not in text:
        problems.append(f"{BATCH_FILE}: missing UIPasteboard multi-item writer")
    if "setItems" not in text:
        problems.append(f"{BATCH_FILE}: iOS writer must call setItems")
    for name in ("nonisolated static func prepare", "nonisolated static func section"):
        if name not in text:
            problems.append(f"{BATCH_FILE}: missing {name}")

    # Project spec: iOS 17, version 0.1.1 (2), privacy strings, Bonjour.
    project = (root / PROJECT).read_text()
    for needed in ["iOS: \"17.0\"", "MARKETING_VERSION: \"0.1.1\"", "CURRENT_PROJECT_VERSION: \"2\"",
                   "NSBonjourServices"] + INFO_KEYS:
        if needed not in project:
            problems.append(f"{PROJECT}: missing {needed}")
    if BONJOUR_SERVICE not in project:
        problems.append(f"{PROJECT}: missing {BONJOUR_SERVICE}")

    # No deprecated PencilKit API anywhere in the mobile app.
    for path in sorted(APP_SWIFT_ROOT.rglob("*.swift")):
        if "allowsFingerDrawing" in path.read_text():
            problems.append(f"{path.relative_to(root)}: deprecated allowsFingerDrawing")
    if "drawingPolicy" not in (root / CANVAS).read_text():
        problems.append(f"{CANVAS}: missing drawingPolicy")

    # Voice pins use on-device SFSpeechRecognizer with nonisolated
    # wrappers for the Objective-C callbacks.
    recorder_text = (root / RECORDER).read_text()
    if "requiresOnDeviceRecognition = true" not in recorder_text:
        problems.append(f"{RECORDER}: missing requiresOnDeviceRecognition")
    if "SFSpeechRecognizer" not in recorder_text:
        problems.append(f"{RECORDER}: missing SFSpeechRecognizer")
    for wrapper in ("installTap", "recognize", "requestMicrophonePermission", "requestSpeechAuthorization"):
        if f"nonisolated private static func {wrapper}(" not in recorder_text:
            problems.append(f"{RECORDER}: {wrapper} must be nonisolated")

    # Deck wire contract: service type, endpoints, manifest, sha256, and a
    # bounded response read with an explicit timeout.
    sender_text = (root / DECK_SENDER).read_text()
    for needed in [BONJOUR_SERVICE, "/v1/batch", "manifest.json", "sha256", "verify(parts",
                   "readTimeout", "DeckSendError.timeout", "MobileAgentPreferences.pairedBearerToken"]:
        if needed not in sender_text:
            problems.append(f"{DECK_SENDER}: missing {needed}")

    # The bearer token lives in the Keychain, never in @AppStorage.
    for path in sorted(APP_SWIFT_ROOT.rglob("*.swift")):
        if "@AppStorage(MobileAgentPreferences.relayTokenKey)" in path.read_text():
            problems.append(f"{path.relative_to(root)}: bearer token must stay Keychain-only")
    keychain_text = (root / KEYCHAIN).read_text()
    for needed in ["kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly", "kSecClassGenericPassword"]:
        if needed not in keychain_text:
            problems.append(f"{KEYCHAIN}: missing {needed}")

    # The photo library is observed live and denied access gets recovery.
    store_text = (root / LIBRARY_STORE).read_text()
    for needed in ["PHPhotoLibraryChangeObserver", "photoLibraryDidChange", "PHPhotoLibrary.authorizationStatus"]:
        if needed not in store_text:
            problems.append(f"{LIBRARY_STORE}: missing {needed}")

    # App icon and privacy manifest: wired, present, and correctly shaped.
    if "path: Resources" not in project:
        problems.append(f"{PROJECT}: missing Resources source")
    if "ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon" not in project:
        problems.append(f"{PROJECT}: missing ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon")
    for needed, relative in [(APPICON, APPICON), (APPICON_CONTENTS, APPICON_CONTENTS),
                             (ASSETS_CONTENTS, ASSETS_CONTENTS), (PRIVACY_MANIFEST, PRIVACY_MANIFEST)]:
        if not (root / needed).is_file():
            problems.append(f"{relative}: missing file")
    if (root / APPICON).is_file():
        header = (root / APPICON).read_bytes()[:26]
        if header[:8] != b"\x89PNG\r\n\x1a\n":
            problems.append(f"{APPICON}: not a PNG")
        elif header[16:26] != bytes([0, 0, 4, 0, 0, 0, 4, 0, 8, 2]):
            problems.append(f"{APPICON}: must be 1024x1024 8-bit truecolor RGB with no alpha")
    if (root / APPICON_CONTENTS).is_file() and '"size" : "1024x1024"' not in (root / APPICON_CONTENTS).read_text():
        problems.append(f"{APPICON_CONTENTS}: missing the universal 1024x1024 single-size entry")
    if (root / PRIVACY_MANIFEST).is_file():
        privacy_text = (root / PRIVACY_MANIFEST).read_text()
        for needed in ["NSPrivacyTracking", "NSPrivacyAccessedAPICategoryUserDefaults", "CA92.1"]:
            if needed not in privacy_text:
                problems.append(f"{PRIVACY_MANIFEST}: missing {needed}")

    for problem in problems:
        print(problem)
    if problems:
        return 1
    print(f"BetterShot Mobile structure verified ({len(PORTABLE_FILES) + 1} shared files, iOS 17 target, {BONJOUR_SERVICE} wire contract)")
    return 0


if __name__ == "__main__":
    sys.exit(main(Path(sys.argv[1] if len(sys.argv) > 1 else ".")))
