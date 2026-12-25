---
name: gemma-kitt-voice-butler
description: >-
  Guide, architecture patterns, and troubleshooting runbooks for developing, debugging,
  and deploying the offline on-device KITT voice butler (Vosk wake word & STT, LiteRT-LM
  Gemma 4 E2B, Mobilerun Portal accessibility service) on Android devices (e.g. Black Shark 4 / JoyUI).
  Covers audio pipeline synchronization, silence detection state machines, acoustic feedback suppression,
  hardware mic routing, and zero-touch ADB operations.
---

# Gemma KITT: Offline On-Device Voice Butler Engineering Guide

This skill documents the engineering patterns, failure modes, and operational runbooks for developing, debugging, and deploying **KITT**—a hands-free, fully offline on-device AI butler running on Android (specifically tested on the Black Shark 4 under JoyUI / Android 11 with dead touchscreen).

---

## 1. System Architecture

```
┌─────────────────────────────────────────────────────────────────────────────┐
│ Android Device (Black Shark 4 / JoyUI, Android 11)                          │
│                                                                             │
│  KITT App (Flutter 3.47 + Kotlin Native Service)                            │
│   ├── Audio Input: AudioRecord (VOICE_RECOGNITION, 16 kHz 16-bit Mono)      │
│   ├── Wake Word: Vosk (model-small-en-us-0.15, grammar-pinned ["kitt"])    │
│   ├── Command STT: Vosk free-form recognizer (0.22 model or 0.15 fallback)  │
│   ├── Brain: Google Gemma 4 E2B INT4 .litertlm via LiteRT-LM (CPU/XNNPACK)  │
│   ├── Loop: Pure Dart AgentLoop (strict JSON tool parser + guardrails)      │
│   ├── Tools: Mobilerun Portal (localhost:8080) + Native Android bridges     │
│   └── Output: Android TextToSpeech (TTS) + scanner sweep audio tone         │
└─────────────────────────────────────────────────────────────────────────────┘
```

---

## 2. Audio Pipeline & Voice State Machine: Critical Lessons Learned

### A. Initial Silence vs. Tail Silence (The "Deaf Butler" Bug)
* **Problem**: If the command capture phase initializes `lastActivityAt` to `commandStartedAt` and relies on a single short timeout (e.g., 2000 ms), the system mistakenly treats the user's natural breathing pause or thinking time after the wake word as "tail silence". It immediately closes the command window with `nothing heard`, reverts to the wake recognizer, and re-pins the grammar to `["kitt"]`. As a result, subsequent spoken words (e.g. *"what is my battery status"*) are completely ignored.
* **Resolution**:
  1. Maintain a `speechDetected: Boolean` flag initialized to `false` when entering command capture.
  2. Use a dedicated `COMMAND_INITIAL_TIMEOUT_MS = 5000L` window to give the user time to start speaking.
  3. Only begin measuring `COMMAND_TAIL_SILENCE_MS = 3000L` **after** speech is detected (`lastPartial.isNotEmpty()` or `acceptWaveForm` returns text).
  4. Overall utterance budget capped by `COMMAND_BUDGET_MS = 12000L`.

### B. Acoustic Feedback & Scanner Beep Interference
* **Problem**: Playing an audio confirmation (such as a 520 ms scanner tone or TTS) through the phone's speaker while the microphone is recording feeds the synthetic audio directly into Vosk's acoustic feature extractor (MFCC/CMVN). This desensitizes the automatic gain control (AGC) and corrupts speech recognition.
* **Resolution**:
  * Set a quiet window: `beepUntil = System.currentTimeMillis() + 650L`.
  * In the continuous audio reading loop, drop/skip audio buffers arriving while `System.currentTimeMillis() < beepUntil`.
  * For TTS playback, set `micMuted = true` via Flutter/Android bridge until `UtteranceProgressListener.onDone` triggers.

### C. Headphone vs. Headset Hardware Routing
* **Problem**: Checking for `AudioDeviceInfo.TYPE_WIRED_HEADPHONES` routes the `AudioRecord` preferred device to 3-pole TRS jacks that have **no microphone**, capturing dead silence (all zeros).
* **Resolution**:
  * Filter strictly for devices that have input capabilities: `it.isSource && (it.type == TYPE_WIRED_HEADSET || it.type == TYPE_USB_HEADSET)`.
  * Reject `TYPE_WIRED_HEADPHONES`.

### D. Concurrency & Volatile State
* **Problem**: Models (such as `vosk-model-en-us-0.22`) are loaded asynchronously in background threads, while audio recording runs in a dedicated high-priority thread.
* **Resolution**:
  * State variables shared across threads (`cmdModel`, `speechDetected`, `beepUntil`, `inCommandCapture`, `micMuted`) **must** be annotated with `@Volatile` in Kotlin to prevent stale cached reads.

---

## 3. Build & Deployment Runbook (Zero Touch over ADB)

### Step 1: Toolchain Setup
Ensure paths are configured:
```powershell
$env:JAVA_HOME = "D:\Sandbox\jdk-17.0.20.1+1"
$env:ANDROID_HOME = "D:\Sandbox\android-sdk"
$env:PATH = "$env:JAVA_HOME\bin;D:\Sandbox\platform-tools;$env:PATH"
```

### Step 2: Build Release APK
```powershell
cd d:\Sandbox\gemma-kitt\app
& "D:\Sandbox\flutter\bin\flutter.bat" build apk --release
```

### Step 3: Install & Grant Permissions
```powershell
& "D:\Sandbox\platform-tools\adb.exe" install -r "D:\Sandbox\gemma-kitt\app\build\app\outputs\flutter-apk\app-release.apk"

# Android 11 runtime permissions
& "D:\Sandbox\platform-tools\adb.exe" shell "
pm grant com.gemmakitt.butler android.permission.RECORD_AUDIO
pm grant com.gemmakitt.butler android.permission.SEND_SMS
### Step 3: Grant Runtime Permissions (Including Tasker)
```powershell
& "D:\Sandbox\platform-tools\adb.exe" shell "
pm grant com.gemmakitt.butler android.permission.RECORD_AUDIO
pm grant com.gemmakitt.butler android.permission.SEND_SMS
pm grant com.gemmakitt.butler android.permission.READ_SMS
pm grant com.gemmakitt.butler android.permission.READ_CONTACTS
pm grant com.gemmakitt.butler android.permission.CALL_PHONE
pm grant com.gemmakitt.butler android.permission.ANSWER_PHONE_CALLS
pm grant com.gemmakitt.butler android.permission.READ_PHONE_STATE
pm grant com.gemmakitt.butler net.dinglisch.android.tasker.PERMISSION_RUN_TASKS
pm grant net.dinglisch.android.taskerm android.permission.WRITE_SECURE_SETTINGS
pm grant net.dinglisch.android.taskerm android.permission.DUMP
pm grant net.dinglisch.android.taskerm android.permission.PACKAGE_USAGE_STATS
pm grant net.dinglisch.android.taskerm android.permission.SYSTEM_ALERT_WINDOW
"
```

### Step 4: Configure Accessibility & Launch (Touch Dead)
```powershell
& "D:\Sandbox\platform-tools\adb.exe" shell "
svc power stayon usb
settings put secure enabled_accessibility_services 'net.dinglisch.android.taskerm/.MyAccessibilityService:com.mobilerun.portal/com.mobilerun.portal.service.MobilerunAccessibilityService:com.gemmakitt.butler/com.gemmakitt.butler.TriggerKeyService'
settings put secure accessibility_enabled 1
am start -n com.gemmakitt.butler/.MainActivity
"
```

### Step 5: Start Voice Service via UI Tap
Dump UI and tap the "Start voice" button (on a 1080x2400 Black Shark 4 screen, coordinates are `(887, 432)`):
```powershell
& "D:\Sandbox\platform-tools\adb.exe" shell "input tap 887 432"
```

### Step 6: Verify Live Logcat Stream
```powershell
& "D:\Sandbox\platform-tools\adb.exe" logcat -d -s flutter:V KITT:V VoiceBus:V
```
Expected healthy sequence:
```text
flutter : KITT: ready (engine cpu, mtp=false)
flutter : KITT: voice service started (wake word: "kitt")
flutter : KITT: voice: recognizer armed (wake word "kitt")
flutter : KITT: mic: built-in mic
```

---

## 4. App Launching & Tasker Automation Runbook

### A. Android 11 Package Visibility
* Android 11+ hides all packages from an app by default unless declared under `<queries>` or granted `<uses-permission android:name="android.permission.QUERY_ALL_PACKAGES" />`.
* Without `QUERY_ALL_PACKAGES`, `PackageManager.getLaunchIntentForPackage()` returns `null` for apps like Chrome, Camera, or Settings.

### B. Friendly Name & Web Fallback Resolution
* Users rarely speak raw reverse-DNS package IDs (e.g. `com.google.android.apps.maps`).
* `TelephonyBridge.launchApp` resolves common terms:
  * `"maps"`, `"google map"` -> Launches Google Maps if present; falls back to Chrome (`https://maps.google.com`).
  * `"weather"` -> Launches Weather app if present; falls back to Tasker `"Weather"` task + Chrome search (`https://www.google.com/search?q=weather`).
  * `"chrome"`, `"camera"`, `"settings"`, `"clock"`, `"files"`, `"tasker"` -> Direct aliases.
  * Fuzzy search: Scans `pm.getInstalledApplications` by human label (`pm.getApplicationLabel`).

### C. Tasker Integration
* Tool: `tasker_run(task, param1, param2)`.
* Dispatches `net.dinglisch.android.tasker.ACTION_RUN_TASK` directly to `net.dinglisch.android.taskerm` (requires "Allow External Access" enabled in Tasker Preferences -> Misc).
* Also broadcasts `com.gemmakitt.TASKER_COMMAND` with extras (`task`, `param1`, `param2`) for standard Tasker "Intent Received" event profiles.
