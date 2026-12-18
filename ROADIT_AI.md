# Roadit AI: Driving Mode and Voice Assistant

## What runs where (iOS rules, checked against Apple docs and DTS answers)

| Situation | What iOS allows | What Roadit does |
|---|---|---|
| Drive detected, Roadit **in background** (phone in pocket, car Bluetooth connects) | Background location keeps the app running. **Starting the microphone is blocked** (`AVAudioSession.ErrorCode.cannotStartRecording`). **Starting a Live Activity is blocked** (`ActivityAuthorizationError.visibility`). | Driving Mode turns on and the assistant becomes *ready* (mic stays off). A notification says Driving Mode is on and points to Siri. The Live Activity starts the moment Roadit is opened. |
| Drive detected, Roadit **on screen** (phone in a mount) | Mic and Live Activity can start. | Live Activity starts, the assistant screen opens, and if "Hey Roadit" is on, on-device wake listening begins. |
| Hands-free session already running, then phone locked / app backgrounded | A recording session that started in the foreground may **continue** in the background (`audio` background mode). | Keeps listening on-device for "Hey Roadit" until the drive ends. iOS shows its orange mic dot; Roadit shows "Mic on". |
| Phone call / Siri interrupts | Session is interrupted; resuming afterwards may be allowed. | Tries to resume; if iOS refuses, shows "Hands-free paused" in the app and Live Activity. |
| "Hey Siri, ask Roadit…" any time, locked or not | Siri owns the mic; the App Intent runs in Roadit's process in the background. | Fully hands-free answers from real data. **This is the always-available path.** |
| Live Activity "Stop" | `LiveActivityIntent` runs in the app process from the Lock Screen. | Stops speech and turns the mic off immediately. |
| Live Activity "Talk" | Opening the app is required to start the mic. | Opens Roadit and starts listening (unlock needed if locked). |

**No always-on custom wake word from a cold background.** iOS has no public API for that; only "Hey Siri" can wake from nothing. The closest supported alternatives are implemented: Siri App Shortcuts (always), plus an opt-in on-device "Hey Roadit" listener that runs for the whole drive once Roadit has been opened during it.

**CarPlay:** iOS 26.4 added a CarPlay "voice-based conversational app" category (entitlement `com.apple.developer.carplay-voice-based-conversation`). It needs Apple's approval and a paid developer account, so it isn't usable with the unsigned/sideloaded build. `RoaditVoiceService` is structured so a CarPlay `CPVoiceControlTemplate` scene can drive it later.

## Entitlements / Info.plist
No special entitlements are needed for this build:
- `NSMicrophoneUsageDescription`, `NSSpeechRecognitionUsageDescription` (added)
- `NSSupportsLiveActivities` (added), plus the `RoaditWidgets` widget extension target
- `UIBackgroundModes`: `location`, `audio` (already present)
- `CFBundleURLTypes`: `roadit://` (Live Activity and notification deep links)
- App Intents / App Shortcuts need no Siri entitlement.

## Modules (Roadit/Assistant)
| File | Role |
|---|---|
| `RoaditAudioSessionManager` | Single owner of `AVAudioSession`: idle / prompt / conversation. Refuses to start recording in the background. Car mic (HFP) for short questions; iPhone mic + A2DP for all-drive listening so music quality isn't degraded. |
| `RoaditSpeechRecognition` | `SFSpeechRecognizer` + `AVAudioEngine`. Command capture with silence endpointing, on-device "Hey Roadit" wake listening with task rotation, "stop" barge-in with echo cancellation. Buffers are never stored. |
| `RoaditSpeechOutput` | One `AVSpeechSynthesizer` for the whole app (camera alerts included), immediate stop. |
| `RoaditCommandParser` | Deterministic language understanding (unit tested). |
| `RoaditDataProvider` | Real SwiftData queries + live `DriveTracker` state. |
| `RoaditAIService` | Answers from data; multi-turn reminders; `RoaditLanguageModel` protocol for a future LLM, which gets grounded facts and only handles what the parser doesn't. |
| `RoaditVoiceService` | Conversation state machine, mute/stop, interruptions. |
| `RoaditDrivingMode` | Follows the existing `DriveTracker` (no second detector). |
| `RoaditLiveActivityManager` | ActivityKit start/update/end with the foreground rule. |
| `RoaditAssistantIntent` | Siri / Shortcuts intents and 10 App Shortcut phrases. |
| `OHGOClient` (Services) | Ohio DOT cameras + incidents. Key from Keychain or build secret. |

## Changes to existing code (all small)
- `RoaditApp`: builds objects through `RoaditServices` (same objects, same order).
- `DriveTracker`: publishes `lastLocation`.
- `CarConnectionMonitor`: compares Bluetooth device address, so switching to the car mic (A2DP → hands-free) doesn't look like leaving the car. Session setup moved to the audio manager.
- `SpeechService`: forwards to Roadit AI (alerts wait while you're mid-question).
- `CameraRepository`: OHGO cameras when a key is set, sample cameras otherwise.
- `Vehicle`: optional `odometerMiles` / `odometerSetAt`. New `MaintenanceReminder` model. Both migrate automatically.
- Views: assistant button on Home, Roadit AI section in Settings, odometer + maintenance in Garage.

## Testing in stages (on device)
1. **Audio + speech**: Settings → Roadit AI → allow permissions. Home → waveform → tap → "How far have I driven?" Check the answer matches the Stats tab.
2. **Car audio**: connect the car Bluetooth and ask again; the answer should play in the car. The drive must not end while talking (the Bluetooth address fix).
3. **Driving Mode**: with Roadit open, start a drive (or use the ▶ button on Home): assistant opens, Live Activity appears. Lock the phone; tap Stop on the Lock Screen.
4. **Background start**: close Roadit and drive off. Expect the "Driving Mode is on" notification, no Live Activity yet; open Roadit and the Live Activity appears.
5. **Siri**: phone locked: "Hey Siri, ask Roadit" → "summarize my last drive".
6. **Hands-free**: enable "Hey Roadit", open Roadit, start a drive, lock the phone, say "Hey Roadit, how's traffic ahead?"
7. **OHGO**: paste your key in Settings → Roadit AI; the Cameras tab should fill with Ohio DOT cameras.
