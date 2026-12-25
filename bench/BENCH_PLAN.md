# M0 — Go/no-go benchmark plan

**Question:** does an Adreno/OpenCL-capable Android phone take the LiteRT-LM GPU
(OpenCL) path, and is MTP a win or a loss on each backend? Gilbeot's method
on the S10e/S23: measure, then hard-disable what hurts.

## Matrix to fill (`results/matrix.md`)

For each configuration: **cpu / gpu / gpu+mtp** (run gpu+opengl manually only
if OpenCL fails to load):

| metric | how |
|---|---|
| decode tok/s | in-app Benchmark screen (approx) **and** `litert-lm` CLI on the phone if available |
| first-token latency | log timestamps wake→first partial |
| prefill tok/s | fixed 400-token prompt, time to first token |
| RSS after 20 turns | `adb shell dumpsys meminfo com.gemmakitt.butler` |
| conversation-turn RSS growth | leak check (LiteRT-LM#2699) |
| backend actually in use | log line from engine (`gpu-opencl` vs `gpu-opengl` vs `cpu`) |

## Procedure

1. Build & install per `docs/SETUP.md`, model loaded (E2B).
2. Benchmark screen → Run ×3 per backend config; note variance.
3. Toggle `model.backend`/`model.mtp` in `kitt.json` between runs.
4. Record: `results/matrix.md` (template included).
5. Decision rules:
   - **gpu tok/s > 1.5x cpu tok/s** → default `backend: gpu`, `mtp: true`.
   - **MTP negative on either backend** → pin `mtp: false` (S10e lesson).
   - **OpenCL not loading** → file issue notes in `patches/`; ship CPU
     default; Tier-2 features stay parked.
   - **RSS grows > 100 MB over 20 turns** → keep single-conversation reuse
     (already implemented) and note the turn budget.

## E4B check (Tier 3)

Repeat the winning config with `litert-community/gemma-4-E4B-it-litert-lm`:
record tok/s and peak RSS. Ship as in-app option only if peak RSS stays
under ~7 GB with Portal + voice services alive.
