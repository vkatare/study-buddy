# AI Study Buddy — Patched `lib/` Files (Standalone + Safe Networking)

Replace the matching files inside your Flutter project's `lib/` folder (zero backend required, zero new packages needed):

- `lib/study_api_service.dart` — Uses `https://generativelanguage.googleapis.com/v1beta/interactions`:
  - Sends the API key via the `x-goog-api-key` HTTP header (never `?key=...` in URLs).
  - Adds request/stream timeouts (`25s` requests, `40s` PDF/image scans, `25s` stream connect, `30s` stream idle).
  - Separates `SocketException` (via conditional import), `http.ClientException`, `TimeoutException`, and HTTP status codes (`400`/`401`/`403`/`404`/`429`/`5xx`).
  - Never leaks raw exceptions, URLs, headers, response bodies, or API keys into SnackBars, UI text, or logs.
  - Keeps Fast (`gemini-3.5-flash-lite`) vs Smart (`gemini-helium`) voice toggle, `gemini-3.5-transcribe` STT, and `gemini-3.8-flash-lite-tts` TTS (`speech_metadata` + `speech_config`, `RIFF` WAV header check).
- `lib/net_error_stub.dart` & `lib/net_error_io.dart` — Web-safe conditional helper so `SocketException` detection works on Android/iOS/desktop release APKs without breaking `flutter run -d chrome`.
- `lib/main.dart` — Friendly DNS/offline error messages with one-tap **Retry** SnackBar action (re-sends the recorded voice clip or prompt), clean voice/loading state reset on error, updated API key dialog hint, and sanitized error handling across voice, chat, and syllabus scanning.
- `lib/models.dart`, `lib/storage_service.dart`, `lib/gemini_service.dart`, `lib/live_voice_service.dart` — Complete matching `lib/` files with existing SharedPreferences keys preserved.

## Android release APK checklist (not included in this `lib/` ZIP)
Because `android/` is only in your local Flutter project, check these two files manually:

1. In `android/app/src/main/AndroidManifest.xml`, place this **directly inside `<manifest>`** (outside `<application>`):
   ```xml
   <uses-permission android:name="android.permission.INTERNET" />
   ```
   Also ensure `<application>` does **not** reference a restrictive `android:networkSecurityConfig` blocking `generativelanguage.googleapis.com`.
2. In `android/app/src/profile/AndroidManifest.xml`, Flutter usually declares `INTERNET` by default—leave it in place.
3. On your Android device, if you use Private DNS (e.g., an ad-blocking DNS), temporarily test with **Private DNS: Off** or **Automatic** if host lookup still fails.

## After rotating your API key
No real API key is hardcoded in `lib/`. Update it in either place:
- **In-app (recommended for standalone testing):** Tap the **Key** icon in the top bar and paste your new key (saved in `SharedPreferences` under `gemini_api_keys_raw`).
- **Build-time fallback:** Rebuild with `--dart-define=GEMINI_API_KEY=YOUR_NEW_KEY`.

## Rebuild & verify
```bash
flutter clean
flutter pub get
flutter build apk --release
```
