# gemma-kitt v2.1 — LiteRT-LM butler on Black Shark 4 (adds Viber/Messenger + voice notifications)

## Architecture (unchanged from v2)
Flutter butler app embedding LiteRT-LM (Gemma 4 E2B `.litertlm`, E4B optional on 12 GB) via the Gilbeot-style flutter_gemma fork (MTP + LoRA FFI fixes); Mobilerun Portal APK for accessibility-based phone control (localhost:8080, Bearer); native permissions for SMS/telephony; Vosk wake word + STT, system TTS; fully offline after model download. No Termux, no ADB, no PC after one-time setup.

## Milestones
- **M0 — Go/no-go benchmark:** harness APK on the BS4: CPU/XNNPACK vs GPU/OpenCL vs OpenGL fallback, MTP on/off (tok/s, prefill, RSS); check OpenCL ICD dlopen trap (#2292), mitigate conversation leak (#2699) by reusing one engine. Output: performance matrix doc.
- **M1 — Voice skeleton:** foreground service, Vosk wake word (3.5 mm wired mic preferred), STT → TTS loop, screen-off operation.
- **M2 — Portal integration:** HTTP client + token onboarding; tools: a11y tree, tap_element(label), type_text, swipe, start_app.
- **M3 — Agent loop + guardrails:** strict JSON tool calling, retries; "model localizes, code decides" — validate elements exist before acting; macros can self-heal via LLM navigation if labels move.
- **M4 — SMS/telephony:** native-permission SMS read/send, contacts, dial; cellular call answering via TelecomManager with Portal tap-Answer fallback; spoken confirmation + allowlist; kill switch.
- **M5 — Notification voice readout (NEW):** NotificationListenerService in the butler app; allowlist filter (Viber, Messenger, SMS, missed calls); TTS announcement rules (sender-only vs full text, per-chat cooldown, DND respect, history log for "what did I miss?"); voice reply hand-off to M6 macros. Tier-1: works on CPU-only.
- **M6 — Viber/Messenger integration (NEW):** per-app scripted macros via Portal — send message, reply to notification, open conversation, outgoing VoIP call; incoming VoIP call answering via a11y tap or swipe (per-app scripts, version-dependent — test on device); LLM extracts intent only, macros execute. Estimated ~10–20 s per voice-commanded send on GPU path.
- **M7 — Hardware perks:** shoulder-trigger push-to-talk via AccessibilityService onKeyEvent (verify in M0); JoyUI battery exemptions; one-time setup runbook (Portal + butler APK + accessibility + notification access + battery toggles) via OTG mouse or one scrcpy session.

## Repo deliverables (D:\Sandbox\gemma-kitt)
`app/` Flutter butler (voice loop, agent, Portal client, notification listener, telephony, app macros) · `bench/` M0 harness + results matrix · `flutter_gemma fork patches/` · `docs/SETUP.md` one-time runbook · `docs/ROADMAP.md` tiered features vs benchmark results · `tests/` agent-loop + macro unit tests against mocked Portal and stubbed LM.

## Testing on this PC
`flutter test`/pytest for agent loop, macro step validation, Portal client mocks, notification filtering logic; Android emulator for UI smoke tests with a stub LM. VoIP answer-gesture behavior and Adreno OpenCL only verifiable on the phone.

## Honest limits
App macros are version-coupled (Viber/Messenger UI updates can break them; self-heal mitigates); VoIP incoming-call answer is swipe-vs-button dependent; Adreno 650 OpenCL unproven until M0 (CPU fallback ~2× S10e, all Tier-1 features intact); notification readout requires the one-time Notification access grant.

## Sources
[Gilbeot writeup](https://github.com/psymon-ai/gilbeot-public/blob/main/KAGGLE_WRITEUP.md) · [Mobilerun Portal](https://github.com/droidrun/droidrun-portal) · [LiteRT-LM GPU docs](https://developers.google.com/edge/litert/next/gpu) · [gemma-4-E2B litert-lm](https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm)