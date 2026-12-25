# Forking flutter_gemma for Gemma 4 + LoRA sidecar

Gilbeot (`psymon-ai/gilbeot-public`, MIT) shipped a locally-forked
**flutter_gemma 0.14.5** with four inline edits. We mirror that fork. Until
the fork is published, reproduce it as follows:

```bash
git clone https://github.com/david-mart/flutter_gemma.git forks/flutter_gemma
cd forks/flutter_gemma
git checkout v0.14.5   # or the tag closest to 0.14.5
```

## The four edits (from Gilbeot's writeup)

1. **Three edits enable Gemma 4 MTP (multi-token prediction):**
   - the model-type switch that gates MTP drafter loading must accept
     Gemma-4 `.litertlm` bundles (drafter weights are inside the bundle);
   - the LiteRT-LM engine config must pass `enableMtp=true` to the FFI
     session when the backend is GPU (MTP hurts on CPU - our agent always
     sends `mtp=false` for `backend: cpu`);
   - the decode loop must request speculative decode tokens per step.
2. **One edit passes `loraPath` through the FFI client:** upstream rejects
   the LoRA sidecar argument for `.litertlm` models; Gilbeot's audio-LoRA
   sidecar pattern (50 MB file next to the bundle) requires relaxing that
   check.

## Wiring the fork into the app

`app/pubspec.yaml`:

```yaml
dependency_overrides:
  flutter_gemma:
    path: ../forks/flutter_gemma
```

## On-device verification checklist

- [ ] `flutter build apk --release` succeeds against the fork
- [ ] engine reports `backend=gpu` (OpenCL) on supported Android devices, or the
      documented OpenGL fallback if the OpenCL ICD fails to load
      (google-ai-edge/LiteRT-LM#2292)
- [ ] MTP toggle changes decode tok/s by ~1.5x or more (GPU only)
- [ ] conversation reuse does not ratchet RSS (google-ai-edge/LiteRT-LM#2699)
      - we keep one engine + one conversation alive for the process lifetime
        to avoid the leak

## If the fork fight isn't worth it

Fallback: use the `flutter_litert_lm` pub package (CPU/GPU/NPU backends,
Gemma/Qwen/Phi support). The `LmEngine` interface in `kitt` keeps this swap
to a single file (`app/lib/engine/`).
