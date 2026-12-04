# Lensline

A teleprompter for the Mac notch. The script sits under the camera and follows your voice.
Native Swift/SwiftUI/AppKit. macOS 14 or later. No accounts, no network, no paywall.

**Download and setup guide:** https://ssnemani29.github.io/Lensline/

## Build and run

```bash
xcodegen generate
xcodebuild -project Lensline.xcodeproj -scheme Lensline -configuration Release -derivedDataPath build build
open build/Build/Products/Release/Lensline.app
```

Run the tests: `xcodebuild -project Lensline.xcodeproj -scheme Lensline -derivedDataPath build test`

## How the parts connect

```mermaid
flowchart LR
    Mic[Microphone] --> VI[VoiceInput<br/>noise gate, level]
    VI --> SS[SpeechStream<br/>on-device SFSpeechRecognizer]
    SS --> PC[PrompterController<br/>session state]
    PC --> SM[ScriptMatcher<br/>fuzzy local alignment]
    SM --> PC
    PC --> Panel[PrompterPanel<br/>notch window, Ghost Mode]
    Panel --> TV[PrompterTextNSView<br/>TextKit, 60 fps scroll]
    HK[HotKeyCenter<br/>Carbon global keys] --> AM[AppModel]
    Intents[Siri / Shortcuts / lensline:// URLs] --> AM
    Cam[CameraMonitor] --> AM
    AM --> PC
    PB[PresentationBridge<br/>Keynote, PowerPoint] <--> PC
    SCK[System audio<br/>ScreenCaptureKit] --> CE[CaptionEngine] --> Panel
    Store[ScriptStore<br/>JSON in Application Support] --> PC
    Store --> UI[Library, Editor, Polish,<br/>Rehearse, Memorize, Settings]
```

- The microphone feeds the speech engine. The engine sends words to the controller.
- The matcher finds your place in the script. Small steps need one word. Large jumps need 3–4 matched words.
- The text view moves the reading line to that place with a smooth spring.
- Shortcuts, Siri, URLs and the camera all go through `AppModel`.

## Shortcuts (defaults, change them in Settings › Shortcuts)

| Action | Keys | Works |
|---|---|---|
| Show or hide prompter | ⌘⇧Space | everywhere |
| Pause / resume | ⌃⌥Space | while open |
| Faster / slower (auto scroll) | ⌥↑ / ⌥↓ | while open |
| Back / forward one line | ⌃⌥↑ / ⌃⌥↓ | while open |
| Next / previous slide | ⌃⌥→ / ⌃⌥← | while open |
| Start again | ⌃⌥R | while open |
| Switch scroll mode | ⌃⌥M | while open |
| Captions / Ghost Mode | ⌃⌥C / ⌃⌥G | while open |

URLs: `lensline://start?script=<id>`, `stop`, `toggle`, `pause`, `resume`, `next`, `previous`, `restart`.

## Data

Scripts: `~/Library/Application Support/Lensline/library.json`. Settings: `defaults read app.lensline.Lensline`.
