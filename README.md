# Roadit
1. Push this folder to a GitHub repo (branch `main`).
2. (Optional) Add your Ohio DOT key as a repository secret: Settings → Secrets and variables → Actions → New secret, name `OHGO_API_KEY`. You can instead paste it in the app later (Settings → Roadit AI).
3. Actions -> "Build unsigned IPA" runs automatically (or run manually). A second job runs the unit tests.
4. Download the `Roadit-unsigned-ipa` artifact, unzip, and sideload `Roadit.ipa` with AltStore / Sideloadly / TrollStore (they sign it for you). The IPA now contains a widget extension (for the Live Activity); your sideloading tool signs it too. With a free Apple ID that uses 2 of your 3 App IDs.
5. On the phone: Settings -> Roadit -> Location -> Always. Open Roadit -> profile icon -> connect to your car's Bluetooth -> "Use current Bluetooth connection as my car".
6. Roadit AI: profile icon -> Roadit AI -> "Allow microphone & speech recognition". Optionally turn on "Hey Roadit" hands-free.

## Roadit AI
Tap the waveform button on Home, or just start driving with Roadit open. Siri also works with the phone locked:
"Hey Siri, ask Roadit" → "How far did I drive this week?"

See [ROADIT_AI.md](ROADIT_AI.md) for architecture and iOS background limits.
