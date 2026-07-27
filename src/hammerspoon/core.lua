-- core.lua — shared globals, logging, Karabiner CLI, AX constants
-- Every variable here is intentionally global (no `local`) so all other
-- modules can read/write them directly.  Loaded first by init.lua.

-- ── Debug logging ─────────────────────────────────────────────────────────────
-- To enable: set _VIMAC_DEBUG = true, then run dev.sh.
-- To watch:  tail -f /tmp/vimac.log
_VIMAC_DEBUG = false
function vlog(msg)
  if not _VIMAC_DEBUG then return end
  local f = io.open("/tmp/vimac.log", "a")
  if not f then return end
  f:write(os.date("%H:%M:%S") .. " " .. tostring(msg) .. "\n")
  f:close()
end

-- ── Vim mode state ────────────────────────────────────────────────────────────
_inVimMode        = false  -- true while in NORMAL mode
_viEnabledNow     = false  -- is vi currently enabled for the focused window?
_focusedBundleId  = ""     -- bundle ID of frontmost app
_visualLineMode   = false  -- true while in V (visual LINE) mode
_visualAnchor     = nil    -- 0-based char position where visual mode started (block char index)
_usingFallback    = false  -- block cursor is using the pulsing-dot fallback
_lastInsertElement = nil   -- AX element focused during the last INSERT session
_enterNormalTimer  = nil   -- debounce timer inside viEnterNormal / hyper+f

-- ── Per-window vi state ───────────────────────────────────────────────────────
-- _winVi[windowId] = { enabled = bool, mode = "normal"|"insert" }
-- nil entry = default (vi OFF for unknown windows).
_winVi         = {}
_prevWinId     = nil
_badgeOffTimer = nil   -- auto-hide timer when vi is OFF (shared with badge.lua)

-- ── Cursor skip counter ───────────────────────────────────────────────────────
-- Tracks internally-generated right-arrow events so the EOL guard ignores them.
_skipNextRight = 0
function internalRight()
  _skipNextRight = _skipNextRight + 1
  hs.eventtap.keyStroke({}, "right", 10)
end

-- ── AX app lists ──────────────────────────────────────────────────────────────
-- Bundle IDs where AXLineForIndex is unreliable (whole document = one giant line).
_AX_LINE_SKIP_APPS = {
  ["com.google.Chrome"]        = true,
  ["com.google.Chrome.canary"] = true,
  ["org.mozilla.firefox"]      = true,
  ["com.microsoft.edgemac"]    = true,
}
-- Apps that expose no AXSelectedTextRange at all (custom GPU renderers).
_AX_BLIND_APPS = {
  ["com.sublimetext.4"] = true,
  ["com.sublimetext.3"] = true,
}

-- ── Hot-path AX helper ────────────────────────────────────────────────────────
function _skipAXLinePath()
  return _AX_LINE_SKIP_APPS[_focusedBundleId] or false
end

-- ── Shared scan limit ─────────────────────────────────────────────────────────
-- Max chars to scan per line-boundary search (keeps scans under ~10 s worst-case).
_VL_MAX_SCAN = 2000

-- ── Karabiner CLI ─────────────────────────────────────────────────────────────
local _karaCLI   = "/Library/Application Support/org.pqrs/Karabiner-Elements/bin/karabiner_cli"
local _karaCache = {}   -- last-sent values; skip subprocess when nothing changed

function setKaraVars(vars)
  local parts = {}
  local dirty  = false
  for k, v in pairs(vars) do
    if _karaCache[k] ~= v then dirty = true end
    _karaCache[k] = v
    parts[#parts+1] = '"'..k..'":' .. tostring(v)
  end
  if not dirty then return end   -- nothing changed → no subprocess needed
  hs.task.new(_karaCLI, nil, {"--set-variables",
    "{"..table.concat(parts,",").."}"}):start()
end
