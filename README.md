# Dictate (Faber Port)

A native macOS 15+ voice dictation menubar app ported from `~/work/ianzepp/dictate` to **Faber → Swift** (`faber emit --package -t swift`), exercising a broad set of real Apple desktop SDK frameworks through a typed, compiler-generated `protocol FaberHost`.

## Apple SDK Surfaces Exercised

Beyond `diskwatch-faber` (`NSStatusItem`, `NSMenu`, `UNUserNotificationCenter`, `FSEventStream`), `dictate-faber` exercises:

- **AVFoundation** (`AVCaptureDevice` Microphone TCC authorization + `AVAudioEngine` live 16 kHz capture & real-time RMS level metering)
- **CoreAudio / AudioToolbox** (`VolumeDucker` system output volume fading + crash recovery)
- **Speech.framework** (`SFSpeechRecognizer` on-device speech recognition + TCC Speech authorization)
- **NSEvent / CGEvent / ApplicationServices** (`AXIsProcessTrusted` Accessibility prompt, global & local `.flagsChanged` modifier key monitoring, `CGEventSource.flagsState` live polling, synthetic `Cmd+V` paste injection)
- **NSPasteboard** (clipboard copy + transactional paste with delayed restoration via `changeCount`)
- **UserDefaults** (persisted `twoPass` preference and audio ducking crash-recovery entries)
- **URLSession** (async OpenAI-compatible HTTP JSON cleanup client + `/models` health polling)
- **Custom AppKit UI** (floating non-activating `NSPanel` pill with live 5-bar `LevelMeter` + custom `NSMenuItem.view` `StatusRowView` and `RecentTranscriptView`)

## Architecture

All domain logic, DSP, binary encoding, text diffing, cleanup drift guards, config parsing, and application state transitions live in pure Faber (`src/*.fab`):

- `src/apple.fab` — 37 `@faberlang/apple:*` `answer ... external` host contracts
- `src/audio.fab` — 30 ms `-50 dBFS` speech VAD (`voiced_seconds` / `has_speech`), binary RIFF/WAVE PCM16 mono encoder (`list<u8>`), and CoreAudio ducking fade math
- `src/hotkey.fab` — Modifier bitmask definitions (`fn`, `right_option`, etc.) and edge/poll `HoldTracker`
- `src/matcher.fab` — Python `difflib.SequenceMatcher` (matching blocks, opcodes, ratio, autojunk)
- `src/cleanup.fab` — Literal word-boundary replacements, preamble/quote stripping, contraction/filler/negation drift guard, 40-word sentence chunking, few-shot prompt generation, and 2-line `MenuPreview` wrapping
- `src/config.fab` — Strict TOML parser (`[speech]`, `[cleanup]`, `[hotkey]`, `[debug]`, `[replacements]`)
- `src/main.fab` — Full `AppState` orchestration served via `@ianzepp/dictate:*` routes

## Build & Verify

```bash
./scripts/build-app.sh

# Validate real config
dist/Dictate.app/Contents/MacOS/DictateFaber --check-config ~/.config/dictate/config.toml

# Run pure-Faber core unit suite (Hotkey, VAD, WAV, Duck, Preview, Cleanup)
dist/Dictate.app/Contents/MacOS/DictateFaber --test-core

# Run all 1,254 Python/Swift golden parity cases against compiled Faber code
dist/Dictate.app/Contents/MacOS/DictateFaber --verify-golden ~/work/ianzepp/dictate/dictate/Tests/DictateCoreTests/Fixtures/cleanup-golden.json

# Launch the menubar app (uses com.ianzepp.dictate-faber so it won't collide with com.ianzepp.dictate)
open dist/Dictate.app
```
