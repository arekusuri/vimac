#!/usr/bin/env bash
# vimac dev.sh -- activate project files for development
#
# karabiner : GOKU_EDN_CONFIG_FILE points goku at src/karabiner.edn directly
#             (~/.config/karabiner.edn is never touched)
# hammerspoon: symlinks ~/.hammerspoon -> src/hammerspoon/
#             so ALL Lua files (init.lua + modules) are live instantly

set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'
info()  { echo -e "${GREEN}[dev]${NC}  $*"; }
warn()  { echo -e "${YELLOW}[warn]${NC} $*"; }
error() { echo -e "${RED}[error]${NC} $*"; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HS_CLI="/opt/homebrew/bin/hs"
SRC_EDN="$SCRIPT_DIR/src/karabiner.edn"
SRC_HS="$SCRIPT_DIR/src/hammerspoon"
HS_DIR="$HOME/.hammerspoon"

# --- 1. Require goku ---
if ! command -v goku &>/dev/null; then
  error "goku not found. Install with: brew install yqrashawn/goku/goku"
fi
GOKU="$(command -v goku)"
info "goku: $GOKU"

# --- 2. Compile src/karabiner.edn -> karabiner.json ---
info "Compiling src/karabiner.edn -> ~/.config/karabiner/karabiner.json ..."
GOKU_EDN_CONFIG_FILE="$SRC_EDN" "$GOKU"
info "  Done -- Karabiner-Elements activates the new config automatically"

# --- 3. Symlink ~/.hammerspoon -> src/hammerspoon/ ---
if [[ -L "$HS_DIR" && "$(readlink "$HS_DIR")" == "$SRC_HS" ]]; then
  info "~/.hammerspoon already symlinked to project -- skipping"
else
  if [[ -d "$HS_DIR" && ! -L "$HS_DIR" ]]; then
    warn "~/.hammerspoon is a real directory -- backing up to ~/.hammerspoon.bak"
    mv "$HS_DIR" "${HS_DIR}.bak"
    info "Backed up to ~/.hammerspoon.bak"
  elif [[ -e "$HS_DIR" || -L "$HS_DIR" ]]; then
    rm -rf "$HS_DIR"
  fi
  ln -s "$SRC_HS" "$HS_DIR"
  info "~/.hammerspoon -> $SRC_HS (symlinked)"
fi

# --- 4. Reload Hammerspoon ---
if [[ -x "$HS_CLI" ]]; then
  "$HS_CLI" -c 'hs.reload()' 2>/dev/null || true
  info "Hammerspoon reloaded"
else
  warn "hs CLI not found at $HS_CLI"
  warn "Install from Hammerspoon -> Preferences -> Install CLI"
  warn "Or reload manually with Cmd+Opt+R"
fi

info "Done."
