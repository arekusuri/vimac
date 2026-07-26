#!/usr/bin/env bash
# vimac install / reinstall
# Copies src files to system config locations, compiles with goku, reloads Hammerspoon.
# Run with: bash install.sh

set -euo pipefail

RED='\033[0;31m'; YELLOW='\033[1;33m'; GREEN='\033[0;32m'; NC='\033[0m'
info()  { echo -e "${GREEN}[vimac]${NC} $*"; }
warn()  { echo -e "${YELLOW}[warn]${NC}  $*"; }
error() { echo -e "${RED}[error]${NC} $*"; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HS_CLI="/opt/homebrew/bin/hs"

# --- 1. Check required software ---

info "Checking dependencies..."

if [[ -d "/Applications/Karabiner-Elements.app" ]]; then
  info "  Karabiner-Elements found"
else
  warn "  Karabiner-Elements not found"
  warn "  Download from: https://karabiner-elements.pqrs.org/"
  error "Install Karabiner-Elements first, then re-run this script."
fi

if [[ -d "/Applications/Hammerspoon.app" ]]; then
  info "  Hammerspoon found"
else
  warn "  Hammerspoon not found"
  warn "  Download from: https://www.hammerspoon.org/"
  error "Install Hammerspoon first, then re-run this script."
fi

if command -v goku &>/dev/null; then
  info "  goku found at $(command -v goku)"
else
  warn "  goku not found"
  if command -v brew &>/dev/null; then
    read -r -p "  Install goku via Homebrew now? [Y/n] " yn
    case "${yn:-Y}" in
      [Yy]*) brew install yqrashawn/goku/goku ;;
      *)     error "goku is required. Install with: brew install yqrashawn/goku/goku" ;;
    esac
  else
    error "goku is required. Install Homebrew (https://brew.sh/) then: brew install yqrashawn/goku/goku"
  fi
fi

if [[ -x "$HS_CLI" ]]; then
  info "  hs CLI found at $HS_CLI"
else
  warn "  hs CLI not found at $HS_CLI"
  warn "  Enable in Hammerspoon -> Preferences -> Install CLI"
  warn "  (vimac still works; some ops fall back to slower subprocess calls)"
fi

# --- 2. Check permissions ---

info "Checking macOS permissions..."

if /usr/bin/python3 - <<'PY' 2>/dev/null; then
import subprocess, sys
r = subprocess.run(
    ["osascript", "-e",
     'tell application "System Events" to get name of every process whose accessibility enabled is true'],
    capture_output=True, text=True)
sys.exit(0 if "Hammerspoon" in r.stdout else 1)
PY
  info "  Hammerspoon has Accessibility permission"
else
  warn "  Hammerspoon may not have Accessibility permission"
  warn "  Open: System Settings -> Privacy & Security -> Accessibility"
  warn "  Add Hammerspoon and enable it, then re-run this script."
  read -r -p "  Continue anyway? [y/N] " yn
  case "${yn:-N}" in [Yy]*) ;; *) exit 1 ;; esac
fi

info "  (Karabiner-Elements manages its own Input Monitoring permission via its UI)"

# --- 3. Copy files (with backup) ---

info "Installing files..."

mkdir -p "$HOME/.config" "$HOME/.hammerspoon"

KARA_EDN="$HOME/.config/karabiner.edn"
if [[ -f "$KARA_EDN" && ! -L "$KARA_EDN" ]]; then
  cp "$KARA_EDN" "${KARA_EDN}.bak.$(date +%Y%m%d%H%M%S)"
  info "  Backed up existing karabiner.edn"
fi
cp "$SCRIPT_DIR/src/karabiner.edn" "$KARA_EDN"
info "  karabiner.edn -> $KARA_EDN"

HS_LUA="$HOME/.hammerspoon/init.lua"
# Break any dev symlink before installing a real file
if [[ -L "$HS_LUA" ]]; then
  rm "$HS_LUA"
  info "  Removed dev symlink for init.lua"
elif [[ -f "$HS_LUA" ]]; then
  cp "$HS_LUA" "${HS_LUA}.bak.$(date +%Y%m%d%H%M%S)"
  info "  Backed up existing init.lua"
fi
cp "$SCRIPT_DIR/src/hammerspoon/init.lua" "$HS_LUA"
info "  hammerspoon/init.lua -> $HS_LUA (real file)"

# --- 4. Compile karabiner.edn -> karabiner.json ---

info "Compiling karabiner.edn with goku..."
cd "$HOME/.config"
goku
info "  karabiner.json written -- Karabiner-Elements activates it automatically"

# --- 5. Reload Hammerspoon ---

info "Reloading Hammerspoon..."
if [[ -x "$HS_CLI" ]]; then
  "$HS_CLI" -c 'hs.reload()' 2>/dev/null || true
  info "  Reloaded via hs CLI"
else
  osascript -e 'tell application "Hammerspoon" to activate' \
            -e 'tell application "System Events" to keystroke "r" using {cmd down, option down}' \
            2>/dev/null \
  && info "  Reloaded via AppleScript" \
  || warn "  Could not auto-reload. Open Hammerspoon and press Cmd+Opt+R manually."
fi

echo ""
info "========================================"
info "  vimac installed successfully!"
info "  Usage: cmd+esc to toggle vi mode"
info "========================================"
