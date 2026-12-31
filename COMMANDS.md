# Study Buddy — Quick Commands

## 1. Refresh Windows PATH (if `flutter` is not recognized)
```powershell
\$env:Path = [System.Environment]::GetEnvironmentVariable("Path","Machine") + ";" + [System.Environment]::GetEnvironmentVariable("Path","User")
```

## 2. Check Setup & Packages
```powershell
flutter doctor
flutter pub get
```

## 3. Run App in Chrome
With API key passed via terminal:
```powershell
flutter run -d chrome --dart-define=GEMINI_API_KEY=YOUR_ACTUAL_KEY_HERE
```

Standard run (if API key is inside `gemini_service.dart`):
```powershell
flutter run -d chrome
```

## 4. Live Terminal Shortcuts (While App is Running)
- `r` -> Hot Reload (instant UI refresh)
- `R` -> Hot Restart (full app state reset)
- `q` -> Quit / Stop app
