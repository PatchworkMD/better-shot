# BetterShot Mobile

BetterShot Mobile is the iOS companion to the BetterShot Mac app: an
instant reel of your latest screenshots, Apple Pencil markup with spatial
voice pins, and one-tap delivery of compact AI-ready bundles.

Version 0.1.0 (1). iOS 17 or later.

## The reel

Open the app and the newest screenshots are already there. The reel reads
photo library metadata only, so it appears immediately; nothing is ever
written back to your library. Tap screenshots to select them in order
(`1`, `2`, `3` badges), watch the live savings pill (`11.4 MB → 310 KB · -97%`)
as the compact Agent Toolkit copy is prepared, and pick the target agent
(Generic AI, Claude, Codex, Gemini, Custom) from the top bar.

## Markup studio

Push **Markup** to open the newest or first-selected screenshot.

- **PencilKit ink** with red, amber, and blue pens. A Pencil Only toggle
  keeps palms off the canvas; turn it off and fingers ink too.
- **Smart shapes**: arrows, circles, and redaction boxes, captured as
  vectors and rendered at full resolution on export.
- **Voice pins**: press the microphone and talk while you circle. Speech
  is transcribed on device — SpeechAnalyzer on iOS 26, with an
  SFSpeechRecognizer fallback that requires on-device recognition — and the
  numbered pin lands on the centroid of your newest stroke. Each pin gets
  a 2x cropped detail inset so small interface text stays legible after the
  long-edge cap.
- **Auto-redaction**: before any compression, Vision OCR scans the capture
  for API keys, tokens, emails, and phone numbers, and covers every match
  with a solid box. Solid coverage, not blur: blur can bleed the edges of
  short strings.

## Delivery

- **Copy Bundle** writes a multi-item pasteboard bundle: compressed image
  parts, detail insets after their parent image, and a structured Markdown
  summary with numbered voice pin transcripts and OCR text. Paste it
  straight into any AI chat or editor.
- **Share** opens the iOS share sheet.
- **Send** finds BetterShot decks on the local network through Bonjour
  (`_bettershot-deck._tcp`) and posts the exact `manifest.json` + sha256
  `/v1/batch` wire contract, or sends to a generic relay endpoint you
  configure in Settings.

The Action Button, Control Center, and Back Tap can all open the reel
through the BetterShot shortcut.

## Compression and privacy

The reel's copies come from the same Agent Toolkit as the Mac app:
metadata stripped (EXIF, GPS, XMP dropped), long edge capped (default
1568 px), smallest exact-size encoding wins, tall captures tiled with an
explicit truncation count. Originals are never modified.

Everything runs on device: OCR, redaction, and speech recognition. The
only network traffic is the batch you explicitly send to a deck or relay.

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
