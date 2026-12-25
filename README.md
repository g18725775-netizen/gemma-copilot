# gemma-kitt — an on-device butler for a Black Shark 4

KITT is a hands-free, fully offline voice butler that lives on one phone:
a Black Shark 4 (12 GB). It listens for its wake word, understands requests
with **Gemma 4 E2B running locally via LiteRT-LM**, and acts on the phone
through the **Mobilerun Portal** accessibility service, native SMS/telephony
permissions, and scripted UI macros for **Viber and Messenger**. It announces
incoming messages by voice. No Termux, no ADB loop, no cloud, no touchscreen
required after a one-time setup.

Built with the technique proven by the [Gilbeot](https://github.com/psymon-ai/gilbeot-public)
project (Gemma 4 + LiteRT-LM on a Galaxy S10e), adapted to the Black Shark 4
— which, unlike the S10e, has an Adreno GPU that can take LiteRT-LM's OpenCL
fast path.

```
┌────────────────────────── the phone, nothing else ─────────────────────────┐
│                                                                             │
│  KITT app (Flutter)                                                         │
│   ├─ LiteRT-LM engine: Gemma 4 E2B .litertlm (~2.6 GB, INT4)                │
│   ├─ agent loop: tool calling with strict JSON parse, retries, guardrails   │
│   ├─ tools ──► Portal (localhost:8080): tap/type/a11y tree/apps             │
│   │        ──► native: SMS, contacts, calls, call answering, battery        │
│   │        ──► macros: Viber/Messenger send & call, answer gestures         │
│   ├─ NotificationListenerService ──► allowlist ──► spoken announcements     │
│   └─ Vosk wake word ("KITT") + STT on a wired-headset mic (3.5 mm)          │
│  Mobilerun Portal (accessibility service, Bearer token, no root)            │
│  Shoulder triggers / volume key = push-to-talk                              │
└─────────────────────────────────────────────────────────────────────────────┘
```

## Repo layout

| path | what |
|---|---|
| `core/` | **Pure Dart package** — the butler brain: tolerant tool-call parser, agent loop, guardrails/allowlist, Portal client, a11y-tree resolution, Viber/Messenger macros, notification rules. 57 unit tests, zero Flutter deps. |
| `app/` | Flutter app wiring `core` to the device: forked flutter_gemma engine adapter, ButlerController (voice loop, confirmation flow), UI console, in-app benchmark, native Kotlin (TTS, SMS/telephony, notification listener, Vosk wake-word service, trigger-key PTT, boot receiver). |
| `bench/` | M0 go/no-go benchmark plan + results matrix (cpu vs gpu vs gpu+MTP). |
| `patches/` | How to reproduce Gilbeot's flutter_gemma fork (Gemma 4 MTP + LoRA sidecar over FFI). |
| `docs/` | `SETUP.md` one-time runbook (OTG-mouse or scrcpy, no touch after) · `ROADMAP.md` feature tiers. |

## Run the tests (no Flutter needed)

```bash
# any Dart 3.4+ SDK, e.g. the portable one used to develop this:
cd core
dart pub get
dart test        # 57 tests
dart analyze     # clean
```

## Build the app

```bash
cd app
flutter pub get
flutter build apk --release
# see docs/SETUP.md for install + the six one-time toggles
```

## Status / what needs a real phone

- **Verified here:** all of `core/` (parser, loop, guardrails, Portal client,
  macros, announce rules) — 57/57 tests green.
- **Written, needs on-device verification:** flutter_gemma adapter (fork API
  alignment), Vosk service details, Portal endpoint paths (centralized in
  `PortalRoutes` for quick adjustment), Viber/Messenger label candidates,
  shoulder-trigger keycodes, and the M0 backend matrix.

Start at [docs/SETUP.md](docs/SETUP.md), then [bench/BENCH_PLAN.md](bench/BENCH_PLAN.md),
then [docs/ROADMAP.md](docs/ROADMAP.md).

## Sources

[Gilbeot writeup](https://github.com/psymon-ai/gilbeot-public/blob/main/KAGGLE_WRITEUP.md) ·
[Mobilerun Portal](https://github.com/droidrun/droidrun-portal) ·
[LiteRT-LM](https://developers.google.com/edge/litert-lm/overview) ·
[gemma-4-E2B-it-litert-lm](https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm) ·
[Vosk models](https://alphacephei.com/vosk/models)
