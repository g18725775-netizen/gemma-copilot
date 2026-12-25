# M0 results — Android reference device (Snapdragon 870 / Adreno 650)

Recorded 2026-09-01/02, first on-device session.

| config | decode tok/s | first token (s) | prefill tok/s | RSS after 20 turns (MB) | notes |
|---|---|---|---|---|---|
| cpu, mtp=off (flutter_gemma **0.14.5** runtime) | **FAIL** | — | — | — | `Node 1164 (DYNAMIC_UPDATE_SLICE) failed to prepare` / `Failed to allocate tensors` at first prefill. Fresh process, 12 GB RAM free — runtime op gap, not memory pressure. |
| **cpu, mtp=off (flutter_gemma 1.7.0 + flutter_gemma_litertlm 1.6.1)** | **WORKS** | full "battery" agent turn (tool call + spoken answer) in **~8 s** wall | — | — | ✅ **CURRENT WORKING CONFIG.** Bundle: `litert-community/gemma-4-E2B-it-litert-lm` (generic, 2.59 GB), downloaded on-device by the plugin. |
| gpu (opencl), mtp=off | FAIL | — | — | — | GPU bundle rejected by both 0.14.5 and 1.6.1 runtimes ("Section not found", "TF_LITE_PREFILL_DECODE not found"). File checksum-verified against HF → **runtime version skew**, not corruption. Needs the Gilbeot-style FFI fork or a newer litert-lm native release. |
| gpu (opencl), mtp=on | _ | _ | _ | _ | blocked by row above |
| gpu (opengl fallback) | _ | _ | _ | _ | GPU accelerator .so loads and registers fine (no ICD issue on this device!) |

**Timing observation:** 00:48:34.6 user text → 00:48:41.7 tool result → 00:48:42.9 final answer ≈ **8.3 s total** for one tool round trip on CPU. Budget 10–20 s for multi-tool actions.

## Verdict

- [x] **default = cpu bundle via flutter_gemma_litertlm 1.6.1 engine** (works today; GPU deferred)

## On-device gotchas learned (2026-09-01/02)

1. `File.existsSync()` from Dart cannot see `Android/data/<pkg>/files` paths on some Android 11+ scoped-storage builds → model install goes through flutter_gemma's own downloader; `adb push` + fromFile is unreliable via literal paths.
2. **flutter_gemma 0.14.5 → 1.7.0 upgrade fixed the CPU prefill** — version skew, not hardware. 1.x is modular: register `LiteRtLmEngine()` from `flutter_gemma_litertlm` via `FlutterGemma.initialize(inferenceEngines: ...)`, and pass `fileType: ModelFileType.litertlm` to `installModel` and `createModel`.
3. `pm clear` wipes runtime permissions — re-run the `pm grant` loop after.
4. EventChannel sinks must post to the main looper (native crash otherwise).
5. `adb input text` uses `%s` for spaces; Flutter UI is invisible to uiautomator — drive by screenshot + coordinates.
6. Vosk: class is `org.vosk.Recognizer` (not Python's `KaldiRecognizer`); model zip needs a `uuid` file added to assets; asset dir name must equal `MODEL_DIR`.
7. Portal: accessibility enable + all UI setup done purely over adb (see `docs/PORTAL_API.md`).

## E4B (optional, untested)

| config | decode tok/s | peak RSS (MB) | ship as option? |
|---|---|---|---|
| E4B, best config | _ | _ | _ |

## Hardware PTT keycodes (M0 log capture)

| device | keycode | scancode |
|---|---|---|
| L trigger | _ | _ |
| R trigger | _ | _ |
