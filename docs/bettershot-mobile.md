# BetterShot Mobile

BetterShot Mobile is the iOS companion to the BetterShot Mac app: an
instant reel of your latest screenshots, Apple Pencil markup with spatial
voice pins, and one-tap delivery of compact AI-ready bundles.

Version 0.1.2 (4). iOS 17 or later.

## The reel

On first launch, enable Photos access, preview Smart Auto-Redact, and
see how to set up shortcut controls. Use **Replay Onboarding** in Settings
to revisit the guide.

The reel updates when a screenshot is saved or the app returns to the
foreground. It selects the newest available screenshot on first load,
then keeps your tap order for Copy, Share, and Send. Tap the large preview
to open Markup Studio. The savings pill compares the original size with
the compact AI bundle. Use the target menu to set the bundle format.
BetterShot reads the Photos library without writing to it. With limited
access, the reel shows the screenshots you’ve allowed.

## Markup studio

Tap the hero preview or **Markup** to edit the first selected screenshot.

- **PencilKit ink** with red, amber, and blue pens. Finger drawing is on
  by default on iPhone. iPad defaults to Pencil Only. Switch input from
  the tool dock, undo individual edits, or tap **Clear** to clear the canvas.
- **Smart shapes**: arrows, circles, and solid redaction boxes appear on
  the canvas after you draw them and render at full resolution on export.
- **Voice pins**: press the microphone and talk while you circle. Speech
  is transcribed on device by `SFSpeechRecognizer` with on-device
  recognition required, and every Objective-C audio and speech callback
  runs in a `nonisolated` wrapper so none inherits MainActor isolation.
  The numbered pin lands on the centroid of your newest stroke. Each pin
  gets a 2x detail inset with the same aspect ratio as the capture, so
  small interface text stays legible after the long-edge cap.
- **Auto-redaction**: before any compression, Vision OCR scans the capture
  for API keys, tokens, emails, and phone numbers, and covers the whole
  matched line with a padded solid box. Solid coverage, not blur: blur can
  bleed the edges of short strings. Redaction fails closed — if the scan
  cannot be verified, the export stops instead of sharing unredacted
  pixels.

## Delivery

Copy, Share, and Send all run the same export pipeline, so redaction,
metadata stripping, voice pins, and detail insets apply to every route —
the share sheet never carries raw composed pixels. Delivery chrome adapts
to width and Dynamic Type: the primary action always fits and secondaries
never crowd, with touch targets of at least 44 pt.

- **Copy Bundle** writes a multi-item pasteboard bundle: compressed image
  parts, every ordered tile of tall scroll captures, detail insets after
  their parent image, and a structured Markdown summary with numbered
  voice pin transcripts and OCR text. Paste it straight into any AI chat
  or editor.
- **Share** opens the iOS share sheet with the prepared image parts,
  numbered Voice Pin transcripts, and OCR text when available. Auto-redaction
  covers matched lines in the images and in the delivered text.
- **More Actions → Share Proof Card** shares one PNG per capture with a redacted
  preview, a pinned detail or 2× center crop, and a Savings Receipt. Auto-redaction
  is required for every card. Vision tokens are estimated from preview pixels.
- **Send** finds BetterShot decks on the local network through Bonjour
  (`_bettershot-deck._tcp`) and posts the exact `manifest.json` wire
  contract — every tile and every detail inset carries its own sha256,
  verified before the first byte leaves the phone — or sends to a
  generic relay endpoint you configure in Settings. A paired bearer token
  authenticates both routes from the device Keychain, decks can prefer
  TLS, and the nearby connection and response both have deadlines.

In Shortcuts, add **Open BetterShot** to open the reel or **Markup Latest
Screenshot** to go straight to the newest available screenshot. Assign the
shortcut through Settings → Action Button on supported models,
Settings → Accessibility → Touch → Back Tap, or the Shortcut control in
Control Center on iOS 18 or later.

## Compression and privacy

The reel's copies come from the same Agent Toolkit as the Mac app:
metadata stripped (EXIF, GPS, XMP dropped), long edge capped (default
1568 px), smallest exact-size encoding wins, tall captures tiled with an
explicit truncation count. Every tile ships — nothing is dropped to the
first slice — and originals are never modified.

OCR, redaction, and speech recognition run on device. Copy uses the
device’s local clipboard. Use Share or Send to deliver the batch outside
BetterShot.
The paired bearer token lives only in this device's Keychain, and the app
declares its privacy surface in `PrivacyInfo.xcprivacy`: no tracking, no
collection, UserDefaults as the only required-reason API.

## Building

The iOS target lives in `BetterShotMobile/` and shares
`Sources/AgentToolkit/` with the Mac app — one checkout, zero
duplication.

```bash
brew install xcodegen
cd better-shot
xcodegen generate --spec BetterShotMobile/project.yml
open BetterShotMobile.xcodeproj
# Select the BetterShotMobile scheme and an iOS 17+ simulator, then build.
```

Checks:

- `scripts/check-bettershot-mobile.py` verifies the cross-platform shim,
  the target definition, and the deck wire contract (runs anywhere).
- `Tests/BetterShotMobileCoreCheck` (via `scripts/run-checks.sh`) covers
  inset math, manifest schema, sha256 integrity, secret redaction, and
  Agent Toolkit invariants (runs on macOS).
