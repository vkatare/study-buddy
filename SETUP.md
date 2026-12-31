# Simple Gemini Study Buddy — Quick Setup

One API key (`GEMINI_API_KEY`), zero Sarvam, fast always-on hands-free voice chat with native Indian voices.

## What runs where
- **Homework photo & PDF scanning:** `gemini-3.5-flash-lite` (extracted once and saved)
- **Streaming Live hands-free voice chat (`/api/voice-turn-stream`):** `gemini-4-live` over a single Server-Sent Events (SSE) stream pushing progressive WAV audio, transcript, reply deltas, and completion with zero polling
- **Streaming text tutor chat (`/api/chat-stream`):** `gemini-3.5-flash-lite` (`thinking_level: "minimal"`) over SSE — Flutter queues and speaks the very first sentence as soon as it arrives while the rest generates
- **Fast speech-to-text (fallback / Instant mode):** `gemini-3.5-transcribe`
- **Background work:** chat history saves, cleanup, and next-turn socket pre-warming run asynchronously so they never block audio playback or streaming
- **Native Indian voices:**
  - **English / Hinglish:** `en-in-tutor-1`
  - **Hindi:** `hi-in-assistant-12`
  - **Marathi:** `mr-in-assistant-1`
  - **Tamil:** `ta-in-concierge-3`

## 1. Start the backend
Open a PowerShell window inside `backend/`:
```powershell
copy .env.example .env
# Edit .env and paste your GEMINI_API_KEY
npm install
npm start
```
The server runs on `http://localhost:3000`.

## 2. Run the Flutter app
Copy `pubspec.yaml` and `lib/*.dart` into your Flutter project, then open a second PowerShell window in your project root:
```powershell
flutter pub get
flutter run -d chrome
```
Tap the glowing orb to start hands-free Live voice immediately. Response text stays hidden during speech by default—tap **Transcript** anytime to view or hide it. Use the Settings icon to switch between **Gemini HD** (native Indian voice) and **Instant** (device voice), or change language (**Auto-Detect, English, Hinglish, Hindi, Marathi, Tamil**).
