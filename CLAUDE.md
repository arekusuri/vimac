# CLAUDE.md — vimac project context

## What this project is

**vimac** implements a system-wide Vim normal mode for macOS.  
Pressing `cmd+esc` in any application toggles vi mode for that specific window. A floating badge (NORMAL / INSERT / VISUAL) and a hollow block cursor overlay give continuous feedback.

The implementation is split between two tools that work in tandem:

| File | Tool | Role |
|---|---|---|
| `karabiner.edn` | Karabiner-Elements + Goku | Intercepts physical key events; sets state variables; remaps keys |
| `hammerspoon/init.lua` | Hammerspoon | Reads/writes text via macOS AX APIs; draws badge + block cursor |

---

## Files

```
vimac/
├── src/
│   ├── karabiner.edn              # Goku EDN source for Karabiner-Elements
│   └── hammerspoon/
│       ├── init.lua               # Entry point: require() all modules + startup + hotkeys
│       ├── core.lua               # Shared globals, vlog, setKaraVars, AX helpers
│       ├── badge.lua              # Mode badge (NORMAL / INSERT / VISUAL)
│       ├── cursor.lua             # Block cursor overlay + normalizeViCursor
│       ├── window.lua             # Per-window state, watchers, idle auto-exit, viToggleForWindow
│       ├── mode.lua               # viEnterNormal / Insert / Append / Visual / viKill
│       ├── visual_line.lua        # Visual LINE mode (V), vlClearState, _visualLineKJTap
│       ├── motion.lua             # viGoToBOL / viGoToFirstNonWS / viJoinLines / viWordBack
│       ├── delete.lua             # viDeleteLine / dw / de / D / dG / dgg
│       ├── yank_paste.lua         # viYankLine / viVisualYank / viPaste / viPasteBefore
│       ├── visual.lua             # viVisualUpper / Lower / ToggleCase / viToggleCaseChar
│       ├── search.lua             # viSearchWordUnderCursor / viOpenSearchBackward / n / N
│       ├── number.lua             # viIncrementNumber / viDecrementNumber
│       └── eol_guard.lua          # _eolGuard eventtap + _upDownTap
├── install.sh                 # Full install / reinstall
├── dev.sh                     # Dev-cycle: compile karabiner + reload Hammerspoon
├── README.md
└── CLAUDE.md                  # ← this file
```

**Runtime locations** (symlinked by dev.sh or install.sh):

| Source | Destination |
|---|---|
| `src/karabiner.edn` | `~/.config/karabiner.edn` |
| `src/hammerspoon/` *(whole dir)* | `~/.hammerspoon/` *(symlink)* |
| _(generated)_ | `~/.config/karabiner/karabiner.json` |

---

## User vocabulary (shorthand the user uses in chat)

| Term | Meaning |
|---|---|
| **"the square"** | The block cursor overlay — a hollow rectangle drawn over the character under the cursor by `showBlockCursor` / `updateBlockCursor` in `init.lua`. Implemented as an `hs.canvas` element. |
| **"the statusbar"** or **"the badge"** | The mode badge overlay — a small floating label (NORMAL / INSERT / VISUAL) shown by `showModeBadge` / `hideModeBadge` in `init.lua`. Draggable; sits at the bottom-right of the screen by default. |

---

## Architecture

### Karabiner side (`karabiner.edn`)

Written in [Goku](https://github.com/yqrashawn/GokuRakuJoudo) EDN format — a Clojure-like DSL that compiles to Karabiner's JSON.

**State variables** (Karabiner integer flags):

| Variable | Meaning |
|---|---|
| `vim-mode` | 1 = in normal mode |
| `vi-disabled` | 1 = vi disabled for this window |
| `visual-mode` | 1 = in visual mode |
| `d-pending` | 1 = waiting for d-operator second key |
| `y-pending` | 1 = waiting for y-operator second key |
| `g-pending` | 1 = waiting for g-operator second key (gg/gG) |
| `dg-pending` | 1 = inside `dg`, waiting for second `g` (dgg) |
| `indent-pending` | 1 = waiting for second `>` |
| `dedent-pending` | 1 = waiting for second `<` |

**Rule blocks** (in order, first-match wins):

1. `d-operator` — `dd/dw/de/db/d$/d0/dG/dg` + catch-all cancel
2. `dg-pending` — second `g` → `viDeleteToBOF()`, else cancel
3. `y-operator` — `yy/yw/yb/y$` + cancel
4. `g-operator` — `gg/gG` and motion-pass-through + cancel
5. `indent-pending` (`>>`) / `dedent-pending` (`<<`)
6. `visual mode` — motion extends selection; `y/d/x` operate; `>/<` indent
7. `escape → vi normal mode` — sets `vim-mode=1`, fires `hyper+e`
8. `vi normal mode` — all bound keys (motion, operators, mode switches)
9. `vi normal mode — block unbound keys` — swallows all unmapped keys

**Hyper shortcuts** (preferred over `hs -c` subprocesses — < 5 ms latency):

| Karabiner sends | Hammerspoon function |
|---|---|
| `ctrl+alt+cmd+shift+e` | `viEnterNormal()` |
| `ctrl+alt+cmd+shift+i` | `viEnterInsert()` |
| `ctrl+alt+cmd+shift+a` | `viEnterAppend()` |
| `ctrl+alt+cmd+shift+v` | `viEnterVisual()` |
| `ctrl+alt+cmd+shift+l` | `viEnterVisualLine()` |
| `ctrl+alt+cmd+shift+n` | back to normal (from visual, non-delete) |
| `ctrl+alt+cmd+shift+f` | back to normal after visual d/x (nudges cursor +1 to fix block position) |
| `ctrl+alt+cmd+shift+u` | `viVisualYank()` |
| `ctrl+alt+cmd+shift+g` | `viGoToBOL()` (0) |
| `ctrl+alt+cmd+shift+h` | `viGoToFirstNonWS()` (^) |
| `ctrl+alt+cmd+shift+p` | `viPaste()` (p) |
| `ctrl+alt+cmd+shift+b` | `viPasteBefore()` (P) |
| `ctrl+alt+cmd+shift+y` | `viYankLine()` (yy) |

**Pure Karabiner remaps** (no Hammerspoon — resolved entirely in `karabiner.edn`):

| Vim key | Karabiner sends | Notes |
|---|---|---|
| `h` | `left_arrow` | EOL guard in Hammerspoon prevents crossing line boundary |
| `j` | `down_arrow` | `_upDownTap` triggers block cursor redraw |
| `k` | `up_arrow` | `_upDownTap` triggers block cursor redraw |
| `l` | `right_arrow` | EOL guard prevents crossing line boundary |
| `w` | `option+right_arrow` | Jumps to end of next word (macOS has only one word-jump direction; approximates vim `w`) |
| `e` | `option+right_arrow` | Same as `w` at the Karabiner level — both land at end of word |
| `x` | `forwarddelete` | |
| `r` | enters replace char sequence | |
| `u` | `cmd+z` | Then `hs -c 'viNudgeCursor()'` to realign block |
| `^r` | `cmd+shift+z` | Then `hs -c 'viNudgeCursor()'` |
| `gg` | `cmd+up` | via `g-pending` state |
| `gG` | `cmd+down` | via `g-pending` state |
| `>>` | `cmd+]` | via `indent-pending` state |
| `<<` | `cmd+[` | via `dedent-pending` state |
| `G` | `cmd+down` | |
| `$` | `cmd+right` | |
| `W` | `option+shift+right` | (right-shift `W`) |
| `B` | `option+shift+left` | (right-shift `B`) |

**`hs -c` subprocesses** (still used for operations with complex AX work that doesn't need < 5 ms):

| Karabiner sends | Hammerspoon function | Module |
|---|---|---|
| `hs -c 'viDeleteLine()'` | dd | `delete.lua` |
| `hs -c 'viDeleteWord()'` | dw | `delete.lua` |
| `hs -c 'viDeleteEndWord()'` | de | `delete.lua` |
| `hs -c 'viDeleteToEOL()'` | D | `delete.lua` |
| `hs -c 'viDeleteToEOF()'` | dG | `delete.lua` |
| `hs -c 'viDeleteToBOF()'` | dgg | `delete.lua` |
| `hs -c 'viJoinLines()'` | J | `motion.lua` |
| `hs -c 'viWordBack()'` | b — AX char scan to first letter of prev word | `motion.lua` |
| `hs -c 'viNudgeCursor()'` | after u/^r | `cursor.lua` |
| `hs -c 'viSearchWordUnderCursor()'` | * (forward word search) | `search.lua` |
| `hs -c 'viOpenSearchBackward()'` | ? (open search, backward direction) | `search.lua` |
| `hs -c 'viSearchNext()'` | n (next match, direction-aware) | `search.lua` |
| `hs -c 'viSearchPrev()'` | N (previous match, direction-aware) | `search.lua` |
| `hs -c 'viIncrementNumber()'` | ^a (increment number under/after cursor) | `number.lua` |
| `hs -c 'viDecrementNumber()'` | ^x (decrement number under/after cursor) | `number.lua` |

---

### Hammerspoon side (`hammerspoon/`)

The Hammerspoon config is split into modules (all in `src/hammerspoon/`).  
Each module defines global functions — Lua globals are resolved at call time so cross-module calls work without forward declarations.

#### Key subsystems

**Mode badge** (`showModeBadge` / `hideModeBadge`) — `badge.lua`  
Draggable `hs.canvas` overlay at the bottom-right of the screen. Colors: red=NORMAL, green=INSERT, blue=VISUAL/VISUAL LINE. Auto-hides after 5 s when VI OFF.

**Block cursor** (`showBlockCursor` / `hideBlockCursor` / `updateBlockCursor`) — `cursor.lua`  
Hollow blue 4 px border `hs.canvas` rectangle drawn over the glyph under the cursor. Refreshed by:
- 300 ms background `hs.timer.doEvery` poll
- `scheduleCursorRedraw(ms)` on arrow key events (via `_eolGuard` / `_upDownTap`)
- Fallback: pulsing blue dot at mouse position for AX-unsupported apps

**`normalizeViCursor()`** — `cursor.lua`  
Enforces the right-edge cursor model: macOS cursor at N+1, block covers char N. Three paths:
1. `AXLineForIndex` → `AXRangeForLine` (fast, native apps, skipped for Chrome/Firefox/Edge)
2. `AXStringForRange` char check (VS Code, Electron)
3. `AXBoundsForRange` width check (fallback)

**Per-window vi state** (`_winVi`, `applyWinViState`, `onWindowFocus`) — `window.lua`  
Dictionary `_winVi[windowId] = {enabled, mode}`. Populated by:
- `hs.application.watcher` (fast, fires on app switch, < 20 ms delay)
- `hs.window.filter` (slower init, covers intra-app window switches)

**Karabiner variable sync** (`setKaraVars`) — `core.lua`  
Calls `karabiner_cli --set-variables '{...}'` but caches last-sent values and skips the subprocess when nothing changed.

**EOL guard** (`_eolGuard` eventtap) — `eol_guard.lua`  
Intercepts bare `right`/`left` arrow events in normal mode. Uses `AXBoundsForRange` to compare y-coordinates of adjacent characters. Swallows the event if it would cross a line boundary (`l`) or move left of the line start (`h`).

**Visual LINE mode** (`_visualLineKJTap`, `vlLineStart`, `vlLineEnd`, `vlApplySelection`) — `visual_line.lua`  
Intercepts `shift+up/down` (Karabiner's k/j in visual mode) when `_visualLineMode=true`. Maintains anchor/cursor line boundaries via AX char scanning.

**Word motions** — `motion.lua`

| Vim key | Implementation |
|---|---|
| `w` | Pure Karabiner: `option+right_arrow` (macOS word-end jump) |
| `e` | Pure Karabiner: `option+right_arrow` (same as `w` at OS level) |
| `b` | Hammerspoon `viWordBack()`: AX char scan backward with two word classes (`[%w_]` = letters, everything else = symbols). Skips whitespace then jumps to the *first letter* of the previous word, matching real vim `b` semantics. Browser fallback uses `option+left` + nudge. |
| `0` | Hammerspoon `viGoToBOL()`: AX scan to line start. Browser fallback: `cmd+left`. |
| `^` | Hammerspoon `viGoToFirstNonWS()`: AX scan past leading whitespace. Browser fallback: `cmd+left`. |

#### Cursor model

> **Left-edge**: macOS cursor position N means the insertion point is at the *left edge* of character N (i.e., between N−1 and N). The block covers character N. This is the opposite of the conventional macOS right-edge model.

`normalizeViCursor()` is called on every normal-mode entry to enforce this. Individual operations set `AXSelectedTextRange` directly rather than sending key events where possible.

#### AX skip list

`_AX_LINE_SKIP_APPS` contains bundle IDs of browsers where `AXLineForIndex` returns the whole document as one line:
- `com.google.Chrome` / `.canary`
- `org.mozilla.firefox`
- `com.microsoft.edgemac`

These apps skip Path 1 in `normalizeViCursor` and `getCaretBounds`.

---

## Dev workflow

```bash
# Edit karabiner.edn or any hammerspoon/*.lua file, then:
bash dev.sh
```

`dev.sh` compiles `src/karabiner.edn` via goku and live-reloads Hammerspoon.  
`~/.hammerspoon` is a symlink to `src/hammerspoon/` so all modules are picked up automatically.

To watch Hammerspoon logs in real time, open the Hammerspoon console (menubar → Console).

---

## Common pitfalls

- **Don't confuse `vim-mode` and `vi-disabled`**: `vi-disabled=1` prevents `escape` from ever entering normal mode (per-window off). `vim-mode=1` means currently IN normal mode.
- **Karabiner first-match semantics**: operator blocks (d, y, g) come before the general `vi normal mode` block. Two-condition rules (e.g. `[vim-mode=1, d-pending=1]`) always beat single-condition ones.
- **`to` vector syntax in Goku**: wrapping multiple actions in a vector `[...]` bundles them so Goku doesn't misparse variable sets as conditions.
- **`_skipNextRight` counter**: `normalizeViCursor` increments this before calling `internalRight()`. The EOL guard decrements it and passes the event through. Never remove this or the cursor will get stuck.
- **Hammerspoon reload resets state**: `setKaraVars` on startup hard-resets all Karabiner variables to safe defaults, then reapplies the correct state after 300 ms.
- **AI agents must watch Hammerspoon logs during any debugging session**: before making changes, set `_VIMAC_DEBUG = true` at the top of `core.lua` and deploy with `bash dev.sh`. Then tail the log in a background terminal: `tail -f /tmp/vimac.log`. Monitor it for errors and unexpected values after each change. Set `_VIMAC_DEBUG = false` and redeploy before finishing.
