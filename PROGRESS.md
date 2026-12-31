# AI Study Buddy — Project Progress & Resume Guide

**Last Updated:** December 2, 2026  
**Environment:** Windows Laptop | VS Code Profile: `Study Buddy App` | Flutter `3.50.1` (`package:material_ui/material_ui.dart`) | Chrome Web

---

## 1. Core App Vision
* **Concept:** An audio-only AI Study Buddy (no avatar/face) that keeps students focused, motivated, and accountable during study sessions.
* **Key Features:**
  * **Syllabus Scanner:** Extracts subjects, chapters, and topics from uploaded **PDFs or images** using Gemini, plus manual topic entry.
  * **Smart Timetable Generator:** Splits syllabus topics across days based on daily free hours and days remaining.
  * **Audio-First Focus Mode:** Conversational AI study partner supporting **Hinglish, Hindi, Marathi, Tamil, Telugu, and Punjabi** across three personas (*Friendly Classmate*, *Strict Senior*, *Calm Mentor*).
  * **Study Techniques & Guardrails:** Suggests active recall (*"read once, write once"*), motivates the user when they try to close/exit the app early, and strictly ignores/refuses to echo or learn any abusive language.

---

## 2. Installed Packages & Gemini Models
* **`googleai_dart`:**
  * Syllabus extraction & conversational brain: `gemini-3.5-flash-lite`
  * Native human-like Indian voice synthesis: `gemini-2.5-flash-preview-tts` (`ResponseModality.audio`, wrapped in a 44-byte RIFF/WAV header at 24kHz)
* **`file_picker` (v12+):** Used `FilePicker.pickFiles` + `pickedFile.readAsBytes()` for syllabus PDFs and photos.
* **`speech_to_text`:** Hands-free microphone input in Focus Mode.
* **`flutter_tts` & `audioplayers`:** Voice playback (`audioplayers` plays Gemini's native WAV audio bytes via `BytesSource`).

---

## 3. Current File Status
* **`COMMANDS.md`:** Saved in project root with PATH refresh, `flutter doctor`, `flutter pub get`, and `flutter run` commands.
* **`lib/gemini_service.dart`:**
  * `extractSyllabusFromFile(bytes, mimeType)` — Working (tested with syllabus PDF/photo).
  * `askStudyBuddy(...)` — Working (multilingual, active recall tips, exit motivation, anti-abuse rules).
  * `generateHumanVoice(...)` + `_wrapPcmInWav(...)` — Added (uses `ResponseModality.audio`; verify `part.inlineData.data` vs `part.blob.data` if any analyzer squiggle remains).
* **`lib/main.dart`:**
  * **Tab 1 (Syllabus):** Complete & working.
  * **Tab 2 (Timetable):** Complete & working.
  * **Tab 3 (Focus Mode):** Scrollable audio-first UI with language/persona dropdowns, mute toggle, *"Simulate 'Try to Close App' Nudge"*, live captions, hands-free mic button, and `AudioPlayer` integration.

---

## 4. Exact Next Steps
1. **Verify & Test Gemini Native Audio:** Check `lib/gemini_service.dart` for any remaining field squiggle on `InlineDataPart`, restart Chrome (`flutter run -d chrome --dart-define=GEMINI_API_KEY=...`), and test the natural Indian human voice in Focus Mode.
2. **Add Local Persistence (`shared_preferences`):** Save uploaded syllabus topics and generated timetables locally so data persists across refreshes/restarts.
3. **Android Device Testing:** Set up Android Command-Line Tools and connect a physical Android phone via USB to test real push-notification reminders and actual app-exit/background detection.
