# AI Study Buddy — Patched `lib/` Files (Standalone Fast Mode)

Replace the matching files inside your Flutter project's `lib/` folder (zero backend required, zero new packages needed):

- `lib/models.dart` — Fixed Roman-script Hinglish TTS locale (`hi-IN` → `en-IN`) and added `ReplySpeed { fast, smart }`.
- `lib/study_api_service.dart` — Uses `v1beta/interactions` directly on device:
  - **Fast mode (default for voice):** `gemini-3.5-flash-lite` (`thinking_level: "minimal"`) with strict proofreading/grammar rules and max 25-word spoken replies (~90–130 chars instead of 281 chars, cutting TTS latency sharply).
  - **Smart mode (toggle in Buddy Settings) & PDF/image scanning:** `gemini-helium`.
  - **Direct audio turn:** `streamAudioTutorReply()` skips the separate STT HTTP round-trip (`HEARD:`/`REPLY:` format).
  - **Natural voice:** `gemini-3.8-flash-lite-tts` with `speech_metadata` + `speech_config`, WAV header check (`RIFF`), persona-matched voices (`Kore`, `Charon`, `Zephyr`), and surfaced `lastTtsError`.
  - `[StudyBuddy Timing]` console logs showing exact TTFT, LLM, TTS, and model name per turn.
- `lib/main.dart` — 2-part overlapped TTS wired into **both** mic turns and `_sendToBuddy()` (starter greeting & quick chips), shortened starter greeting, `Response Speed` (`Fast` / `Smart`) toggle inside Buddy Settings, smooth `Thinking…` → `Speaking…` status, fixed `_cleanForSpeech()` regex, and transparent SnackBar fallback if Gemini TTS ever fails.
- `lib/storage_service.dart`, `lib/gemini_service.dart`, `lib/live_voice_service.dart` — Included unchanged so your `lib/` folder is complete.

## After replacing
Run:
```bash
flutter clean
flutter pub get
flutter run
```
