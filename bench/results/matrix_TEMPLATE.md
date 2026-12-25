# M0 results — Black Shark 4 (Snapdragon 870 / Adreno 650)

Fill after running `bench/BENCH_PLAN.md`. Copy this file to
`matrix-<date>.md` and keep the newest at `matrix.md`.

| config | decode tok/s | first token (s) | prefill tok/s | RSS after 20 turns (MB) | notes |
|---|---|---|---|---|---|
| cpu, mtp=off | _ | _ | _ | _ | expected baseline |
| cpu, mtp=on | _ | _ | _ | _ | expected to LOSE (S10e lesson) |
| gpu (opencl), mtp=off | _ | _ | _ | _ | |
| gpu (opencl), mtp=on | _ | _ | _ | _ | expected winner |
| gpu (opengl fallback) | _ | _ | _ | _ | only if ICD load fails |

## Verdict (circle one)

- [ ] default = gpu + MTP
- [ ] default = gpu, MTP off
- [ ] default = cpu (GPU unusable — document the failure)

## E4B (optional)

| config | decode tok/s | peak RSS (MB) | ship as option? |
|---|---|---|---|
| E4B, best config | _ | _ | _ |

## Shoulder-trigger keycodes (M0 log capture)

| device | keycode | scancode |
|---|---|---|
| L trigger | _ | _ |
| R trigger | _ | _ |
