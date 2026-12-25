# KITT Setup — Android Phones (one-time, then hands-free)

> **Status: the Portal half of this runbook is already DONE** (2026-09-01,
> driven over adb with no touchscreen and no OTG mouse — see
> `bench/results/DEVICE_SETUP_STATUS.md`). Remaining: build/install KITT,
> grant its permissions, Vosk asset, then the M0 benchmark.

Total: ~45 minutes once, mostly downloading. After this the phone boots
straight into a listening butler with no screen interaction required.

## 0. What you need

- Android phone (10+; 6–12 GB RAM recommended), charged, on Wi-Fi
- For any remaining manual taps: an **OTG mouse**, **scrcpy from a PC**, or —
  as proven in this repo — plain **adb** (`uiautomator dump` + `input tap`
  drove the entire Portal setup)

## 1. Install the two APKs

```bash
# On the PC, from this repo:
cd app && flutter build apk --release
adb install --bypass-low-target-sdk-block build/app/outputs/flutter-apk/app-release.apk

# Mobilerun Portal (accessibility bridge):
# verified source: https://github.com/droidrun/mobilerun-portal/releases
adb install com.mobilerun.portal-<version>.apk   # v0.7.25 already installed
```

No PC? Download both APKs in the phone's browser and open them from
Notifications (that flow needs no touch).

## 2. One-time toggles (the only taps you'll ever do)

| # | Where | What |
|---|-------|------|
| 1 | Settings → Accessibility → Downloaded apps → **Mobilerun Portal** | enable the service; allow the overlay when asked |
| 2 | Open the **Portal app** | note the **auth token** shown on its main screen; leave its HTTP server enabled (port 8080) |
| 3 | Settings → Apps → **KITT** → Permissions | allow SMS, Contacts, Phone, Microphone, Notifications (the app's setup screen can also request them) |
| 4 | Settings → Notifications → **Notification access** (or Special app access) | grant KITT notification read access |
| 5 | Settings → Battery → **Unmonitored apps** (OEM battery killer) | set KITT **and** Portal to *no restrictions*; allow autostart for both |
| 6 | Open **KITT** | paste the Portal token, tap Save, tap *Load model* |

For step 6's model: the engine looks for the Gemma 4 E2B bundle at
`Android/data/com.gemmakitt.butler/files/gemma-4-E2B-it.litertlm` (or
`Download/gemma-4-E2B-it.litertlm`). Fastest path is pushing it over USB from
a PC:

```bash
curl -L -o gemma-4-E2B-it.litertlm \
  https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm/resolve/main/gemma-4-E2B-it.litertlm
adb push gemma-4-E2B-it.litertlm \
  /storage/emulated/0/Android/data/com.gemmakitt.butler/files/
```

(2.4 GB, ungated repo). Without the file, *Load model* falls back to
downloading from Hugging Face on the phone.

Optionally (push-to-talk): Settings → Accessibility → **KITT trigger keys**
→ enable. Verify any custom hardware PTT keycodes from the M0 log, then stop
using the mouse.

## 3. Vosk wake-word model (bundled asset) — and the full model you should push

The APK bundles the small model (40 MB, weak). For much better accuracy,
push the full 0.22 model — KITT prefers it automatically when present:

```bash
curl -L -o vosk-model-en-us-0.22.zip https://alphacephei.com/vosk/models/vosk-model-en-us-0.22.zip
# unzip, then (Git Bash: MSYS mangles device paths — keep the env vars!)
MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL="*" adb push "D:\path\to\vosk-model-en-us-0.22" \
  "/storage/emulated/0/Android/data/com.gemmakitt.butler/files/vosk-model-en-us-0.22"
```

Load time: ~16 s (RNNLM rescoring), done in the background after the wake
phase is already armed. The 0.22 model is used **only for the command
phase** — it does not support runtime grammar pinning. The wake phase
always runs on the bundled small model with the pinned `["kitt"]` grammar,
which makes the trigger immune to large-vocabulary spelling drift (free
transcription hears "KITT" as "the kid" / "kit" / "the needy" — proven
on-device 2026-09-02).

Place the unzipped [vosk-model-small-en-us-0.15](https://alphacephei.com/vosk/models)
(~40 MB) into `app/android/app/src/main/assets/model-small-en-us-0.15/`
before building. It unpacks to app storage on first run.

## 4. Verify end-to-end

1. KITT → *Start voice*. Say **"KITT"** → beep → **"what's my battery"**
   → spoken answer. (No model? Vosk still runs; battery is tool-only.)
2. **"read my screen"** → KITT recites `portal_tree` labels.
3. **"text Mom I'm on my way"** → confirmation prompt → "yes" → sent.
4. Text the phone from another number → spoken "Message from …".
5. **"send a Viber message to Dad saying hi"** → macro runs, Portal taps
   through Viber. Watch the log; note which label candidates matched and
   update `core/lib/src/macros/app_macros.dart` if the app's labels drifted.
6. Reboot the phone. Within ~1 minute: Portal's accessibility service is
   back, KITT's `BootReceiver` relaunches the voice service. No taps.

## 5. Troubleshooting

- **After a reboot, KITT/Portal "deaf or blind" (OEM ROMs)**: some Android ROMs wipe
  the adb-written accessibility list on reboot (confirmed 2026-09-02). Also
  beware: tapping Portal's own "Enable Now" button OVERWRITES the list with
  only Portal's entry. Recovery (one paste, no touch):
  ```bash
  adb shell settings delete secure enabled_accessibility_services
  adb shell settings put secure enabled_accessibility_services "com.mobilerun.portal/com.mobilerun.portal.service.MobilerunAccessibilityService:com.gemmakitt.butler/com.gemmakitt.butler.TriggerKeyService"
  adb shell settings put secure accessibility_enabled 1
  adb shell am start -n com.mobilerun.portal/.ui.MainActivity   # starts its local servers
  adb shell am start -n com.gemmakitt.butler/.MainActivity     # auto-loads the model
  ```
  A plain delete-then-put is required — re-putting over an existing stale
  value does not re-bind the services.
- **Portal server down** → launch the Portal app once (servers start with
  the app when Local Servers toggles are on). Check: `adb forward tcp:18080
  tcp:8080 && curl http://127.0.0.1:18080/ping`.

- **Portal unreachable** → is its HTTP server toggle on? Token correct?
  Same-user profile? (`adb shell ss -tlnp | grep 8080` from a PC.)
- **OpenCL fallback warning** in the log → LiteRT-LM's ICD loader failed
  (google-ai-edge/LiteRT-LM#2292 pattern); the app still works on the
  slower OpenGL/CPU path. Report which one the benchmark screen shows.
- **Wake word deaf** → wired headset plugged in? (preferred device is the
  3.5 mm mic when present.) Vosk model unpacked (log line `listening`)?
- **SMS/calls rejected** → some Android ROMs revoke permissions after
  updates; re-run KITT → Save/permission screen.
- **MTP slower than CPU** → expected on CPU; keep `mtp: false` unless the
  benchmark proves GPU gains (Gilbeot saw MTP *hurt* on CPU).
