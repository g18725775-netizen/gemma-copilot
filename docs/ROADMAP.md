# Roadmap — features vs. device reality

Target: Android phones (Android 10+; 6–12 GB RAM, e.g., Snapdragon 870 / Adreno 650 class). Baseline data from
Android 12 max, 3.5 mm jack, pop-up shoulder triggers). Baseline data from
Gilbeot's Galaxy S10e (CPU-only: ~50 s/photo, MTP disabled) and S23
(GPU+MTP: ~12 s/photo, 52 tok/s decode on Adreno 740 per Google).

Tier 1 ships regardless of benchmark outcome; Tier 2/3 depend on the M0
matrix (`bench/results/`).

## Tier 1 — works on CPU alone
| Feature | Status | Notes |
|---|---|---|
| Wake word ("KITT") + command STT | built (Vosk) | grammar-constrained wake, 40 MB model |
| Spoken replies (TTS) | built | system engine, 1.15x rate |
| SMS read / send (voice, allowlisted) | built | native permissions, no ADB |
| Contacts lookup, outbound calls | built | CALL_PHONE + Telecom |
| Cellular call answering | built | TelecomManager + Portal gesture fallback |
| Notification voice readout (Viber/Messenger/SMS/missed calls) | built | NotificationListenerService, cooldown, DND, quiet hours |
| Chat sends via Viber/Messenger macros | built, labels need on-device tuning | scripted Portal steps, self-heal via a11y tree |
| Screen reading / UI control by voice | built | Portal a11y tree, tap-by-label |
| Boot-to-listening, no-touch operation | built | BootReceiver + persistent services; touchscreen is fully dead on this unit — by design, not by limitation |
| Push-to-talk (volume-down) | built, armed | physical press required; optional hardware PTT keycodes pending device log |

## Tier 2 — needs the M0 GPU verdict (Adreno 650 OpenCL)
| Feature | Expected | Blocked on |
|---|---|---|
| Snappy conversation (MTP decode) | 1.5–2.4x decode vs CPU | OpenCL ICD load + MTP flag in fork |
| Camera vision ("what does this say") | ~15–30 s/photo | Gemma 4 vision path via LiteRT-LM; SDK alignment |
| Gemma-audio STT (drop Vosk for commands) | better robustness, more latency | audio-LoRA tooling from Gilbeot |
| Screenshot understanding | same as vision | LiteRT-LM screenshot input |

## Tier 3 — 12 GB exclusives
| Feature | Expected | Notes |
|---|---|---|
| Gemma 4 E4B model option | better tool-call reliability, ~½ E2B speed | litert-community E4B bundle; in-app switcher |
| Longer context / richer history | more turns remembered | KV headroom on 12 GB |
| Both models on disk, hot-swap | fast/light vs smart/slow | 256 GB storage |

## Known limits (honest)
- Prompt-based tool calling at E-class size: parser + retries +
  schema-constrained prompts mitigate; expect occasional malformed calls.
- Macro label drift after Viber/Messenger updates: candidates list +
  self-heal; requires occasional maintenance.
- VoIP incoming-call answer gesture differs by app version (tap vs swipe):
  both implemented, per-app verification pending.
- No cloud anything: requests the model can't satisfy on-device are
  declined honestly (no browsing, no live traffic).
- Vision latency makes continuous scene narration impractical; use it as
  "look at this" on demand.
