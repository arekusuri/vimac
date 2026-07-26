# vimac

**System-wide Vim normal mode for macOS** — press `cmd+esc` in any app to toggle a fully-featured Vim normal mode, complete with block cursor, mode badge, and per-window state.

Built on [Karabiner-Elements](https://karabiner-elements.pqrs.org/) (keyboard remapping, via [Goku](https://github.com/yqrashawn/GokuRakuJoudo) EDN format) and [Hammerspoon](https://www.hammerspoon.org/) (macOS Accessibility API for text operations).

---

## Features

| Category | Keys | Behaviour |
|---|---|---|
| **Mode toggle** | `cmd+esc` | Toggle vi mode for the focused window |
| **Insert** | `i` / `a` / `A` | Insert before / after / end of line |
| **Open line** | `o` / `O` | New line below / above, enter insert |
| **Motion** | `h j k l` | Character / line navigation |
| **Word motion** | `w` `b` `e` | Next word / word-back / end of word |
| **Line motion** | `0` `$` `^` | BOL / EOL / first non-whitespace |
| **Document** | `gg` `G` | Top / bottom of document |
| **Search** | `/` | Opens app's native find (cmd+f) |
| **Scroll** | `^f` `^b` | Page down / up |
| **Delete** | `x` | Delete character under cursor |
| **Delete** | `dd` | Delete line (linewise, into clipboard) |
| **Delete** | `dw` `de` `db` | Delete word forward / to end / back |
| **Delete** | `d$` `d0` | Delete to EOL / to BOL |
| **Delete** | `dG` `dgg` | Delete to EOF / to top of file |
| **Delete** | `D` | Delete from cursor to EOL |
| **Yank** | `yy` | Yank line (cursor stays put) |
| **Yank** | `yw` `yb` `y$` | Yank word / back / to EOL |
| **Paste** | `p` / `P` | Paste after / before; linewise if `dd`/`yy` |
| **Visual** | `v` | Character visual mode |
| **Visual** | `V` | Line visual mode |
| **Visual ops** | `y` `d` `>` `<` | Yank / delete / indent / dedent selection |
| **Indent** | `>>` `<<` | Indent / dedent current line |
| **Undo/Redo** | `u` / `^r` | Undo / redo |
| **Join** | `J` | Join next line onto current (one space) |
| **s** | `s` | Delete char, enter insert mode |

### Mode badge

A draggable overlay badge shows the current mode in the bottom-right corner:

| Badge | Mode |
|---|---|
| 🔴 `NORMAL` | Vi normal mode |
| 🟢 `INSERT` | Insert mode |
| 🔵 `VISUAL` | Visual / visual-line mode |

### Per-window state

Each window independently remembers whether vi is enabled and which mode it was last in. Switching windows immediately applies the correct state.

### Block cursor

A hollow red rectangle is drawn over the character under the cursor using the macOS Accessibility API. Falls back to a pulsing green dot for apps where AX position queries are unreliable (Chrome, Firefox, Electron).

---

## Requirements

| Software | Version | Purpose |
|---|---|---|
| [Karabiner-Elements](https://karabiner-elements.pqrs.org/) | ≥ 14 | Keyboard remapping |
| [Goku](https://github.com/yqrashawn/GokuRakuJoudo) | latest | Compile `karabiner.edn` → `karabiner.json` |
| [Hammerspoon](https://www.hammerspoon.org/) | ≥ 0.9.100 | macOS AX text operations |
| macOS | ≥ 13 Ventura | Required AX APIs |

---

## Installation

```bash
git clone https://github.com/yourname/vimac
cd vimac
bash install.sh
```

`install.sh` will:
1. Verify Karabiner-Elements, Hammerspoon, and Goku are installed (offering to install Goku via Homebrew if missing).
2. Check that Hammerspoon has **Accessibility** permission (System Settings → Privacy & Security → Accessibility).
3. Back up any existing `~/.config/karabiner.edn` and `~/.hammerspoon/init.lua`.
4. Copy the source files to their system locations.
5. Run `goku` to compile `karabiner.json`.
6. Live-reload Hammerspoon.

### Permissions

After installing Karabiner-Elements for the first time, grant it **Input Monitoring** permission when prompted, or via System Settings → Privacy & Security → Input Monitoring.

Hammerspoon requires **Accessibility** permission to read and write text cursor positions.

---

## Development workflow

Edit `karabiner.edn` or `hammerspoon/init.lua`, then:

```bash
bash dev.sh
```

`dev.sh` copies only changed files, recompiles with `goku`, and live-reloads Hammerspoon — no restart needed.

---

## Project layout

```
vimac/
├── src/
│   ├── karabiner.edn          # Goku source: all Karabiner key rules
│   └── hammerspoon/
│       └── init.lua           # Hammerspoon: AX operations, badge, block cursor
├── install.sh             # Full install / reinstall script
├── dev.sh                 # Dev: build + reload (fast iteration)
├── README.md
└── CLAUDE.md              # AI-assistant context
```

---

## Architecture

```
 Keyboard event
      │
      ▼
 Karabiner-Elements
  (karabiner.edn / Goku)
  • Sets vim-mode / visual-mode / *-pending variables
  • Remaps hjkl → arrow keys, w/b/e → opt+arrow, etc.
  • Routes complex operations to Hammerspoon via:
    (a) hyper shortcuts  ← preferred (<5 ms, no subprocess)
    (b) hs -c 'fnName()' ← fallback (~150 ms)
      │
      ▼
 Hammerspoon (init.lua)
  • Reads/writes cursor position via AX APIs
  • Implements dd, dw, de, yy, p, P, J, b, v/V yank, etc.
  • Draws block cursor overlay (hs.canvas)
  • Renders mode badge (hs.canvas, draggable)
  • Per-window vi state via hs.window.filter + hs.application.watcher
  • Syncs Karabiner variables via karabiner_cli --set-variables
```

### Key design decisions

- **Left-edge cursor model**: the macOS insertion point sits at the *left edge* of the block character. This differs from the standard macOS right-edge convention and is enforced by `normalizeViCursor()` on every normal-mode entry.
- **Hyper shortcuts over subprocesses**: Karabiner maps frequently-used operations (escape→normal, i/a/v, 0/^, p/P, y) to `ctrl+alt+cmd+shift+<letter>` instead of spawning `hs -c '…'`. This reduces latency from ~150 ms to < 5 ms.
- **Karabiner variable cache**: `setKaraVars()` skips the `karabiner_cli` subprocess when nothing has changed, preventing redundant IPC.
- **AX line-skip list**: Chrome, Firefox, and Edge report the entire document as one line via `AXLineForIndex`, causing O(N) scans. These apps skip Path 1 and fall back to `AXStringForRange` char-by-char scanning.

---

## Troubleshooting

**Keys not remapping in normal mode**  
→ Open Karabiner-Elements, verify the profile is active and shows the vimac rules.

**Block cursor not appearing**  
→ Confirm Hammerspoon has Accessibility permission. Run `hs -c 'print("ok")'` — if it errors, the CLI is not installed. Enable it in Hammerspoon → Install CLI.

**Hammerspoon errors on reload**  
→ Open the Hammerspoon console (click the menubar icon → Console) and check for Lua errors.

**`cmd+esc` does nothing**  
→ Make sure Hammerspoon is running (menubar icon visible) and has Accessibility permission.

**vi mode stuck on after switching apps**  
→ This is fixed by the `hs.window.filter` watcher. If it persists, reload Hammerspoon (`⌘⌥R`).
