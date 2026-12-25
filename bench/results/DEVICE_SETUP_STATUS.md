# M0 pre-work — device facts & on-device setup status

Recorded 2026-09-01, first USB session.

## Device (verified via adb)

| | |
|---|---|
| Model | SHARK PRS-H0 (`penrose`), Black Shark 4 |
| SoC | Qualcomm `kona` (SM8250 family = SD865/870), arm64-v8a |
| OS | Android 11 (SDK 30), JoyUI V12.0.1.0.RBICNBS |
| RAM | 11.88 GB total (12 GB variant) |
| Storage | 225 GB /data, 204 GB free (256 GB variant) |
| Lock screen | none (swipe only) — good for a butler; consider a PIN later |

## Setup completed (2026-09-01, no touchscreen, no OTG mouse)

- [x] adb (platform-tools 37.0.1) at `D:\Sandbox\platform-tools`
- [x] Mobilerun **Portal v0.7.25** installed (`droidrun/mobilerun-portal` releases)
- [x] Accessibility service enabled + bound via:
      `adb shell settings put secure enabled_accessibility_services com.mobilerun.portal/com.mobilerun.portal.service.MobilerunAccessibilityService`
      and `settings put secure accessibility_enabled 1`
      (service class verified via `dumpsys package`; the `MyAccessibilityService`
      name from older docs is wrong)
- [x] Phone unlocked via adb (`input keyevent 82` + swipe) — screen was locked
- [x] Portal Settings → Developer Mode **on**, Local Servers **HTTP 8080** and
      **WebSocket 8081** both enabled (driven via `uiautomator dump` + `input tap`
      — no OTG mouse needed)
- [x] Portal token read from app UI: `<REDACTED_PORTAL_TOKEN>`
      (revocable/regenerable in-app; rotate before any network exposure)
- [x] `adb forward tcp:18080 tcp:8080`; `/ping` → pong
- [x] End-to-end probe of `core` PortalClient: phone_state, a11y tree
      (real MIUI Settings labels), tap-by-label ("Bluetooth"), `/app` launch,
      `/global` BACK — all working
- [x] Portal API verified against source; corrections folded into `core`
      (see `docs/PORTAL_API.md`)

## Build session (2026-09-01 evening)

- [x] Toolchain installed at `D:\Sandbox`: Flutter 3.47.2, JDK 17 (Temurin),
      Android SDK (cmdline-tools, platform-36, build-tools 36)
- [x] `app/android` converted to the Flutter 3.47 template conventions:
      Kotlin DSL, **root `build.gradle.kts` is REQUIRED** (missing root file
      makes the tool fall back to the flat manifest path and fail with
      "deleted Android v1 embedding"), Gradle 9.3.1 wrapper, AGP 9.1.0 /
      Kotlin 2.4.0
- [x] Build fixes: `kotlin.compiler.execution.strategy=in-process` (Windows
      daemon flakiness), R8 minify **off** (MediaPipe missing proto classes),
      Vosk API is `org.vosk.Recognizer` (not `KaldiRecognizer` — that's the
      Python name), `StorageService.unpack(context, assetDir, targetDir, cb, errCb)`,
      launcher mipmaps copied from template, vosk model zip needs a `uuid`
      file added manually, asset dir must match `MODEL_DIR` exactly
- [x] EventChannel sinks must post to the main looper (crash otherwise)
- [x] **APK BUILT & INSTALLED** (343 MB: vosk assets + unminified MediaPipe)
- [x] Runtime permissions granted via `pm grant` (re-run after any `pm clear`)
- [x] **ON-DEVICE VERIFIED**: app boots, `portal ping: true` from the phone,
      Vosk model unpacks, wake-word grammar `["kitt"]` armed, live transcript
      captured through the full loop ("wake word heard" → transcript → agent
      turn → graceful no-model error)
- [x] Gemma 4 E2B `.litertlm` (2.4 GB) downloading; engine installs from
      USB-pushed file (external files dir / Download) or HF network fallback

## Interaction model (touch is DEAD on this phone)

The touchscreen does not work at all. Everything is built around that:

- **Primary input: voice.** Wake word "KITT" (or volume-down PTT) → command → spoken answer. Wired headset mic preferred via the 3.5 mm jack.
- **Volume-down = push-to-talk**, armed through the KITT accessibility key-filter service (`TriggerKeyService`), enabled over adb alongside Portal's service:
  `settings put secure enabled_accessibility_services "com.mobilerun.portal/com.mobilerun.portal.service.MobilerunAccessibilityService:com.gemmakitt.butler/com.gemmakitt.butler.TriggerKeyService"`
- **Shoulder triggers (pop-up, magnetic)**: physically working; keycodes not yet captured — press them during a logcat session and add them to `TriggerKeyService.TRIGGER_KEYCODES`.
- **Power button**: stock behavior; not interceptable from accessibility on this Android version.
- **All setup was done over adb with zero touch** (`uiautomator dump` + `input tap` for the parts that needed UI). After any reboot: voice service auto-starts (BootReceiver), Portal accessibility persists — no touch ever required.
- Note: `adb shell input keyevent KEYCODE_VOLUME_DOWN` (injected) did NOT trigger the accessibility key filter — physical button presses are required to exercise it.

## Still open

- [ ] GPU bundle via FFI fork / newer runtime (CPU config works today)
- [ ] Portal "Notification Access" grant (system dialog) for readout
- [ ] Portal "Keep Screen Awake" toggle
- [ ] Shoulder-trigger keycode capture
- [ ] TriggerKeyService accessibility toggle (settings-put append)
- [ ] Voice end-to-end with wake word (person must say "KITT" — Vosk + loop verified, live voice confirmation pending a human near the phone)

## WORKING STATE (2026-09-02 00:48)

**KITT answered its first question on-device:**
```
you: whats my battery
step 0 battery() -> ok
kitt: The battery is fully charged and is currently charging.
```
Full loop: Gemma 4 E2B (LiteRT-LM FFI, CPU) → tool-call parse → native
battery read → natural answer → TTS. ~8 s. Config: flutter_gemma 1.7.0 +
flutter_gemma_litertlm 1.6.1, generic CPU bundle downloaded on-device.

## REGRESSION FIXED + WORKING STATE (2026-09-02 19:58)

The 04:42 build regressed via two half-finished edits made after the
00:48 session:

1. **Model load**: the engine preferred a local `gemma-4-E2B-it-gpu.litertlm`
   (unparsable by LiteRT-LM 1.6.1, see matrix above) and had an inverted
   backend line (`_backend = 'cpu'` under a "GPU implies GPU" comment).
   Fixed in `app/lib/engine/flutter_gemma_engine.dart`: the GPU bundle is
   only picked when config explicitly sets `backend: gpu` (and then really
   sets the GPU backend); default is the known-good CPU bundle via local
   file → HF network fallback. Also fixed `loaded` — it returned false
   until the first utterance, so the UI never showed the model as loaded.
2. **Wake word deaf**: `vosk-model-en-us-0.22` was pushed to the app's
   external files dir (05:04), but the wake recognizer still pinned grammar
   `["kitt"]` — the 0.22 model does not support grammar pinning, decodes
   come back empty. Fixed in `WakeWordService.kt`: free transcription for
   the 0.22 model with the word-confidence gate (≥ 0.6); the grammar stays
   for the bundled 0.15 model. The reader thread now catches exceptions
   (a crash used to leave a zombie "KITT listening" notification), and the
   Dart side logs the `listening` armed event.

Rebuilt, reinstalled (`adb install -r` + pm grant loop), verified
on-device 19:55–19:58: `ready (engine cpu, mtp=false)` in ~2 s (cached
bundle, no re-download) → Start voice → `recognizer armed` after ~17 s
(0.22 model load) → text-prompt agent turn "whats my battery" →
`battery() -> ok` → spoken answer in ~10 s. Wake chain verified up to the
armed recognizer; final human check = say "KITT" out loud.

## WAKE WORD POSTMORTEM + FIXED FOR REAL (2026-09-02 20:40)

The 19:58 build still didn't wake. Human said "KITT" → nothing. Three
findings, each proven with on-device logs:

1. **Free transcription cannot say "KITT".** Once the 0.22 model ran the
   wake phase free (no grammar support), it spelled the name with ordinary
   vocabulary: `heard "the kid the kid"` for the human's "KITT" (word-final
   t voiced → "kid"), `heard "the needy"`, `heard "the i e"`. Any exact
   matcher loses this game. Also: **word confidence is saturated at 1.00**
   with this model, so the ≥0.6 gate filtered nothing, and finals arrive in
   ~20 s silence chunks.
2. **Intermediate attempt (variant set kit/kid/kitty + wake on partial
   results) was still wrong** — the partial/final stream simply never
   contained those tokens for the human's pronunciation. Whack-a-mole.
3. **The fix is structural: grammar pinning back on the small model.**
   Wake phase = bundled 0.15 model with pinned `["kitt"]` grammar → the
   decode universe is one word, drift is impossible, arm time 0.5 s, and
   partials stream the word while it is spoken. Command phase = the 0.22
   model (free grammar, loaded async) for accuracy. `vosk-model-en-us-0.22`
   remains pushed but never runs the wake phase.

**HUMAN-CONFIRMED WORKING 2026-09-02 ~20:40: "KITT" → beep → command.**

Also learned this session: `adb logcat | grep` on Windows Git Bash yields
empty files (adb block-buffers when piped) — always read with `logcat -d`;
`io.flutter.Log` lines (tags KITT/VoiceBus) never surface in this ROM's
logcat — Dart-side `debugPrint` events are the authoritative trace;
`svc power stayon usb` is required while driving the UI over adb (screen
sleep ate a Start-voice tap); KITT added to deviceidle whitelist.

## VOICE RECOGNITION TIMEOUT & ROUTING FIX (2026-09-03 21:47)

Fixed the root causes preventing KITT from recognizing voice commands after waking up:
1. **Timeout Separation**: Split initial silence from tail silence (`COMMAND_INITIAL_TIMEOUT_MS = 5000L`, `COMMAND_TAIL_SILENCE_MS = 3000L`). Tail silence only starts after `speechDetected = true`.
2. **Beep Acoustic Feedback**: Audio frames during the 650 ms scanner beep are dropped to prevent corrupting Vosk's acoustic normalizer.
3. **Headset Input Trap**: Removed `TYPE_WIRED_HEADPHONES` (mic-less) and enforced `it.isSource`.
4. **Built & Deployed**: Rebuilt release APK (`assembleRelease`), installed via ADB, granted Android 11 runtime permissions, launched `MainActivity`, and armed voice recognizer:
   ```
   KITT: ready (engine cpu, mtp=false)
   KITT: voice service started (wake word: "kitt")
   KITT: voice: recognizer armed (wake word "kitt")
   KITT: mic: built-in mic
   ```
