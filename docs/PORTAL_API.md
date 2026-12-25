# Portal local API — verified against v0.7.25 on the Black Shark 4

Verified live on 2026-09-01 (`core/tool/portal_probe.dart` + Portal source
`ActionDispatcher.kt`/`ApiHandler.kt`). The core client implements exactly
this; if Portal updates, re-run the probe and diff against this file.

## Transport

- HTTP server on **tcp/8080**, WebSocket on **tcp/8081** (both must be
  enabled: Portal app → Settings → Developer Mode → Local Servers).
- Auth: `Authorization: Bearer <token>`; token is shown on the Portal main
  screen (`auth_token_text`).
- Every response: `{"status":"success","result":<payload>}` (or
  `{"status":"error","error":...}`). `result` is frequently a **JSON-encoded
  string** — unwrap before use (the client does this).
- On-device access is `127.0.0.1:8080` from the phone itself; from a PC use
  `adb forward tcp:18080 tcp:8080`.

## GET endpoints

| path | result payload |
|---|---|
| `/ping` | `"pong"` |
| `/phone_state` | JSON string: `{currentApp, packageName, activityName, keyboardVisible, isEditable, focusedElement{resourceId}}` |
| `/state` | phone state + focused element details |
| `/a11y_tree` | JSON string → **array** tree; node keys: `index, resourceId, className, text, bounds "l, t, r, b", children[]`. No clickable flags. Unlabeled nodes repeat the class name as `text`; resource-id-only nodes carry the id tail. |
| `/a11y_tree_full` | same, unfiltered |
| `/packages` | launchable packages |
| `/screenshot` | image |

## POST endpoints (JSON body)

| path | body | notes |
|---|---|---|
| `/tap` | `{x, y}` | verified live |
| `/swipe` | `{startX, startY, endX, endY, duration(ms)}` | **camelCase**; `start_x` silently becomes 0 (source: `optInt("startX")`) |
| `/global` | `{action}` | 1=back, 2=home, 3=recents; verified live |
| `/app` | `{package, activity?, stopBeforeLaunch?}` | app launch IS on HTTP; action name is `app`, **not** `start_app` |
| `/app/stop` | `{package}` | |
| `/app/deep-link` | `{deepLink, package?, action?}` | |
| `/keyboard/input` | `{base64_text, clear=true}` | UTF-8 base64; `clear` wipes the field first; needs a focused editable field (IME or accessibility fallback) |
| `/keyboard/clear` | — | |
| `/keyboard/key` | `{key_code}` | unicode-oriented (IME); for BACK/HOME use `/global` |
| `/clipboard/get` `/clipboard/set` | `{text}` or `{text_base64}` | requires the Mobilerun keyboard as active IME |
| `/overlay_offset` `/overlay/set-visible` | `{offset}` / `{visible}` | |
| `/screenshot` | `{hideOverlay=true}` | also GET-able |

## Tree-format gotchas (handled in `kitt`)

1. No clickable/editable flags → label search defaults to
   `clickableOnly: false`; coordinate taps land on the tappable parent.
2. `text` == class name on unlabeled views → hidden by `compressA11y`.
3. Bounds strings contain spaces: `"0, 0, 1080, 2400"` → parser splits on
   `[,\s]+`.
4. The model-facing view is numbered lines `#n 'label' (cx,cy)` — token-lean
   and stable for tool calls.

## Probe

```bash
adb forward tcp:18080 tcp:8080
cd core
dart run tool/portal_probe.dart --base http://127.0.0.1:18080 --token <tok>
```
