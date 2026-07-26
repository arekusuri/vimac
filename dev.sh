#!/usr/bin/env bash
# vimac dev.sh -- activate project files for development
#
# karabiner : GOKU_EDN_CONFIG_FILE points goku at src/karabiner.edn directly
#             (~/.config/karabiner.edn is never touched)
# hammerspoon: symlinks ~/.hammerspoon/init.lua -> src/hammerspoon/init.lua
#             so edits are live instantly -- just reload

set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'
info()  { echo -e "${GREEN}[dev]${NC}  $*"; }
warn()  { echo -e "${YELLOW}[warn]${NC} $*"; }
error() { echo -e "${RED}[error]${NC} $*"; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HS_CLI="/opt/homebrew/bin/hs"
SRC_EDN="$SCRIPT_DIR/src/karabiner.edn"
SRC_LUA="$SCRIPT_DIR/src/hammerspoon/init.lua"
HS_LUA="$HOME/.hammerspoon/init.lua"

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

# --- 3. Symlink ~/.hammerspoon/init.lua -> src/hammerspoon/init.lua ---
mkdir -p "$HOME/.hammerspoon"
if [[ -L "$HS_LUA" && "$(readlink "$HS_LUA")" == "$SRC_LUA" ]]; then
  info "~/.hammerspoon/init.lua already symlinked to project -- skipping"
else
  # Remove existing file or stale symlink
  [[ -e "$HS_LUA" || -L "$HS_LUA" ]] && rm "$HS_LUA"
  ln -s "$SRC_LUA" "$HS_LUA"
  info "~/.hammerspoon/init.lua -> $SRC_LUA (symlinked)"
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
