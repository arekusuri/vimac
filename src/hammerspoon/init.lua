-- Load IPC so the `hs` CLI tool can talk to Hammerspoon
require("hs.ipc")

-- ── Debug logging (enabled when _VIMAC_DEBUG = true) ─────────────────────────
-- To enable: set _VIMAC_DEBUG = true below, then run dev.sh.
-- To watch:  tail -f /tmp/vimac.log
local _VIMAC_DEBUG = false  -- set true + run dev.sh to enable; tail -f /tmp/vimac.log
local _logFile = _VIMAC_DEBUG and io.open("/tmp/vimac.log", "a")
local function vlog(msg)
  if not _logFile then return end
  _logFile:write(os.date("%H:%M:%S") .. " " .. tostring(msg) .. "\n")
  _logFile:flush()
end


-- Forward-declare functions defined later so the badge section can call them.
local normalizeViCursor  -- snaps cursor to right-edge on normal-mode entry
local showBlockCursor
local hideBlockCursor
local vlClearState       -- clears visual-LINE anchor/cursor state

-- ─── Vim mode state (used by EOL guard) ──────────────────────────────────────
_inVimMode = false           -- global so shell-called functions can set it

-- Bundle IDs of apps where AXLineForIndex is unreliable (returns the entire
-- document as one giant "line").  For these apps we skip Path 1 entirely.
local _AX_LINE_SKIP_APPS = {
  ["com.google.Chrome"]         = true,
  ["com.google.Chrome.canary"]  = true,
  ["org.mozilla.firefox"]       = true,
  ["com.microsoft.edgemac"]     = true,
}

-- Apps that expose NO AXSelectedTextRange at all (custom renderers).
-- viToggleForWindow skips the retry loop entirely for these and goes
-- straight to the pulsing-dot fallback.
local _AX_BLIND_APPS = {
  ["com.sublimetext.4"] = true,   -- Sublime Text: custom GPU renderer, no AX text
  ["com.sublimetext.3"] = true,
}

-- ── Hot-path caches (updated on window focus) ─────────────────────────────────
-- Avoids IPC calls to macOS window-server on every keypress / arrow event.
local _viEnabledNow    = false   -- is vi currently enabled for the focused window?
local _focusedBundleId = ""      -- bundle ID of frontmost app

local function _skipAXLinePath()
  return _AX_LINE_SKIP_APPS[_focusedBundleId] or false
end

-- Tracks the last AX element that held focus while in INSERT mode.
-- Used to restore focus if esc causes Chrome to blur the element.
local _lastInsertElement = nil


-- Badge alert handle — declared here so ALL functions share the same variable.
local _viAlert = nil

-- Counter for internally-generated right-arrow events (normalizeViCursor).
-- The EOL guard tap passes them through without checking.
local _skipNextRight = 0
local function internalRight()
  _skipNextRight = _skipNextRight + 1
  hs.eventtap.keyStroke({}, "right", 10)
end

-- ─── Per-window vi state ──────────────────────────────────────────────────────
-- Each window independently tracks whether vi is enabled and what mode it was in.
-- Default: vi ON (matching original global-on behavior). cmd+esc DISABLES vi for
-- a specific window; pressing it again re-enables it. Switching windows restores
-- each window's last known state.
--
-- _winVi[windowId] = { enabled = bool, mode = "normal"|"insert" }
-- nil entry = default (vi ON, normal mode)
local _winVi         = {}
local _prevWinId     = nil
local _badgeOffTimer = nil   -- auto-hide timer when vi is OFF
local _visualLineMode = false -- true when inside V (visual LINE) mode
-- Block cursor state — declared early so applyWinViState / viToggleForWindow
-- closures reference this local, not the global nil.
local _usingFallback = false

-- ── Karabiner CLI ─────────────────────────────────────────────────────────────
local _karaCLI  = "/Library/Application Support/org.pqrs/Karabiner-Elements/bin/karabiner_cli"
local _karaCache = {}   -- last-sent values; skip subprocess if nothing changed

local function setKaraVars(vars)
  local parts = {}
  local dirty = false
  for k, v in pairs(vars) do
    if _karaCache[k] ~= v then dirty = true end
    _karaCache[k] = v
    parts[#parts+1] = '"'..k..'":' .. tostring(v)
  end
  if not dirty then return end   -- nothing changed → no subprocess needed
  hs.task.new(_karaCLI, nil, {"--set-variables",
    "{"..table.concat(parts,",").."}"}):start()
end

-- ── Draggable mode badge (replaces hs.alert for the persistent NORMAL label) ──
local _badge        = nil    -- hs.canvas
local _badgePos     = nil    -- {x,y} saved across show/hide
local _badgeDrag    = {active=false}
local _badgeMouseTap = nil

local function showModeBadge(text, fillColor)
  local sf = hs.screen.mainScreen():frame()
  if not _badgePos then
    -- Default: bottom-right corner, 20px from edges
    _badgePos = {x = sf.x + sf.w - 110, y = sf.y + sf.h - 44}
  end
  local w, h = 100, 30

  if not _badge then
    _badge = hs.canvas.new({x=_badgePos.x, y=_badgePos.y, w=w, h=h})
    _badge:level(hs.canvas.windowLevels.overlay + 1)
    _badge:appendElements(
      {type="rectangle", frame={x=0,y=0,w="100%",h="100%"},
       fillColor=fillColor, strokeColor={alpha=0},
       roundedRectRadii={xRadius=5,yRadius=5}},
      {type="text", frame={x=0,y=4,w="100%",h="100%"},
       text=text, textColor={white=1,alpha=1},
       textSize=14, textAlignment="center"}
    )
    _badge:show()
  else
    _badge[1].fillColor = fillColor
    _badge[2].text      = text
    _badge:show()
  end

  -- Mouse drag support — start tap only once
  if not _badgeMouseTap then
    _badgeMouseTap = hs.eventtap.new({
      hs.eventtap.event.types.leftMouseDown,
      hs.eventtap.event.types.leftMouseDragged,
      hs.eventtap.event.types.leftMouseUp,
    }, function(ev)
      local p = ev:location()
      local t = ev:getType()
      if t == hs.eventtap.event.types.leftMouseDown then
        if not _badge then return false end
        local f = _badge:frame()
        if p.x>=f.x and p.x<=f.x+f.w and p.y>=f.y and p.y<=f.y+f.h then
          _badgeDrag = {active=true, sx=p.x, sy=p.y,
                        fx=f.x, fy=f.y, fw=f.w, fh=f.h}
          return true
        end
      elseif t == hs.eventtap.event.types.leftMouseDragged and _badgeDrag.active then
        local nx = _badgeDrag.fx + (p.x - _badgeDrag.sx)
        local ny = _badgeDrag.fy + (p.y - _badgeDrag.sy)
        _badgePos = {x=nx, y=ny}
        _badge:topLeft({x=nx, y=ny})
        return true
      elseif t == hs.eventtap.event.types.leftMouseUp and _badgeDrag.active then
        _badgeDrag = {active=false}
        return true
      end
      return false
    end)
    _badgeMouseTap:start()
  end
end

local function hideModeBadge()
  if _badge then _badge:hide() end
  if _viAlert then hs.alert.closeSpecific(_viAlert); _viAlert = nil end
end

-- Show the "VI OFF" badge for 5 seconds then hide it automatically.
local function showViOffBadge()
  if _badgeOffTimer then _badgeOffTimer:stop(); _badgeOffTimer = nil end
  showModeBadge("  VI OFF  ", {white=0.25, alpha=0.85})
  _badgeOffTimer = hs.timer.doAfter(5, function()
    hideModeBadge()
    _badgeOffTimer = nil
  end)
end

-- ── Apply vi state for a given window ─────────────────────────────────────────
local function applyWinViState(winId)
  -- nil entry = default off
  local st = _winVi[winId] or {enabled=false, mode="normal"}
  _viEnabledNow = st.enabled   -- keep hot-path cache in sync
  if st.enabled then
    -- Cancel any pending VI OFF auto-hide timer
    if _badgeOffTimer then _badgeOffTimer:stop(); _badgeOffTimer = nil end
    if st.mode == "normal" then
      setKaraVars({["vi-disabled"]=0,["vim-mode"]=1,["visual-mode"]=0,
                   ["d-pending"]=0,["g-pending"]=0,["y-pending"]=0})
      _inVimMode = true
      showModeBadge("  NORMAL  ",
        {red=0.75, green=0.1, blue=0.1, alpha=0.9})

      -- Try to show block cursor after AX settles.  macOS can take >30 ms to
      -- re-establish AX focus after a window switch, so the first attempt may
      -- fall back to the dot.  Retry every 100 ms (max 400 ms / 4 retries) until
      -- the real block appears.  Short timeout so Chrome URL bar (which never
      -- exposes AX bounds) doesn't thrash for 2+ seconds.
      local _retryCount = 0
      local function _tryShowBlock()
        if not _inVimMode then return end          -- switched away again
        local _sys = hs.axuielement.systemWideElement()
        local _el  = _sys and _sys:attributeValue("AXFocusedUIElement")
        local _sel = _el  and _el:attributeValue("AXSelectedTextRange")
        vlog("applyWinViState try#" .. _retryCount ..
          " app=" .. tostring(hs.application.frontmostApplication() and
                   hs.application.frontmostApplication():name()) ..
          " sel=" .. (_sel and ("loc=" .. tostring(_sel.location)) or "nil"))
        -- Skip retries for apps that never expose AX text (custom renderers).
        local _curApp = hs.application.frontmostApplication()
        local _axBlind = _curApp and _AX_BLIND_APPS[_curApp:bundleID()] or false
        -- normalizeViCursor only on the first attempt — retries must NOT re-normalize
        -- or the cursor drifts left by 1 on every retry tick.
        if _retryCount == 0 and not _axBlind then
          pcall(normalizeViCursor)
        end
        pcall(showBlockCursor)
        vlog("  after showBlockCursor fallback=" .. tostring(_usingFallback))
        if _usingFallback and not _axBlind and _retryCount < 4 then
          _retryCount = _retryCount + 1
          hs.timer.doAfter(0.1, _tryShowBlock)
        end
      end
      hs.timer.doAfter(0.03, _tryShowBlock)    -- first attempt at 30 ms
    else
      -- insert mode
      setKaraVars({["vi-disabled"]=0,["vim-mode"]=0,["visual-mode"]=0,
                   ["d-pending"]=0,["g-pending"]=0,["y-pending"]=0})
      _inVimMode = false
      hideBlockCursor()
      showModeBadge("  INSERT  ", {red=0.1, green=0.55, blue=0.1, alpha=0.9})
    end
  else
    -- Vi OFF
    setKaraVars({["vi-disabled"]=1,["vim-mode"]=0,["visual-mode"]=0,
                 ["d-pending"]=0,["g-pending"]=0,["y-pending"]=0})
    _inVimMode = false
    hideBlockCursor()
    hideModeBadge()   -- silent: just arrived at an off window, no need to announce
  end
end

-- ── cmd+esc handler: toggle vi for the focused window only ────────────────────
function viToggleForWindow()
  local win   = hs.window.focusedWindow()
  local winId = win and win:id()
  if not winId then return end

  -- Default state is off for unknown windows.
  local st = _winVi[winId] or {enabled=false, mode="normal"}
  st.enabled = not st.enabled
  if st.enabled then st.mode = "normal" end
  _winVi[winId] = st

  vlog("viToggleForWindow enabled=" .. tostring(st.enabled) .. " winId=" .. tostring(winId))
  applyWinViState(winId)   -- also updates _viEnabledNow

  -- Idle watch: start when vi turns on, cancel when it turns off.
  if st.enabled then _startIdleWatch() else _stopIdleWatch() end

  -- When enabling vi, the block cursor requires a live AX cursor position.
  -- cmd+esc can transiently disrupt AX focus for longer than the 30 ms delay
  -- inside applyWinViState.  Retry every 100 ms until the block appears (max 3 s).
  if st.enabled then
    local _retryCount = 0
    local function _retryBlock()
      _retryCount = _retryCount + 1
      if not _inVimMode then return end          -- vi was disabled meanwhile
      if not _usingFallback then return end      -- block cursor already showing ✓
      if _retryCount > 4 then return end         -- 400 ms timeout
      pcall(normalizeViCursor)
      pcall(showBlockCursor)
      hs.timer.doAfter(0.1, _retryBlock)
    end
    hs.timer.doAfter(0.1, _retryBlock)          -- first retry at 100 ms
  end

  -- Brief flash
  local msg = st.enabled and "  VI ON  " or "  VI OFF  "
  local col = st.enabled and {red=0.15,green=0.6,blue=0.15,alpha=0.85}
                          or  {white=0.15,alpha=0.85}
  hs.alert.show(msg, {textColor={white=0.9,alpha=1}, fillColor=col,
    strokeColor={alpha=0}, textSize=14, radius=5, atScreenEdge=2},
    hs.screen.mainScreen(), 1.5)
end

-- ── Idle auto-exit ───────────────────────────────────────────────────────────
-- If vi mode is active and no key is pressed for _IDLE_SECS seconds, vimac
-- automatically disables itself for the current window (same as cmd+esc).
local _IDLE_SECS        = 120   -- 2 minutes
local _lastActivityTime = 0     -- hs.timer.secondsSinceEpoch() of last keypress
local _idleWatcher      = nil   -- single timer, rescheduled instead of recreated

local function _idleExitVi()
  local win   = hs.window.focusedWindow()
  local winId = win and win:id()
  if not (winId and _winVi[winId] and _winVi[winId].enabled) then return end
  _winVi[winId] = {enabled=false, mode="normal"}
  _viEnabledNow = false
  setKaraVars({["vi-disabled"]=1,["vim-mode"]=0,["visual-mode"]=0,
               ["d-pending"]=0,["y-pending"]=0,["g-pending"]=0,
               ["dg-pending"]=0,["indent-pending"]=0,["dedent-pending"]=0})
  _inVimMode = false
  _visualLineMode = false
  vlClearState()
  showViOffBadge()
  hideBlockCursor()
end

local function _scheduleIdleCheck(afterSecs)
  if _idleWatcher then _idleWatcher:stop() end
  _idleWatcher = hs.timer.doAfter(math.max(afterSecs, 1), function()
    _idleWatcher = nil
    if not _viEnabledNow then return end
    local elapsed = hs.timer.secondsSinceEpoch() - _lastActivityTime
    if elapsed >= _IDLE_SECS then
      _idleExitVi()
    else
      _scheduleIdleCheck(_IDLE_SECS - elapsed)  -- user was active; try again later
    end
  end)
end

local function _startIdleWatch()
  _lastActivityTime = hs.timer.secondsSinceEpoch()
  _scheduleIdleCheck(_IDLE_SECS)
end

local function _stopIdleWatch()
  if _idleWatcher then _idleWatcher:stop(); _idleWatcher = nil end
end

-- Lightweight tap: records last-activity timestamp on any keypress while vi is
-- active.  Pure number assignment — no IPC, no timer object creation.
_idleKeyTap = hs.eventtap.new({hs.eventtap.event.types.keyDown}, function(_)
  if _viEnabledNow then
    _lastActivityTime = hs.timer.secondsSinceEpoch()
  end
  return false
end)
_idleKeyTap:start()

-- ── Window-focus watcher ───────────────────────────────────────────────────────
-- ── Window-focus watcher ──────────────────────────────────────────────────────
-- Use hs.window.filter at log-level 0 (silent).
-- The old level-5 (verbose) logged EVERY system window event and made
-- Hammerspoon sluggish. Level 0 keeps the full window-tracking capability
-- (including same-app window switches) without any log overhead.
-- hs.application.watcher was tried as a replacement but only fires on app
-- switches, missing intra-app window changes (e.g. two VS Code windows with
-- different vi states) — which left vim-mode=1 stuck and blocked keys like y.
local function onWindowFocus(win)
  if not win then return end
  local newId = win:id()
  if newId == _prevWinId then return end   -- same window, nothing to do
  if _prevWinId then
    local prev = _winVi[_prevWinId] or {enabled=false, mode="normal"}
    if prev.enabled then prev.mode = _inVimMode and "normal" or "insert" end
    _winVi[_prevWinId] = prev
  end
  _prevWinId = newId
  -- Update hot-path caches before applyWinViState so taps see the right values.
  local focusedApp = win:application()
  _focusedBundleId = focusedApp and focusedApp:bundleID() or ""
  applyWinViState(newId)
  -- Idle watch: run only while in a vi-enabled window.
  local st = _winVi[newId] or {enabled=false}
  if st.enabled then _startIdleWatch() else _stopIdleWatch() end
end

-- ── App-level watcher (immediate, no init delay) ────────────────────────────
-- Fires the moment you switch apps. Catches the common case (Chrome ↔ VS Code)
-- without waiting for hs.window.filter to finish its startup scan.
_appWatcher = hs.application.watcher.new(function(_, event, app)
  if event == hs.application.watcher.activated then
    -- Update bundle ID cache immediately (before the 20 ms onWindowFocus delay)
    -- so _eolGuard and _idleKeyTap see the right app during the transition.
    if app then _focusedBundleId = app:bundleID() or "" end
    hs.timer.doAfter(0.02, function()
      onWindowFocus(hs.window.focusedWindow())
    end)
  end
end)
_appWatcher:start()

-- ── Window-level watcher (handles same-app window switches) ─────────────────
-- hs.window.filter tracks focus at the individual-window level, so two VS Code
-- windows with different vi states are handled correctly. Log level 0 = silent.
-- Takes a few seconds to initialize on startup — the app watcher above bridges
-- that gap for cross-app switches.
_winFocusFilter = hs.window.filter.new(nil, "viWinFilter", 0)
_winFocusFilter:subscribe(hs.window.filter.windowFocused, function(win)
  onWindowFocus(win)
end)

-- ── Startup: hard-reset all Karabiner vi variables to safe defaults ───────────
-- Karabiner variables survive Hammerspoon reloads. Without this, a previous
-- session's vim-mode=1 keeps blocking keys like y/d/w even in vi-OFF windows
-- until the window-focus watcher fires and calls applyWinViState.
setKaraVars({["vi-disabled"]=1, ["vim-mode"]=0, ["visual-mode"]=0,
             ["d-pending"]=0,   ["g-pending"]=0, ["y-pending"]=0,
             ["dg-pending"]=0,  ["indent-pending"]=0, ["dedent-pending"]=0})
-- After a short delay, apply the actual vi state for whichever window is focused.
hs.timer.doAfter(0.3, function()
  local win = hs.window.focusedWindow()
  if win then
    _prevWinId = win:id()
    applyWinViState(win:id())
  end
end)

-- ─── Vi Mode Badge ───────────────────────────────────────────────────────────

-- Pending normalize timer — cancelled if viEnterNormal fires again quickly.
local _enterNormalTimer = nil

function viEnterNormal()
  _inVimMode = true
  _visualLineMode = false
  vlClearState()

  -- Phase 1: badge renders immediately (no AX queries needed).
  showModeBadge("  NORMAL  ", {red=0.75, green=0.1, blue=0.1, alpha=0.9})

  -- Phase 2: AX cursor work deferred so the badge paints on the next frame
  -- before the (potentially slow) normalize + block-cursor queries run.
  if _enterNormalTimer then _enterNormalTimer:stop(); _enterNormalTimer = nil end
  _enterNormalTimer = hs.timer.doAfter(0, function()
    _enterNormalTimer = nil
    if not _inVimMode then return end

    -- Restore focus if esc caused Chrome to blur the text element.
    -- Only attempt if the focused element is now NOT a text-entry role.
    if _lastInsertElement then
      local sys2 = hs.axuielement.systemWideElement()
      local cur  = sys2 and sys2:attributeValue("AXFocusedUIElement")
      local curRole = cur and cur:attributeValue("AXRole") or ""
      local isText  = (curRole == "AXTextField") or (curRole == "AXTextArea")
                      or (curRole == "AXComboBox") or (curRole == "AXWebArea")
      if not isText then
        pcall(function()
          _lastInsertElement:setAttributeValue("AXFocused", true)
        end)
      end
    end

    normalizeViCursor()
    showBlockCursor()
  end)
end

function viEnterInsert()
  -- `i` — place cursor at left edge of block char (N), ready to insert before it.
  -- macOS cursor is at N+1; we move it to N.
  -- The only exception is pos==0 (nothing to the left of the document start).
  _inVimMode = false
  _visualLineMode = false
  vlClearState()

  -- Phase 1: badge + hide block cursor IMMEDIATELY — zero AX calls here.
  showModeBadge("  INSERT  ", {red=0.1, green=0.55, blue=0.1, alpha=0.9})
  hideBlockCursor()

  -- Phase 2 (deferred): move cursor left 1 so insertion lands BEFORE the block char,
  -- then record focused element for focus-restoration on esc.
  -- Right-edge model: cursor is at N+1 (right edge of block char N); move to N.
  hs.timer.doAfter(0, function()
    if _inVimMode then return end   -- already back in normal mode, skip
    local sys2 = hs.axuielement.systemWideElement()
    local el2  = sys2 and sys2:attributeValue("AXFocusedUIElement")
    if el2 then
      local sel2 = el2:attributeValue("AXSelectedTextRange")
      if sel2 and sel2.location > 0 then
        local ok = el2:setAttributeValue("AXSelectedTextRange",
                     {location = sel2.location - 1, length = 0})
        if not ok then hs.eventtap.keyStroke({}, "left", 500) end
      end
      _lastInsertElement = el2
    end
  end)
end

function viEnterAppend()
  -- `a`/`s`/`A`/`o`/`O` — insert AFTER the block char.
  -- Right-edge model: cursor is at N+1 (right edge of block char N).
  -- Cursor is already past the block — no movement needed for append.
  _inVimMode = false
  showModeBadge("  INSERT  ", {red=0.1, green=0.55, blue=0.1, alpha=0.9})
  hideBlockCursor()
  hs.timer.doAfter(0, function()
    if _inVimMode then return end
    local sys = hs.axuielement.systemWideElement()
    local el  = sys and sys:attributeValue("AXFocusedUIElement")
    if el then _lastInsertElement = el end
  end)
end

function viEnterVisual()
  _visualLineMode = false
  vlClearState()
  showModeBadge("  VISUAL  ", {red=0.1, green=0.35, blue=0.8, alpha=0.9})

  -- Pre-select the block char so it's highlighted immediately on v.
  -- Right-edge model: cursor is at N+1; block char is at N = cursor-1.
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if el and sel then
    local N = sel.location - 1   -- block char = char BEFORE cursor
    if N >= 0 then
      el:setAttributeValue("AXSelectedTextRange", {location = N, length = 1})
    end
  end

  hideBlockCursor()
end

-- ── Visual line mode selection state ─────────────────────────────────────────
-- Vim visual-LINE semantics: the ANCHOR line is fixed (where V was pressed).
-- The CURSOR line moves with k/j.  Selection always spans
--   min(anchor, cursor) → max(anchor, cursor)  (complete lines only).
--
-- Example: V j j k k from line N
--   j  → cursor=N+1  selection=N…N+1
--   j  → cursor=N+2  selection=N…N+2
--   k  → cursor=N+1  selection=N…N+1
--   k  → cursor=N    selection=N       ← back to single line  ✓
--
-- _vl_*LineEnd is the position of the \n (or EOD) — NOT the char after it.
-- This is consistent with vlLineEnd() below.
local _vl_anchorLineStart = nil
local _vl_anchorLineEnd   = nil
local _vl_cursorLineStart = nil
local _vl_cursorLineEnd   = nil
local _vlLineCount  = 1    -- total lines in current VL selection (≥ 1)
local _vlKbFallback = false -- set true once AX write is silently ignored
-- Counter that lets re-injected shift+up/down (browser whole-line sequences) bypass
-- the _visualLineKJTap without recursing.
local _vlBrowserSkipKeys = 0

-- Helpers shared by viEnterVisualLine and the k/j tap.
-- Max chars scanned per line-boundary search.  At 1–5 ms/AX-call a 2 000-char
-- limit keeps each scan under ~10 s worst-case; most lines are < 300 chars.
local _VL_MAX_SCAN = 2000

local function vlLineStart(el, pos)
  -- First char of the line containing pos.  Scans backward up to _VL_MAX_SCAN.
  if pos == 0 then return 0 end
  local stop = math.max(0, pos - _VL_MAX_SCAN)
  for i = pos - 1, stop, -1 do
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
    if not ch or ch == "\n" or ch == "\r" then return i + 1 end
  end
  return stop  -- capped: treat limit as line start
end

local function vlLineEnd(el, fromPos)
  -- Position of the \n (or EOD) ending the line.  Scans forward up to _VL_MAX_SCAN.
  local stop = fromPos + _VL_MAX_SCAN
  for i = fromPos, stop do
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
    if not ch or ch == "" or ch == "\n" or ch == "\r" then return i end
  end
  return stop  -- capped: treat limit as line end
end

local function vlApplySelection(el)
  if _vl_anchorLineStart == nil then return end
  local topStart = math.min(_vl_anchorLineStart, _vl_cursorLineStart)
  local botEnd   = math.max(_vl_anchorLineEnd,   _vl_cursorLineEnd)
  -- Include the \n at botEnd so the selection covers COMPLETE lines.
  -- vlLineEnd returns the position of the \n (or EOD); +1 includes it.
  -- At EOD (no trailing \n), AX clamps the length silently — safe to over-ask.
  local len = (botEnd + 1) - topStart
  vlog(string.format("vlApplySelection: loc=%d len=%d (anchor=%d..%d cursor=%d..%d)",
       topStart, len,
       _vl_anchorLineStart, _vl_anchorLineEnd,
       _vl_cursorLineStart, _vl_cursorLineEnd))

  if not _vlKbFallback then
    -- Primary: AX write.  Fast and exact — works for most apps.
    -- Use closure form of pcall so that even the method-lookup (el.setAttributeValue)
    -- is protected; the bare pcall(el.method, el, ...) form evaluates the method
    -- outside pcall's protection, which can crash on stale AX element references.
    vlog("vlApplySelection: attempting AX write")
    local ok = pcall(function()
      el:setAttributeValue("AXSelectedTextRange", {location = topStart, length = len})
    end)
    if ok then
      vlog("vlApplySelection: AX write accepted ✓")
      return
    end
    -- pcall raised an error → write genuinely rejected → fall back to keyboard events.
    vlog("vlApplySelection: AX write raised error, switching to keyboard fallback")
    _vlKbFallback = true
  end

  -- ── Keyboard fallback ─────────────────────────────────────────────────────
  -- Used when AX selection writes are silently ignored (Chrome/Firefox/Edge
  -- web-content areas).  Strategy:
  --   1. Reposition cursor to topStart — try AX first, then cmd+left.
  --      cmd+left is needed when AX cursor writes also fail (e.g. Google Docs)
  --      AND the editor cursor is still on the anchor line (shift+down was
  --      swallowed by the tap, so the real cursor hasn't moved from V-press).
  --   2. For each line in the selection except the last: shift+cmd+right (→EOL)
  --      then shift+right (cross the \n).
  --   3. Final line: shift+cmd+right (→EOL).
  --
  -- _vlLineCount tracks total lines in the selection (1 on V, +1 per j, etc.).
  vlog("vlApplySelection: attempting cursor-only AX reposition to " .. topStart)
  local cursorOk = pcall(function()
    el:setAttributeValue("AXSelectedTextRange", {location = topStart, length = 0})
  end)
  if not cursorOk then
    -- AX cursor write also rejected — use cmd+left to reach BOL.
    -- This relies on the editor cursor being on the anchor line, which holds
    -- because the _visualLineKJTap swallows shift+down (cursor never moved).
    vlog("vlApplySelection: AX cursor reposition failed, using cmd+left for BOL")
    hs.eventtap.keyStroke({"cmd"}, "left", 0)
  end
  local nLines = _vlLineCount
  for _ = 1, nLines - 1 do
    hs.eventtap.keyStroke({"shift","cmd"}, "right", 0)  -- extend to EOL of this line
    hs.eventtap.keyStroke({"shift"}, "right", 0)         -- cross the \n to next line
  end
  hs.eventtap.keyStroke({"shift","cmd"}, "right", 0)     -- extend to EOL of last line
  vlog(string.format("vlApplySelection: keyboard fallback applied (%d lines)", nLines))
end

vlClearState = function()  -- assigns into the forward-declared upvalue (line ~20)
  _vl_anchorLineStart = nil; _vl_anchorLineEnd   = nil
  _vl_cursorLineStart = nil; _vl_cursorLineEnd   = nil
  _vlLineCount  = 1
  _vlKbFallback = false   -- re-probe AX write on next V session
  _vlBrowserSkipKeys = 0  -- discard any pending passthrough tokens
end

-- ── viEnterVisualLine ─────────────────────────────────────────────────────────
-- V (Shift+V): visual LINE mode — selects the entire current line immediately.
-- k/j move the cursor line up/down (handled by _visualLineKJTap below).
-- y copies with trailing \n so viPaste() treats it as linewise.
-- d/x deletes all selected lines.
function viEnterVisualLine()
  vlog("viEnterVisualLine called")
  _visualLineMode = true
  vlClearState()   -- discard any stale anchor/cursor state from a prior V session
  showModeBadge("VISUAL LINE", {red=0.1, green=0.35, blue=0.8, alpha=0.9})
  hideBlockCursor()

  -- Browser fallback: AXStringForRange can't scan line boundaries in Chrome/GDocs.
  -- Select the current line with cmd+left → cmd+shift+right (no j/k extension).
  if _AX_LINE_SKIP_APPS[_focusedBundleId] then
    hs.eventtap.keyStroke({"cmd"}, "left", 0)           -- go to BOL
    hs.eventtap.keyStroke({"cmd","shift"}, "right", 0)  -- select to EOL
    return
  end

  local function _initVL()
    local sys = hs.axuielement.systemWideElement()
    local el  = sys and sys:attributeValue("AXFocusedUIElement")
    local sel = el  and el:attributeValue("AXSelectedTextRange")
    if not (el and sel) then
      vlog("viEnterVisualLine._initVL: no el or sel – returning false")
      return false
    end

    -- Right-edge model: block char is at cursor-1.
    local blockChar = sel.location - 1
    if blockChar < 0 then blockChar = 0 end

    -- Full-line boundaries for the current line.
    local lineStart = vlLineStart(el, blockChar)
    local lineEnd   = vlLineEnd(el, blockChar)   -- position of \n or EOD

    vlog(string.format("viEnterVisualLine._initVL: cursor=%d blockChar=%d lineStart=%d lineEnd=%d",
         sel.location, blockChar, lineStart, lineEnd))

    -- Anchor and cursor both start on the same line.
    _vl_anchorLineStart = lineStart; _vl_anchorLineEnd = lineEnd
    _vl_cursorLineStart = lineStart; _vl_cursorLineEnd = lineEnd
    _vlLineCount = 1

    vlApplySelection(el)
    return true
  end

  if not _initVL() then
    -- AX focus not ready yet (hyper+l arrived before AX settled).
    -- Retry once after a brief delay; j/k tap has its own lazy-init as backup.
    hs.timer.doAfter(0.05, function()
      if _visualLineMode then _initVL() end
    end)
  end
end

function viKill()
  _inVimMode = false
  _viEnabledNow = false
  _stopIdleWatch()
  showViOffBadge()
  hideBlockCursor()
  local win = hs.window.focusedWindow()
  local winId = win and win:id()
  if winId then
    _winVi[winId] = {enabled=false, mode="normal"}
  end
end

function viRevive()
  -- Legacy stub — per-window toggle now handled by viToggleForWindow().
end

-- ─── Block Cursor ────────────────────────────────────────────────────────────
-- Primary path: macOS Accessibility API (works in most native apps).
-- Fallback: pulsing red dot at last mouse position (Sublime, Chrome, etc.).

local _blockCursor      = nil
local _blockCursorTimer = nil

-- Returns screen bounds for the character the vim block covers.
-- NEVER moves the insertion point — drawing only.
local function getCaretBounds()
  local sys = hs.axuielement.systemWideElement()
  if not sys then return nil end
  local el = sys:attributeValue("AXFocusedUIElement")
  if not el then return nil end

  local selRange = el:attributeValue("AXSelectedTextRange")
  if not selRange then return nil end
  local pos = selRange.location

  -- Glyph with positive height: newlines have h ≈ 0.
  -- We do NOT filter on w here so spaces (w ≤ 1 in many apps) are included;
  -- drawBlock() already synthesises a minimum width when b.w ≤ 2.
  local function charBounds(n)
    if n < 0 then return nil end
    local b = el:parameterizedAttributeValue("AXBoundsForRange", {location=n, length=1})
    if b and b.h > 2 then return b end
    return nil
  end

  -- Strict filter used only to detect the LAST visible (non-newline, non-space)
  -- char on a line, so we can clamp the block to it.
  local function visGlyph(n)
    if n < 0 then return false end
    local b = el:parameterizedAttributeValue("AXBoundsForRange", {location=n, length=1})
    return b and b.h > 2 and b.w > 1
  end

  -- ── Line-aware path ───────────────────────────────────────────────────────
  -- Skip entirely for Chrome/Firefox/Edge — their AX reports the whole document
  -- as one line, causing O(N) scans.  Also skip when the range is huge.
  local _MAX_LINE = 500
  local lineNum = (not _skipAXLinePath()) and
                  el:parameterizedAttributeValue("AXLineForIndex", pos)
  if lineNum then
    local lr = el:parameterizedAttributeValue("AXRangeForLine", lineNum)
    if lr and lr.length <= _MAX_LINE then
      local ls = lr.location
      local le = ls + lr.length
      -- Find last non-newline char; cap scan to avoid O(line) AX calls.
      local lastVis = le - 1
      local scanned = 0
      while lastVis > ls and not charBounds(lastVis) and scanned < 50 do
        lastVis = lastVis - 1; scanned = scanned + 1
      end

      -- Right-edge model: block char is AT pos-1; clamp to [ls, lastVis].
      local charIdx = math.min(pos - 1, lastVis)
      charIdx = math.max(charIdx, ls)
      local b = charBounds(charIdx)
      if b then return b end
    end
  end

  -- ── Fallback A: char BEFORE insertion point (right-edge model), then further left ──
  -- Also try pos itself: some apps (Chrome URL bar) return caret bounds for the
  -- cursor position but nil for interior character ranges.
  local b = charBounds(pos - 1)
  if b then return b end
  b = charBounds(pos - 2)
  if b then return b end
  b = charBounds(pos)        -- cursor position fallback (e.g. Chrome URL bar)
  if b then return b end

  -- ── Fallback B: raw insertion-point bounds ────────────────────────────────
  return el:parameterizedAttributeValue("AXBoundsForRange", selRange)
end

-- One-time snap when entering NORMAL mode.
-- Ensures cursor is never before the first char of a line (canonical: right edge).
-- Three progressively broader detection paths; key-event fallback when AX write fails.
-- Public wrapper: re-normalize the block cursor position after any operation
-- (undo, redo, etc.) that leaves the macOS cursor at the left edge of a char.
function viNudgeCursor()
  hs.timer.doAfter(0.07, function()
    normalizeViCursor()
  end)
end

normalizeViCursor = function()
  local sys = hs.axuielement.systemWideElement()
  if not sys then return end
  local el = sys:attributeValue("AXFocusedUIElement")
  if not el then return end
  local sel = el:attributeValue("AXSelectedTextRange")
  if not sel then return end
  local pos = sel.location

  -- If entering normal mode with an active selection (e.g. after * / ? / n find
  -- result, or cmd+f returning a highlighted match), collapse it so the block
  -- lands on the FIRST selected character, not the char before it.
  -- Right-edge model: block on char N requires cursor at N+1.
  -- sel.location is the start of the match, so cursor = sel.location+1 → block = sel.location ✓
  if sel.length > 0 then
    pos = sel.location + 1
    pcall(el.setAttributeValue, el, "AXSelectedTextRange", {location=pos, length=0})
  end

  -- "visible" here means "has positive height" — spaces qualify, pure newlines don't.
  -- We keep spaces because leading/trailing indentation is a valid block position.
  local function isVis(n)
    if n < 0 then return false end
    local b = el:parameterizedAttributeValue("AXBoundsForRange", {location=n, length=1})
    return b and b.h > 2   -- no w filter: spaces have w≤1 in many apps
  end
  local function applyDelta(delta)
    if delta == 0 then return end
    local newPos = pos + delta
    -- Try AX write. If it raises (read-only attr etc.) → fall back to key event.
    -- IMPORTANT: do NOT fall back to a key event when the write didn't error, even
    -- if the immediate read-back returns the old value.  AX writes can be async:
    -- reading right after writing sometimes returns the stale position, which
    -- previously caused a double-move bug (AX write moved to ls+1 *and* the
    -- "fallback" arrow key then moved to ls+2 → block landed on 2nd char at BOL).
    local writeOk = pcall(el.setAttributeValue, el, "AXSelectedTextRange",
                          {location=newPos, length=0})
    if writeOk then
      return   -- write accepted: trust it, even if read-back is momentarily stale
    end
    -- pcall errored (write genuinely rejected): use key event.
    if delta > 0 then internalRight()
    else hs.eventtap.keyStroke({}, "left", 500) end
  end

  -- Right-edge model: block = char BEFORE cursor (pos-1).
  -- Valid range: pos ∈ [ls+1, lastVis+1].
  --   pos == ls  → cursor at line start, block would be on previous line's \n → move right.
  --   pos > lastVis+1 → cursor past last real char → move left.
  -- Empty-line guard: if pos is at a \n with nothing before it on the line, leave it alone.
  local function isEmptyLine()
    -- In right-edge model pos-1 is the "block char".  An empty line has pos==ls
    -- and the char AT pos (to the right) is \n.
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=pos, length=1})
    if ch ~= "\n" and ch ~= "\r" and ch ~= nil then return false end
    if pos == 0 then return true end
    local prev = el:parameterizedAttributeValue("AXStringForRange", {location=pos-1, length=1})
    return prev == "\n" or prev == "\r" or prev == nil
  end

  if isEmptyLine() then return end  -- cursor already at correct right-edge of empty line

  -- ── Path 1: AXLineForIndex — native apps (TextEdit, Terminal…) ────────────
  -- Skipped for Chrome/Firefox/Edge (reports whole doc as one line → huge scan).
  local _MAX_LINE = 500
  local lineNum = (not _skipAXLinePath()) and
                  el:parameterizedAttributeValue("AXLineForIndex", pos)
  if lineNum ~= nil then
    local lr = el:parameterizedAttributeValue("AXRangeForLine", lineNum)
    if lr and lr.length <= _MAX_LINE then
      local ls = lr.location
      local le = ls + lr.length
      -- Sanity check: pos must actually be within this line's range.
      -- Some apps return AXLineForIndex=0 for any pos → spurious clamp to line 1.
      if pos < ls or pos > le then
        -- intentional fall-through to Path 2/3
      elseif le - ls <= 1 then
        return   -- empty line
      else
        -- EOL clamp: scan back at most 50 chars to find last visible position.
        local lastVis = le - 1
        local scanned = 0
        while lastVis > ls and not isVis(lastVis) and scanned < 50 do
          lastVis = lastVis - 1; scanned = scanned + 1
        end
        -- Right-edge model: valid range is [ls+1, lastVis+1].
        --   pos < ls+1  → cursor at/before line start → move right onto first char.
        --   pos > lastVis+1 → cursor past last real char → move left to last char.
        if pos < ls + 1 then applyDelta(ls + 1 - pos)
        elseif pos > lastVis + 1 then applyDelta(lastVis + 1 - pos) end
        return
      end
    end
  end

  -- ── Path 2: AXStringForRange — right-edge model ──────────────────────────
  -- Block char = char AT pos-1.
  -- If pos-1 is \n/nil we are at a line boundary:
  --   • char AT pos is a real char → we're at line start → move right 1.
  --   • char AT pos is also \n/nil → past EOL or empty line → move left 1.
  local prevStr = pos > 0 and
    el:parameterizedAttributeValue("AXStringForRange", {location = pos - 1, length = 1})
  if pos == 0 or prevStr == "\n" or prevStr == "\r" or prevStr == nil or prevStr == "" then
    local nextStr = el:parameterizedAttributeValue("AXStringForRange", {location = pos, length = 1})
    if nextStr and nextStr ~= "\n" and nextStr ~= "\r" and nextStr ~= "" then
      applyDelta(1)   -- at line start: move cursor right so block sits on first char
    else
      applyDelta(-1)  -- past EOL: move left onto last real char
    end
    return
  end

  -- ── Path 3: bounds check — when string API unavailable ───────────────────
  -- If char at pos-1 is invisible (newline/past EOD) → same disambiguation.
  -- IMPORTANT: if AXBoundsForRange is entirely unsupported (e.g. Chrome URL
  -- bar returns nil for EVERY position), both bPrev and bNext will be nil.
  -- In that case we cannot determine direction — leave cursor where it is.
  local bPrev = pos > 0 and
    el:parameterizedAttributeValue("AXBoundsForRange", {location = pos - 1, length = 1})
  if not bPrev or (type(bPrev) == "table" and bPrev.h <= 2) then
    local bNext = el:parameterizedAttributeValue("AXBoundsForRange", {location = pos, length = 1})
    if bNext and bNext.h > 2 then
      applyDelta(1)   -- at line start: char to right is visible → move right
    elseif bPrev == false then
      applyDelta(1)   -- pos was 0, bNext visible above → move right
    elseif type(bPrev) == "table" then
      applyDelta(-1)  -- bPrev had h≤2 (newline) AND bNext also bad → past EOL
    end
    -- bPrev==nil (bounds unsupported entirely): do nothing — can't determine direction
  end
end

local _padT  = 5   -- extra pixels added above (taller toward top)
local _padB  = 2   -- extra pixels added below
local _padR  = 2   -- extra pixels added to the right (wider cursor)

local function drawBlock(b)
  local h = math.max(b.h, 15) + _padT + _padB
  local w = ((b.w > 2) and b.w or math.floor(h * 0.60)) + _padR
  local y = b.y - _padT   -- shift up by top padding

  if not _blockCursor then
    _blockCursor = hs.canvas.new({ x = b.x, y = y, w = w, h = h })

    -- Semi-transparent fill suppresses the system I-beam cursor that would
    -- otherwise blink inside the block; 25% red is subtle but enough to cover
    -- the thin blinking caret while keeping the underlying character readable.
    _blockCursor:appendElements({
      type             = "rectangle",
      frame            = { x = "0%", y = "0%", w = "100%", h = "100%" },
      fillColor        = { red = 0.0, green = 0.4, blue = 1.0, alpha = 0.35 },
      strokeColor      = { red = 0.0, green = 0.4, blue = 1.0, alpha = 1.0 },
      strokeWidth      = 2,
      roundedRectRadii = { xRadius = 1, yRadius = 1 },
    })
    -- Thicker right border drawn as a separate line on top of the rectangle.
    _blockCursor:appendElements({
      type        = "segments",
      coordinates = { { x = "100%", y = "0%" }, { x = "100%", y = "100%" } },
      strokeColor = { red = 0.0, green = 0.4, blue = 1.0, alpha = 1.0 },
      strokeWidth = 7,
    })

    _blockCursor:level(hs.canvas.windowLevels.overlay)
    _blockCursor:show()
  else
    _blockCursor:frame({ x = b.x, y = y, w = w, h = h })
  end
end

local _fallbackRetryCount = 0
local function updateBlockCursor()
  if not _blockCursor then return end
  if _usingFallback then
    -- Periodically attempt to escape fallback: AX may have become available
    -- after a brief delay (e.g. right after cmd+esc toggles vi on).
    _fallbackRetryCount = (_fallbackRetryCount or 0) + 1
    if _fallbackRetryCount % 2 ~= 0 then return end  -- retry every ~600 ms
    local ok2, b2 = pcall(getCaretBounds)
    if ok2 and b2 and b2.h > 0 then
      -- AX works now — upgrade from fallback to real block cursor.
      showBlockCursor()
    end
    return
  end
  local ok, b = pcall(getCaretBounds)
  if ok and b and b.h > 0 then drawBlock(b) end
end

-- Lightweight "cursor moved" nudge: redraws block cursor once after a short
-- settling delay.  Called from the EOL guard so arrow-key navigation stays
-- responsive without the 20 Hz background poll.
local _cursorMoveTimer = nil
local function scheduleCursorRedraw(delayMs)
  if not _inVimMode then return end
  if _cursorMoveTimer then _cursorMoveTimer:stop() end
  _cursorMoveTimer = hs.timer.doAfter((delayMs or 40) / 1000, function()
    _cursorMoveTimer = nil
    if not _inVimMode then return end
    updateBlockCursor()
  end)
end

showBlockCursor = function()
  if _blockCursorTimer then _blockCursorTimer:stop() end
  if _blockCursor then _blockCursor:hide(); _blockCursor:delete() end
  _blockCursor = nil; _blockCursorTimer = nil; _usingFallback = false

  local ok, b = pcall(getCaretBounds)
  if ok and b and b.h > 0 then
    drawBlock(b)
    -- 300 ms safety-net poll (catches mouse clicks, programmatic moves).
    -- Arrow-key navigation fires scheduleCursorRedraw() for fast per-move updates.
    _blockCursorTimer = hs.timer.doEvery(0.3, updateBlockCursor)
  else
    -- Fallback: pulsing red dot at last mouse position
    _usingFallback = true
    local mp = hs.mouse.absolutePosition()
    local sz = 12
    local canvas = hs.canvas.new({ x = mp.x - sz/2, y = mp.y - sz, w = sz, h = sz })
    canvas:appendElements({
      type        = "circle",
      fillColor   = { red = 0.0, green = 0.4, blue = 1.0, alpha = 0.9 },
      strokeColor = { red = 0.0, green = 0.4, blue = 1.0, alpha = 1.0 },
      strokeWidth = 1.5,
    })
    canvas:level(hs.canvas.windowLevels.overlay)
    canvas:show()
    _blockCursor = canvas
    local phase = 0
    _blockCursorTimer = hs.timer.doEvery(0.08, function()
      if not _blockCursor then return end
      phase = phase + 0.18
      local a = 0.55 + 0.35 * math.sin(phase)
      _blockCursor:elementAttribute(1, "fillColor",
        { red = 0.2, green = 0.9, blue = 0.2, alpha = a })
    end)
  end
end

-- ─── D: delete from block char (inclusive) to end of line ───────────────────
-- The macOS cursor sits at the RIGHT edge of the block char (position N+1).
-- We need to select [N … EOL] and cut.
-- Naive shift+left → shift+cmd+right has a "selection flip" bug:
--   shift+left creates a backward selection (active=N, anchor=N+1).
--   shift+cmd+right then drags the active end past the anchor → net [N+1, EOL].
-- Fix: use AX to reposition the cursor to N first, then shift+cmd+right.

-- ─── J: join next line onto current line with exactly one space ──────────────
-- ─── 0 / ^ helpers ───────────────────────────────────────────────────────────
-- Shared: scan backward from cursor to find the true start of the current line.
local function findLineStart(el, pos)
  if pos <= 1 then return 0 end
  local stop = math.max(0, pos - _VL_MAX_SCAN - 2)
  for i = pos - 2, stop, -1 do
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
    if not ch or ch == "\n" or ch == "\r" then return i + 1 end
  end
  return stop
end

-- 0: move block to the very first character of the line (column 0).
function viGoToBOL()
  -- Browser fallback: AXStringForRange doesn't work in Chrome/GDocs.
  -- cmd+left is the standard macOS "go to beginning of line" shortcut.
  if _AX_LINE_SKIP_APPS[_focusedBundleId] then
    hs.eventtap.keyStroke({"cmd"}, "left", 0)
    hs.timer.doAfter(0.05, function() normalizeViCursor(); showBlockCursor() end)
    return
  end
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) then return end
  local ls = findLineStart(el, sel.location)
  -- Right-edge model: cursor at ls+1 → block on char ls (first char of line) ✓
  el:setAttributeValue("AXSelectedTextRange", {location = ls + 1, length = 0})
  normalizeViCursor()
  showBlockCursor()
end

-- ^: move block to the first non-whitespace character on the line.
function viGoToFirstNonWS()
  -- Browser fallback: can't read chars via AX, approximate with cmd+left (BOL).
  if _AX_LINE_SKIP_APPS[_focusedBundleId] then
    hs.eventtap.keyStroke({"cmd"}, "left", 0)
    hs.timer.doAfter(0.05, function() normalizeViCursor(); showBlockCursor() end)
    return
  end
  local ls = findLineStart(el, sel.location)
  -- Scan forward past spaces/tabs
  local target = ls
  for i = ls, ls + 500 do
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
    if not ch or ch == "" or ch == "\n" or ch == "\r" then break end  -- empty/end of line
    if ch ~= " " and ch ~= "\t" then target = i; break end
    target = i + 1   -- all whitespace so far — stay at end if line is all spaces
  end
  -- Right-edge model: cursor at target+1 → block on char target ✓
  el:setAttributeValue("AXSelectedTextRange", {location = target + 1, length = 0})
  normalizeViCursor()
  showBlockCursor()
end

-- vim J removes the newline + any leading whitespace of the next line and
-- inserts a single space between the two pieces of content.
function viJoinLines()
  -- J: append next line onto current line, separated by one space.
  -- Works regardless of where the cursor is on the current line.
  -- Algorithm:
  --   1. Scan forward (AXStringForRange) from cursor to find the \n.
  --   2. Count how many leading spaces/tabs the next line has.
  --   3. Move cursor to the \n position via AX.
  --   4. Wait for VS Code to settle (async AX), then forwarddelete
  --      (1 \n + N leading spaces) and insert one space.
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) then return end

  local pos = sel.location   -- right edge of block char (N+1)

  -- ── Step 1: scan forward to find this line's \n ────────────────────────────
  local eolPos = nil
  for i = pos, pos + _VL_MAX_SCAN do
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
    if not ch or ch == "" then return end   -- last line — nothing to join
    if ch == "\n" or ch == "\r" then eolPos = i; break end
  end
  if not eolPos then return end

  -- ── Step 2: count \n + leading whitespace on next line ─────────────────────
  -- deleteCount = total chars to remove before inserting the space.
  local deleteCount = 1   -- the \n itself
  for i = eolPos + 1, eolPos + 200 do
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
    if not ch or (ch ~= " " and ch ~= "\t") then break end
    deleteCount = deleteCount + 1
  end

  -- ── Step 3: place cursor exactly at the \n via AX ──────────────────────────
  el:setAttributeValue("AXSelectedTextRange", {location = eolPos, length = 0})

  -- ── Step 4: wait for AX cursor move to settle, then fire key events ─────────
  -- event:post(fApp) bypasses Karabiner's normal-mode block entirely.
  local fApp = hs.application.frontmostApplication()
  if not fApp then return end

  hs.timer.doAfter(0.03, function()
    -- forwarddelete removes the char AT the cursor (not before it).
    -- Repeat deleteCount times: first deletes \n, then each leading space.
    for _ = 1, deleteCount do
      hs.eventtap.event.newKeyEvent({}, "forwarddelete", true) :post(fApp)
      hs.eventtap.event.newKeyEvent({}, "forwarddelete", false):post(fApp)
    end
    -- Insert the joining space.
    hs.eventtap.event.newKeyEvent({}, "space", true) :post(fApp)
    hs.eventtap.event.newKeyEvent({}, "space", false):post(fApp)

    -- Reposition block cursor on the joining space.
    hs.timer.doAfter(0.08, function()
      normalizeViCursor()
      showBlockCursor()
    end)
  end)
end

-- ─── b: move to first letter of previous/current word ───────────────────────
-- macOS option+left may stop at leading indentation spaces instead of the first
-- letter of the word.  After the jump, we scan forward past whitespace and place
-- the macOS cursor at pos+1 so the block sits on the first real char.
-- ─── Search: * / ? / n / N ───────────────────────────────────────────────────
-- _searchDirection remembers whether the last search was initiated with
-- / or * (forward) vs ? (backward). viSearchNext / viSearchPrev flip
-- cmd+g / cmd+shift+g accordingly so n/N behave like real Vim.
local _searchDirection = "forward"

-- ── viSearchWordUnderCursor (*) ──────────────────────────────────────────────
-- Reads the word under the block cursor via AX, opens the app's find bar
-- (cmd+f), replaces its content with that word, and closes the bar so the
-- document regains focus at the first match.  Sets _searchDirection="forward".
function viSearchWordUnderCursor()
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) then return end

  local N = sel.location - 1   -- block char index (right-edge model)
  if N < 0 then return end

  -- ── Shared: once we have a word string, open find and search for it ───────
  local function _doSearch(word)
    if not word or word == "" then return end
    vlog("viSearchWordUnderCursor: word=" .. word)
    _searchDirection = "forward"

    -- Drop out of normal mode so Karabiner lets our programmatic keystrokes
    -- through (otherwise the block-all rules would swallow them).
    setKaraVars({["vim-mode"] = 0})
    _inVimMode = false

    hs.eventtap.keyStroke({"cmd"}, "f", 200)
    hs.timer.doAfter(0.15, function()
      hs.eventtap.keyStroke({"cmd"}, "a", 100)   -- select all in search field
      hs.timer.doAfter(0.05, function()
        hs.eventtap.keyStrokes(word)              -- type the word
        hs.timer.doAfter(0.08, function()
          -- Re-enter normal mode BEFORE pressing escape so Karabiner's
          -- escape→normal rule (which requires vim-mode=0) does NOT fire.
          setKaraVars({["vim-mode"] = 1})
          _inVimMode = true
          showModeBadge("  NORMAL  ", {red=0.75, green=0.1, blue=0.1, alpha=0.9})
          -- With vim-mode=1 escape is a plain passthrough (closes find bar only).
          hs.eventtap.keyStroke({}, "escape", 100)
          -- 150 ms headroom for the app to close the find bar and restore AX focus.
          hs.timer.doAfter(0.15, function()
            if not _inVimMode then return end
            vlog("viSearchWordUnderCursor: post-search normalize")
            pcall(normalizeViCursor)
            pcall(showBlockCursor)
          end)
        end)
      end)
    end)
  end

  -- ── Browser / canvas fallback (Chrome, Firefox, Edge) ────────────────────
  -- AXStringForRange returns nil for canvas renderers (Google Docs, etc.),
  -- so we can't scan char-by-char.  Instead: use option+left to jump to the
  -- word start, option+shift+right to select the whole word, then copy it.
  if _AX_LINE_SKIP_APPS[_focusedBundleId] then
    hs.eventtap.keyStroke({"alt"}, "left",         50)  -- go to word start
    hs.eventtap.keyStroke({"alt","shift"}, "right", 50)  -- select word
    hs.eventtap.keyStroke({"cmd"}, "c",            100)  -- copy
    hs.timer.doAfter(0.15, function()
      local word = hs.pasteboard.getContents() or ""
      word = word:gsub("^%s+",""):gsub("%s+$","")  -- trim whitespace
      _doSearch(word)
    end)
    return
  end

  -- ── AX path (native text apps, VS Code, terminals) ───────────────────────
  local function ctype(p)
    if p < 0 then return "none" end
    local c = el:parameterizedAttributeValue("AXStringForRange", {location=p, length=1})
    if not c or c == "" then return "none" end
    if c:match("[%w_]")       then return "letter" end
    if c:match("[ \t\n\r]")   then return "space"  end
    return "symbol"
  end

  local bt = ctype(N)
  if bt == "space" or bt == "none" then return end   -- no word under cursor

  -- Expand left to word start
  local wStart = N
  while wStart > 0 and ctype(wStart - 1) == bt do wStart = wStart - 1 end

  -- Expand right to word end (exclusive)
  local wEnd = N + 1
  while ctype(wEnd) == bt do wEnd = wEnd + 1 end

  local word = el:parameterizedAttributeValue("AXStringForRange",
                 {location = wStart, length = wEnd - wStart})
  _doSearch(word)
end

-- ── viOpenSearchBackward (?) ─────────────────────────────────────────────────
-- Opens the app's find bar and records that the last search direction is
-- backward.  After the bar opens the user types their term; pressing Escape
-- re-enters normal mode (Karabiner escape→normal fires while vim-mode=0).
function viOpenSearchBackward()
  vlog("viOpenSearchBackward")
  _searchDirection = "backward"
  setKaraVars({["vim-mode"] = 0})
  _inVimMode = false
  hs.eventtap.keyStroke({"cmd"}, "f", 200)
end

-- ── viSearchNext (n) ─────────────────────────────────────────────────────────
-- Jump to the next match, respecting the direction of the last search.
-- After / or *: n → cmd+g (forward),       N → cmd+shift+g (backward)
-- After ?:      n → cmd+shift+g (backward), N → cmd+g (forward)
function viSearchNext()
  vlog("viSearchNext dir=" .. _searchDirection)
  if _searchDirection == "backward" then
    hs.eventtap.keyStroke({"cmd", "shift"}, "g", 200)
  else
    hs.eventtap.keyStroke({"cmd"}, "g", 200)
  end
  -- cmd+g selects the found match; normalize collapses it and puts the block
  -- on the first char of the match.
  hs.timer.doAfter(0.1, function()
    if not _inVimMode then return end
    pcall(normalizeViCursor)
    pcall(showBlockCursor)
  end)
end

-- ── viSearchPrev (N) ─────────────────────────────────────────────────────────
function viSearchPrev()
  vlog("viSearchPrev dir=" .. _searchDirection)
  if _searchDirection == "backward" then
    hs.eventtap.keyStroke({"cmd"}, "g", 200)
  else
    hs.eventtap.keyStroke({"cmd", "shift"}, "g", 200)
  end
  hs.timer.doAfter(0.1, function()
    if not _inVimMode then return end
    pcall(normalizeViCursor)
    pcall(showBlockCursor)
  end)
end

function viWordBack()
  -- Pure-AX vim `b` with TWO word classes (matching real vim small-word motion):
  --   "letter"  = [%w_]  (alphanumeric + underscore)
  --   "symbol"  = any non-blank that isn't a letter (=, (, ), !, *, …)
  --   "space"   = whitespace separator (never a word destination)
  --
  -- Rules (same as vim):
  --   · In middle of a word  → go to START of current word
  --   · At start of a word   → skip whitespace backward, go to START of previous word
  -- Both letter-runs AND symbol-runs count as words.

  -- Browser fallback: AXStringForRange unavailable — use opt+left (word-back).
  -- After opt+left, check how far the cursor moved:
  --   · Moved > 1: landed at start of multi-char word → nudge right so block
  --     sits on the first letter (left-edge → right-edge alignment).
  --   · Moved = 1: macOS stopped at a single-char "word" (e.g. `(` before `s`
  --     in `list(s)`); block is already on the correct previous char — no nudge.
  if _AX_LINE_SKIP_APPS[_focusedBundleId] then
    local bSys = hs.axuielement.systemWideElement()
    local bEl  = bSys and bSys:attributeValue("AXFocusedUIElement")
    local preSel = bEl  and bEl:attributeValue("AXSelectedTextRange")
    local prePo  = preSel and preSel.location
    hs.eventtap.keyStroke({"alt"}, "left", 0)
    hs.timer.doAfter(0.05, function()
      local postSel = bEl and bEl:attributeValue("AXSelectedTextRange")
      local postPo  = postSel and postSel.location
      if prePo and postPo and (prePo - postPo) > 1 then
        hs.eventtap.keyStroke({}, "right", 0)  -- align: left-edge → right-edge
      end
      hs.timer.doAfter(0.03, function() normalizeViCursor(); showBlockCursor() end)
    end)
    return
  end

  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")

  if el and sel then
    local N = sel.location - 1   -- right-edge model: block char is BEFORE cursor

    local function ctype(p)      -- "letter" | "symbol" | "space" | "none"
      if p < 0 then return "none" end
      local c = el:parameterizedAttributeValue("AXStringForRange", {location=p, length=1})
      if not c or c == "" then return "none" end
      if c:match("[%w_]")                      then return "letter" end
      if c:match("[ \t\n\r]")                  then return "space"  end
      return "symbol"
    end

    local bt = ctype(N)                    -- block char type
    local pt = ctype(N - 1)               -- previous char type

    -- Block is at word-start when the char before it is a different class.
    local atStart = (N == 0) or (pt ~= bt) or (bt == "space")

    local target
    if bt == "space" or bt == "none" then
      local p = N - 1
      while p >= 0 and ctype(p) == "space" do p = p - 1 end
      if p < 0 then return end
      local wt = ctype(p)
      while p > 0 and ctype(p-1) == wt do p = p - 1 end
      target = p
    elseif atStart then
      -- At start of word: jump to START of PREVIOUS word
      local p = N - 1
      while p >= 0 and ctype(p) == "space" do p = p - 1 end
      if p < 0 then return end
      local wt = ctype(p)
      while p > 0 and ctype(p-1) == wt do p = p - 1 end
      target = p
    else
      -- In middle of word: jump to START of current word
      local p = N
      while p > 0 and ctype(p-1) == bt do p = p - 1 end
      target = p
    end

    -- Right-edge model: cursor at target+1 → block on char target ✓
    local ok = el:setAttributeValue("AXSelectedTextRange",
                 {location = target + 1, length = 0})
    if ok then return end
  end

  -- Fallback (AX write unsupported – Chrome/Electron)
  hs.eventtap.keyStroke({"alt"}, "left", 200)
end

-- After dw / de the selection collapses to N.  In left-edge model the cursor
-- is already at N (block on char N).  normalizeViCursor handles the EOL case.
local function nudgeAfterWordDelete(startN)
  hs.timer.doAfter(0.05, function()
    -- cmd+x leaves cursor at startN (left-edge of the deleted span start).
    -- Right-edge model: block = cursor-1, so cursor at startN → block at startN-1 (WRONG).
    -- Move cursor to startN+1 → block on startN (the char now at the deletion point). ✓
    -- normalizeViCursor then retreats if startN is now past EOL (e.g. deleted to EOL).
    local sys2 = hs.axuielement.systemWideElement()
    local el2  = sys2 and sys2:attributeValue("AXFocusedUIElement")
    if el2 then
      pcall(el2.setAttributeValue, el2, "AXSelectedTextRange",
            {location = startN + 1, length = 0})
    end
    normalizeViCursor()
    showBlockCursor()
  end)
end

-- ─── de: delete to end of current word (no trailing whitespace) ──────────────
-- vim `de` = word chars only, spaces after the word are untouched.
function viDeleteEndWord()
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")

  if el and sel then
    local N = sel.location - 1   -- right-edge model: block char is BEFORE cursor

    local function ctype(p)
      local c = el:parameterizedAttributeValue("AXStringForRange", {location=p, length=1})
      if not c or c == "" then return "none" end
      if c:match("[%w_]")     then return "letter" end
      if c:match("[ \t\n\r]") then return "space"  end
      return "symbol"
    end

    local bt = ctype(N)
    local endPos = N
    if bt == "letter" or bt == "symbol" then
      -- eat only the current word class — stop before any whitespace or next class
      while ctype(endPos) == bt do endPos = endPos + 1 end
    else
      -- on whitespace: eat only whitespace
      while ctype(endPos) == "space" do endPos = endPos + 1 end
    end

    local ok = el:setAttributeValue("AXSelectedTextRange",
                 {location = N, length = endPos - N})
    if ok then
      hs.eventtap.keyStroke({"cmd"}, "x", 200)
      nudgeAfterWordDelete(N)
      return
    end
  end

  -- Fallback
  hs.eventtap.keyStroke({"shift","alt"}, "right", 200)
  hs.eventtap.keyStroke({"cmd"}, "x", 200)
  _skipNextRight = (_skipNextRight or 0) + 1
  hs.eventtap.keyStroke({}, "right", 200)
end

-- ─── dw: delete from block char to start of next word (vim-accurate) ────────
-- vim `dw` = word chars + trailing horizontal whitespace, stopping at next word.
-- Uses the same two-class system as viWordBack:
--   "letter"  [%w_]   "symbol"  non-blank non-letter   "space" / "none"
function viDeleteWord()
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")

  if el and sel then
    local N = sel.location - 1   -- right-edge model: block char is BEFORE cursor

    local function ctype(p)
      local c = el:parameterizedAttributeValue("AXStringForRange", {location=p, length=1})
      if not c or c == "" then return "none" end
      if c:match("[%w_]")     then return "letter" end
      if c:match("[ \t\n\r]") then return "space"  end
      return "symbol"
    end

    local bt = ctype(N)
    local endPos = N

    if bt == "letter" or bt == "symbol" then
      -- Step 1: eat all chars of the same word class
      while ctype(endPos) == bt do endPos = endPos + 1 end
      -- Step 2: eat trailing horizontal whitespace (NOT newlines — vim stops there)
      while true do
        local c = el:parameterizedAttributeValue("AXStringForRange",
                    {location = endPos, length = 1})
        if not c or (c ~= " " and c ~= "\t") then break end
        endPos = endPos + 1
      end
    else
      -- Block on whitespace: eat only the whitespace run (same as before)
      while ctype(endPos) == "space" do endPos = endPos + 1 end
    end

    local ok = el:setAttributeValue("AXSelectedTextRange",
                 {location = N, length = endPos - N})
    if ok then
      hs.eventtap.keyStroke({"cmd"}, "x", 200)
      nudgeAfterWordDelete(N)
      return
    end
  end

  -- Fallback (AX unavailable – Chrome/Electron)
  hs.eventtap.keyStroke({"shift","alt"}, "right", 200)
  hs.eventtap.keyStroke({"cmd"}, "x", 200)
  hs.timer.doAfter(0.05, function() normalizeViCursor(); showBlockCursor() end)
end

function viDeleteToEOL()
  -- D: delete from block char (N inclusive) to EOL.
  -- Right-edge model: cursor is at N+1.  Move cursor to N via AX first,
  -- then shift+cmd+right selects [N, EOL] and cut removes it.
  local sys  = hs.axuielement.systemWideElement()
  local el   = sys and sys:attributeValue("AXFocusedUIElement")
  local sel  = el  and el:attributeValue("AXSelectedTextRange")
  local fApp = hs.application.frontmostApplication()
  vlog("viDeleteToEOL: app=" .. (fApp and fApp:name() or "?") .. " sel=" .. (sel and ("loc="..sel.location) or "nil"))
  if not fApp then return end
  if el and sel and sel.location > 0 then
    el:setAttributeValue("AXSelectedTextRange", {location = sel.location - 1, length = 0})
  end
  hs.eventtap.keyStroke({"shift","cmd"}, "right", 200)
  hs.eventtap.keyStroke({"cmd"}, "x", 200)
end

-- ─── dd: delete line, handling last-line edge case ───────────────────────────
-- ── viVisualYank ─────────────────────────────────────────────────────────────
-- y in visual mode: copy the selected text, then place cursor exactly back at
-- the position where v was pressed (selection start) in normal-mode semantics.
-- Replaces the old cmd+c + left_arrow approach, which landed one char too early:
--   getCaretBounds uses pos-1, so left_arrow → pos=N gave charIdx=N-1 (wrong).
function viVisualYank()
  -- Browser fallback: AXStringForRange unavailable — just cmd+c the live selection.
  if _AX_LINE_SKIP_APPS[_focusedBundleId] then
    hs.eventtap.keyStroke({"cmd"}, "c", 0)
    hs.timer.doAfter(0.05, function()
      -- Append \n when in visual-line mode so viPaste() treats it as linewise.
      if _visualLineMode then
        local txt = hs.pasteboard.getContents() or ""
        if txt:sub(-1) ~= "\n" then hs.pasteboard.setContents(txt .. "\n") end
      end
      viEnterNormal()
    end)
    return
  end

  local startPos = sel.location            -- left edge of visual selection
  local len      = sel.length

  -- Copy the selected text via AX (no cmd+c key event needed)
  if len > 0 then
    local txt = el:parameterizedAttributeValue("AXStringForRange",
                  {location=startPos, length=len}) or ""
    -- Visual LINE mode: always end with \n so viPaste() treats it as linewise.
    if _visualLineMode and txt:sub(-1) ~= "\n" then txt = txt .. "\n" end
    hs.pasteboard.setContents(txt)
  end

  -- Right-edge model: cursor at startPos+1 → block on char startPos ✓
  el:setAttributeValue("AXSelectedTextRange", {location=startPos+1, length=0})

  _visualLineMode = false
  vlClearState()
  viEnterNormal()
  hs.timer.doAfter(0.03, function()
    pcall(showBlockCursor)
  end)
end

-- ── viVisual{Upper,Lower,ToggleCase} ─────────────────────────────────────────
-- U / u / ~ in visual mode: transform case of the selection, then return to
-- normal mode with the block cursor on the first character of the changed text.
--
-- We save and restore the clipboard so the user's copy buffer is unaffected.
local function viVisualCaseChange(transform)
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) or sel.length == 0 then
    vlog("viVisualCaseChange: no selection, bailing"); viEnterNormal(); return
  end

  local startPos = sel.location
  local selLen   = sel.length
  vlog("viVisualCaseChange: sel loc=" .. startPos .. " len=" .. selLen)

  -- ── Read selected text ────────────────────────────────────────────────────
  -- Primary: AXStringForRange (fast, no clipboard side-effect).
  -- Fallback: cmd+c into clipboard (works in every app including browsers).
  local savedClip = hs.pasteboard.getContents()

  local txt = el:parameterizedAttributeValue("AXStringForRange",
                {location = startPos, length = selLen})
  vlog("viVisualCaseChange: AXStringForRange='" .. tostring(txt) .. "'")

  local usedCmdC = false
  if not txt or txt == "" then
    -- AX read failed — use clipboard copy as fallback.
    vlog("viVisualCaseChange: AX read failed, falling back to cmd+c")
    hs.pasteboard.setContents("")
    hs.eventtap.keyStroke({"cmd"}, "c", 0)
    hs.timer.doAfter(0.06, function()
      txt = hs.pasteboard.getContents() or ""
      vlog("viVisualCaseChange: clipboard fallback got='" .. txt .. "'")
      if txt == "" then
        hs.pasteboard.setContents(savedClip)
        viEnterNormal(); return
      end
      local transformed = transform(txt)
      hs.pasteboard.setContents(transformed)
      hs.eventtap.keyStroke({"cmd"}, "v", 0)
      hs.timer.doAfter(0.06, function()
        local el2 = sys:attributeValue("AXFocusedUIElement")
        if el2 then
          pcall(el2.setAttributeValue, el2, "AXSelectedTextRange",
                {location = startPos + 1, length = 0})
        end
        hs.pasteboard.setContents(savedClip)
        _inVimMode = true; _visualLineMode = false; vlClearState()
        setKaraVars({["vim-mode"]=1, ["visual-mode"]=0})
        showModeBadge("  NORMAL  ", {red=0.75, green=0.1, blue=0.1, alpha=0.9})
        pcall(normalizeViCursor); pcall(showBlockCursor)
      end)
    end)
    return  -- the rest runs inside the timer above
  end

  -- ── AX read succeeded — transform and paste ───────────────────────────────
  local transformed = transform(txt)
  hs.pasteboard.setContents(transformed)
  hs.eventtap.keyStroke({"cmd"}, "v", 0)  -- paste replaces selection in-place

  -- After paste cursor lands at startPos + selLen (end of pasted text).
  -- In right-edge model, block on startPos requires cursor at startPos+1.
  hs.timer.doAfter(0.06, function()
    local el2 = sys:attributeValue("AXFocusedUIElement")
    if el2 then
      pcall(el2.setAttributeValue, el2, "AXSelectedTextRange",
            {location = startPos + 1, length = 0})
    end
    hs.pasteboard.setContents(savedClip)   -- restore clipboard
    _inVimMode = true
    _visualLineMode = false
    vlClearState()
    setKaraVars({["vim-mode"] = 1, ["visual-mode"] = 0})
    showModeBadge("  NORMAL  ", {red=0.75, green=0.1, blue=0.1, alpha=0.9})
    pcall(normalizeViCursor)
    pcall(showBlockCursor)
  end)
end

function viVisualUpper()
  viVisualCaseChange(function(s) return s:upper() end)
end

function viVisualLower()
  viVisualCaseChange(function(s) return s:lower() end)
end

function viVisualToggleCase()
  viVisualCaseChange(function(s)
    return (s:gsub(".", function(c)
      if     c:match("%u") then return c:lower()
      elseif c:match("%l") then return c:upper()
      else                      return c
      end
    end))
  end)
end

-- ── viToggleCaseChar ──────────────────────────────────────────────────────────
-- ~ in normal mode: toggle case of the character under the block cursor, then
-- advance the cursor one position (standard Vim behaviour).
function viToggleCaseChar()
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) then return end

  local pos = sel.location          -- AX cursor (right-edge of block char)
  local blockPos = pos - 1          -- the block char index
  if blockPos < 0 then return end

  local ch = el:parameterizedAttributeValue("AXStringForRange",
               {location = blockPos, length = 1})
  if not ch or ch == "" then return end

  -- Toggle case.
  local toggled
  if     ch:match("%u") then toggled = ch:lower()
  elseif ch:match("%l") then toggled = ch:upper()
  else                       return            -- not a letter — nothing to do
  end

  -- Select exactly the block char and replace it.
  el:setAttributeValue("AXSelectedTextRange", {location = blockPos, length = 1})
  local savedClip = hs.pasteboard.getContents()
  hs.pasteboard.setContents(toggled)
  hs.eventtap.keyStroke({"cmd"}, "v", 0)  -- replaces the 1-char selection

  -- After paste cursor is at blockPos+1 (right after the replaced char).
  -- For ~ the cursor advances one position: new block = blockPos+1 = old pos.
  -- Right-edge: cursor at pos+1 → block on pos.
  hs.timer.doAfter(0.04, function()
    local el2 = sys:attributeValue("AXFocusedUIElement")
    if el2 then
      -- Advance cursor: block should now sit on what was pos (blockPos+1).
      pcall(el2.setAttributeValue, el2, "AXSelectedTextRange",
            {location = pos + 1, length = 0})
    end
    hs.pasteboard.setContents(savedClip)
    pcall(normalizeViCursor)
    pcall(showBlockCursor)
  end)
end
-- ctrl+a / ctrl+x: increment / decrement the first number at or after the cursor.
-- Supports decimal (including negative) and hex (0x / 0X, case + zero-padding preserved).
-- Mirrors Vim: cursor lands on the LAST digit of the new number after the change.
local function viChangeNumber(delta)
  -- AXStringForRange / AXLineForIndex unreliable in browsers — skip silently.
  if _AX_LINE_SKIP_APPS[_focusedBundleId] then return end

  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) then return end

  local N = sel.location  -- AX cursor (right-edge; block char = N-1)

  -- ── 1. Resolve current line range ─────────────────────────────────────────
  local lineIdx  = el:parameterizedAttributeValue("AXLineForIndex", N)
  local lineRange = lineIdx ~= nil and
                    el:parameterizedAttributeValue("AXRangeForLine", lineIdx)
  if not lineRange then return end

  local lineText = el:parameterizedAttributeValue("AXStringForRange", lineRange)
  if not lineText or lineText == "" then return end

  -- ── 2. Find first number at or after the block char within the line ────────
  -- Start scanning from the block-char position (N-1), clamped to line bounds.
  local blockInLine = math.max(0, (N - 1) - lineRange.location)
  local from = blockInLine + 1  -- Lua string indices are 1-based

  -- Hex: 0x... or 0X...  (always unsigned in Vim)
  local hexS, hexE, hexStr = lineText:find("(0[xX][0-9a-fA-F]+)", from)
  -- Decimal: optional leading minus (only when directly attached to digits)
  local decS, decE, decStr = lineText:find("(%-?%d+)", from)

  local numS, numE, numStr, isHex
  if hexS and (not decS or hexS <= decS) then
    numS, numE, numStr, isHex = hexS, hexE, hexStr, true
  elseif decS then
    numS, numE, numStr, isHex = decS, decE, decStr, false
  else
    return  -- no number found on this line at/after cursor
  end

  -- ── 3. Parse, apply delta, reformat ───────────────────────────────────────
  local newStr
  if isHex then
    local prefix     = numStr:sub(1, 2)          -- "0x" or "0X"
    local origDigits = numStr:sub(3)             -- original hex digits string
    local origLen    = #origDigits               -- digit count to preserve
    local value      = (tonumber(numStr) or 0) + delta
    if value < 0 then value = 0 end             -- clamp: no negative hex
    local hexResult  = string.format("%x", value)
    -- Preserve zero-padding (e.g. 0x0f → 0x10 keeps 2 digits)
    if #hexResult < origLen then
      hexResult = string.rep("0", origLen - #hexResult) .. hexResult
    end
    -- Preserve uppercase if original used uppercase hex letters
    if origDigits:match("[A-F]") then hexResult = hexResult:upper() end
    newStr = prefix .. hexResult
  else
    local value = (tonumber(numStr) or 0) + delta
    newStr = tostring(value)
  end

  -- ── 4. Replace the number span via AX ─────────────────────────────────────
  local absStart = lineRange.location + (numS - 1)  -- 0-indexed AX position
  local absLen   = numE - numS + 1
  el:setAttributeValue("AXSelectedTextRange", {location = absStart, length = absLen})
  el:setAttributeValue("AXSelectedText", newStr)
  -- Cursor after last digit → block on last digit (Vim behaviour)
  el:setAttributeValue("AXSelectedTextRange",
    {location = absStart + #newStr, length = 0})
  hs.timer.doAfter(0.03, function() normalizeViCursor(); showBlockCursor() end)
end

function viIncrementNumber() viChangeNumber( 1) end
function viDecrementNumber() viChangeNumber(-1) end

-- yy: copy current line text into clipboard WITHOUT moving the cursor at all.
function viYankLine()
  -- Browser fallback: can't read chars via AX.
  -- Select line with keyboard, copy, append \n for linewise paste, then deselect.
  if _AX_LINE_SKIP_APPS[_focusedBundleId] then
    hs.eventtap.keyStroke({"cmd"}, "left", 0)           -- go to BOL
    hs.eventtap.keyStroke({"cmd","shift"}, "right", 0)  -- select to EOL
    hs.eventtap.keyStroke({"cmd"}, "c", 0)              -- copy
    hs.timer.doAfter(0.06, function()
      local txt = hs.pasteboard.getContents() or ""
      if txt:sub(-1) ~= "\n" then hs.pasteboard.setContents(txt .. "\n") end
      hs.eventtap.keyStroke({"cmd"}, "left", 0)         -- collapse → BOL
    end)
    return
  end

  local pos = sel.location   -- current caret position (right edge of block char)

  -- ── Find true line start (scan back to \n or BOD) ─────────────────────────
  local lineStart = 0
  if pos > 0 then
    local stop = math.max(0, pos - _VL_MAX_SCAN - 1)
    for i = pos - 1, stop, -1 do
      local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
      if not ch or ch == "\n" or ch == "\r" then lineStart = i + 1; break end
    end
  end

  -- ── Find line end (scan forward to \n or EOD) ─────────────────────────────
  local lineEnd = lineStart
  for i = lineStart, lineStart + _VL_MAX_SCAN do
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
    if not ch or ch == "" or ch == "\n" or ch == "\r" then lineEnd = i; break end
    lineEnd = i + 1
  end

  -- ── Copy text WITH trailing \n into clipboard — cursor stays put ──────────
  -- Trailing \n signals viPaste() to use linewise behaviour.
  local len = lineEnd - lineStart
  if len > 0 then
    local lineText = el:parameterizedAttributeValue("AXStringForRange",
      {location=lineStart, length=len})
    if lineText then hs.pasteboard.setContents(lineText .. "\n") end
  end
  -- Cursor stays at its original position — no key events posted
end

-- ── viDeleteToEOF / viDeleteToBOF ────────────────────────────────────────────
-- dG: delete from start of current line to end of file (inclusive).
-- dgg: delete from beginning of file to end of current line (inclusive).
-- Both store deleted text (with trailing \n) in clipboard for linewise p/P.
function viDeleteToEOF()
  -- dG: delete from start of current line to end of file.
  -- Strategy: AX to find lineStart, AX cursor to lineStart, then
  -- shift+cmd+down to select to EOF (one key event, no char-by-char scan),
  -- read selection via AX for clipboard, then cmd+x to cut.
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) then return end

  local pos = sel.location
  local fApp = hs.application.frontmostApplication()

  -- Scan backward to find line start (at most one line length — fast)
  local lineStart = 0
  for i = pos - 1, math.max(pos - _VL_MAX_SCAN, -1), -1 do
    if i < 0 then break end
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
    if not ch or ch == "\n" or ch == "\r" then lineStart = i + 1; break end
  end

  -- Move cursor to lineStart via AX, then extend selection to EOF
  el:setAttributeValue("AXSelectedTextRange", {location=lineStart, length=0})
  hs.eventtap.event.newKeyEvent({"cmd","shift"}, "down", true) :post(fApp)
  hs.eventtap.event.newKeyEvent({"cmd","shift"}, "down", false):post(fApp)

  -- After the key event settles, read the selection for clipboard then cut
  hs.timer.doAfter(0.1, function()
    local el2 = hs.axuielement.systemWideElement():attributeValue("AXFocusedUIElement")
    if el2 then
      local s2 = el2:attributeValue("AXSelectedTextRange")
      if s2 and s2.length > 0 then
        local txt = el2:parameterizedAttributeValue("AXStringForRange",
          {location=s2.location, length=s2.length}) or ""
        if txt:sub(-1) ~= "\n" then txt = txt .. "\n" end
        hs.pasteboard.setContents(txt)
      end
    end
    hs.eventtap.event.newKeyEvent({"cmd"}, "x", true) :post(fApp)
    hs.eventtap.event.newKeyEvent({"cmd"}, "x", false):post(fApp)
    hs.timer.doAfter(0.05, function() normalizeViCursor(); showBlockCursor() end)
  end)
end

function viDeleteToBOF()
  -- dgg: delete from beginning of file to end of current line.
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) then return end

  local pos = sel.location
  local fApp = hs.application.frontmostApplication()

  -- Scan forward to find line end including \n
  local lineEnd = pos
  for i = pos, pos + _VL_MAX_SCAN do
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
    if not ch or ch == "" then lineEnd = i; break end
    if ch == "\n" or ch == "\r" then lineEnd = i + 1; break end
    lineEnd = i + 1
  end

  -- Move cursor to lineEnd, then extend selection to BOF
  el:setAttributeValue("AXSelectedTextRange", {location=lineEnd, length=0})
  hs.eventtap.event.newKeyEvent({"cmd","shift"}, "up", true) :post(fApp)
  hs.eventtap.event.newKeyEvent({"cmd","shift"}, "up", false):post(fApp)

  hs.timer.doAfter(0.1, function()
    local el2 = hs.axuielement.systemWideElement():attributeValue("AXFocusedUIElement")
    if el2 then
      local s2 = el2:attributeValue("AXSelectedTextRange")
      if s2 and s2.length > 0 then
        local txt = el2:parameterizedAttributeValue("AXStringForRange",
          {location=s2.location, length=s2.length}) or ""
        if txt:sub(-1) ~= "\n" then txt = txt .. "\n" end
        hs.pasteboard.setContents(txt)
      end
    end
    hs.eventtap.event.newKeyEvent({"cmd"}, "x", true) :post(fApp)
    hs.eventtap.event.newKeyEvent({"cmd"}, "x", false):post(fApp)
    hs.timer.doAfter(0.05, function() normalizeViCursor(); showBlockCursor() end)
  end)
end

function viDeleteLine()
  -- dd: delete current line (including its \n), put line text in clipboard.
  -- Uses AX char scans for exact boundaries — never relies on cmd+left
  -- (which does "smart home" in VS Code and skips leading whitespace).
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) then return end

  local pos = sel.location   -- right edge of block char (N+1)

  -- ── Step 1: find true line start — scan backward to \n or BOD ─────────────
  local lineStart = 0
  if pos > 0 then
    local stop = math.max(0, pos - _VL_MAX_SCAN - 1)
    for i = pos - 1, stop, -1 do
      local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
      if not ch or ch == "\n" or ch == "\r" then
        lineStart = i + 1; break
      end
    end
  end

  -- ── Step 2: find \n at end of line (or end of doc if last line) ───────────
  local eolPos = nil     -- position of the \n  (nil = last line, no trailing \n)
  local eodPos = pos     -- fallback end-of-doc marker
  for i = lineStart, lineStart + _VL_MAX_SCAN do
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
    if not ch or ch == "" then eodPos = i; break end
    if ch == "\n" or ch == "\r" then eolPos = i; break end
    eodPos = i + 1
  end

  -- ── Step 3: put line text WITH trailing \n into clipboard ────────────────
  -- Trailing \n is the signal viPaste() uses to decide "linewise" vs "inline".
  local contentEnd = eolPos or eodPos
  if contentEnd > lineStart then
    local lineText = el:parameterizedAttributeValue("AXStringForRange",
      {location = lineStart, length = contentEnd - lineStart})
    if lineText then hs.pasteboard.setContents(lineText .. "\n") end
  end

  -- ── Step 4: select the range to delete and remove it ─────────────────────
  -- Non-last line: delete [lineStart, eolPos+1)  — content + its trailing \n
  -- Last line:     delete [lineStart-1, eodPos)  — preceding \n + content
  local deleteFrom, deleteTo
  if eolPos then
    deleteFrom = lineStart
    deleteTo   = eolPos + 1          -- include the \n
  else
    -- Last line — absorb the preceding \n so no orphan blank line remains
    deleteFrom = math.max(0, lineStart - 1)
    deleteTo   = eodPos
  end

  local deleteLen = deleteTo - deleteFrom
  if deleteLen <= 0 then return end

  el:setAttributeValue("AXSelectedTextRange",
    {location = deleteFrom, length = deleteLen})

  -- Post forwarddelete directly to the app (bypasses Karabiner's normal-mode block)
  local fApp = hs.application.frontmostApplication()
  if fApp then
    hs.eventtap.event.newKeyEvent({}, "forwarddelete", true) :post(fApp)
    hs.eventtap.event.newKeyEvent({}, "forwarddelete", false):post(fApp)
  end

  hs.timer.doAfter(0.08, function()
    normalizeViCursor()
    showBlockCursor()
  end)
end

-- ── viPaste / viPasteBefore ───────────────────────────────────────────────────
-- p / P: inspect clipboard at paste-time to decide linewise vs inline.
-- Linewise detection: clipboard ends with "\n" (set by dd / yy / viYankLine).
-- No Karabiner yank-type variable needed — works for unlimited repeated p's.

local function _axLineEnd(el, pos)
  local e = pos
  for i = pos, pos + _VL_MAX_SCAN do
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
    if not ch or ch == "" or ch == "\n" or ch == "\r" then e = i; break end
    e = i + 1
  end
  return e
end

local function _axLineStart(el, pos)
  local s = 0
  if pos > 0 then
    local stop = math.max(0, pos - _VL_MAX_SCAN - 1)
    for i = pos - 1, stop, -1 do
      local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
      if not ch or ch == "\n" or ch == "\r" then s = i + 1; break end
    end
  end
  return s
end

local function _pasteKey(fApp)
  hs.eventtap.event.newKeyEvent({"cmd"}, "v", true) :post(fApp)
  hs.eventtap.event.newKeyEvent({"cmd"}, "v", false):post(fApp)
end

function viPaste()
  local raw = hs.pasteboard.getContents() or ""
  local fApp = hs.application.frontmostApplication()

  if raw:sub(-1) == "\n" then
    -- ── LINEWISE: paste line below current line ──────────────────────────────
    local lineText = raw:sub(1, -2)   -- strip trailing \n
    local sys = hs.axuielement.systemWideElement()
    local el  = sys and sys:attributeValue("AXFocusedUIElement")
    local sel = el  and el:attributeValue("AXSelectedTextRange")
    if not (el and sel) then
      -- Fallback
      hs.eventtap.keyStroke({"cmd"}, "right")
      hs.eventtap.keyStroke({}, "return")
      _pasteKey(fApp); return
    end
    local lineEnd = _axLineEnd(el, sel.location)
    el:setAttributeValue("AXSelectedTextRange", {location=lineEnd, length=0})
    -- Paste "\n"+text — no Return keypress, avoids auto-indent
    hs.pasteboard.setContents("\n" .. lineText)
    _pasteKey(fApp)
    hs.timer.doAfter(0.08, function()
      hs.pasteboard.setContents(lineText .. "\n")  -- restore with \n for next p
      -- Move cursor to first char of pasted line (vim 'p' linewise behavior).
      -- After pasting "\n"+lineText at lineEnd, the pasted line starts at lineEnd+1.
      local el2 = hs.axuielement.systemWideElement():attributeValue("AXFocusedUIElement")
      if el2 then
        el2:setAttributeValue("AXSelectedTextRange", {location = lineEnd + 1, length = 0})
      end
      normalizeViCursor(); showBlockCursor()
    end)
  else
    -- ── INLINE: paste after cursor (current macOS insertion point) ───────────
    _pasteKey(fApp)
    hs.timer.doAfter(0.03, function() normalizeViCursor(); showBlockCursor() end)
  end
end

function viPasteBefore()
  local raw = hs.pasteboard.getContents() or ""
  local fApp = hs.application.frontmostApplication()

  if raw:sub(-1) == "\n" then
    -- ── LINEWISE: paste line ABOVE current line ──────────────────────────────
    local lineText = raw:sub(1, -2)
    local sys = hs.axuielement.systemWideElement()
    local el  = sys and sys:attributeValue("AXFocusedUIElement")
    local sel = el  and el:attributeValue("AXSelectedTextRange")
    if not (el and sel) then
      hs.eventtap.keyStroke({"cmd"}, "left")
      hs.eventtap.keyStroke({}, "return")
      hs.eventtap.keyStroke({}, "up")
      _pasteKey(fApp); return
    end
    local lineStart = _axLineStart(el, sel.location)
    -- Insert lineText+\n at the beginning of current line
    el:setAttributeValue("AXSelectedTextRange", {location=lineStart, length=0})
    hs.pasteboard.setContents(lineText .. "\n")
    _pasteKey(fApp)
    hs.timer.doAfter(0.08, function()
      hs.pasteboard.setContents(lineText .. "\n")   -- restore with \n for next P
      -- Right-edge: cursor at lineStart+1 → block on first char of pasted line ✓
      local el2 = hs.axuielement.systemWideElement():attributeValue("AXFocusedUIElement")
      if el2 then
        el2:setAttributeValue("AXSelectedTextRange", {location=lineStart+1, length=0})
      end
      normalizeViCursor(); showBlockCursor()
    end)
  else
    -- ── INLINE: paste BEFORE block char (P) ──────────────────────────────────
    -- Right-edge model: cursor is at N+1 (right edge of block char N).
    -- Move cursor to N first so the paste inserts before the block char.
    local sys2 = hs.axuielement.systemWideElement()
    local el2  = sys2 and sys2:attributeValue("AXFocusedUIElement")
    local sel2 = el2  and el2:attributeValue("AXSelectedTextRange")
    if el2 and sel2 and sel2.location > 0 then
      el2:setAttributeValue("AXSelectedTextRange", {location = sel2.location - 1, length = 0})
    end
    _pasteKey(fApp)
    hs.timer.doAfter(0.03, function() normalizeViCursor(); showBlockCursor() end)
  end
end

hideBlockCursor = function()
  if _blockCursorTimer then _blockCursorTimer:stop(); _blockCursorTimer = nil end
  if _blockCursor then _blockCursor:hide(); _blockCursor:delete(); _blockCursor = nil end
  _usingFallback = false
end

-- ─── Visual LINE mode k/j: move cursor line up/down ──────────────────────────
-- Karabiner maps k→shift+up and j→shift+down for ALL visual mode.
-- In visual CHAR mode that column-based move is fine.
-- In visual LINE mode we intercept shift+up/down and move the CURSOR LINE while
-- keeping the ANCHOR LINE fixed, exactly like vim.
--
-- j j k k from anchor line N:
--   j → cursor=N+1  sel=N…N+1
--   j → cursor=N+2  sel=N…N+2
--   k → cursor=N+1  sel=N…N+1
--   k → cursor=N    sel=N        ← back to single line ✓
_visualLineKJTap = hs.eventtap.new({hs.eventtap.event.types.keyDown}, function(e)
  if not _visualLineMode then return false end

  local code    = e:getKeyCode()
  local upKey   = hs.keycodes.map["up"]
  local downKey = hs.keycodes.map["down"]
  if code ~= upKey and code ~= downKey then return false end

  local f = e:getFlags()
  -- Only intercept plain shift+up/down (Karabiner's k/j in visual mode).
  if not f.shift or f.cmd or f.alt or f.ctrl then return false end

  -- Browser apps: AXStringForRange unavailable — anchor state can't be built.
  -- For whole-line selection, inject shift+down/up to move the cursor one line,
  -- then shift+cmd+right to snap the selection end to EOL of that line.
  -- _vlBrowserSkipKeys lets the re-injected shift+up/down bypass this tap without
  -- recursing (it counts down on each bypass).
  if _AX_LINE_SKIP_APPS[_focusedBundleId] then
    if _vlBrowserSkipKeys > 0 then
      _vlBrowserSkipKeys = _vlBrowserSkipKeys - 1
      return false   -- let the re-injected shift+up/down reach the app
    end
    -- Consume the original event; inject whole-line extend/retract sequence.
    _vlBrowserSkipKeys = 1   -- allow the one re-injected up/down through
    if code == downKey then
      hs.eventtap.keyStroke({"shift"}, "down", 0)       -- extend cursor one line
      hs.eventtap.keyStroke({"shift","cmd"}, "right", 0) -- snap to EOL of that line
    else
      hs.eventtap.keyStroke({"shift"}, "up", 0)          -- retract cursor one line
      hs.eventtap.keyStroke({"shift","cmd"}, "right", 0) -- snap to EOL of that line
    end
    return true
  end

  vlog(string.format("_visualLineKJTap: dir=%s anchorStart=%s anchorEnd=%s cursorStart=%s cursorEnd=%s",
       (code == downKey) and "j" or "k",
       tostring(_vl_anchorLineStart), tostring(_vl_anchorLineEnd),
       tostring(_vl_cursorLineStart), tostring(_vl_cursorLineEnd)))

  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  if not el then return false end

  -- Lazy-init: viEnterVisualLine may have failed silently (AX not settled at
  -- the moment hyper+l fired).  Rebuild anchor state from the current cursor.
  if _vl_anchorLineStart == nil then
    local sel = el:attributeValue("AXSelectedTextRange")
    if not sel then return false end
    local blockChar = (sel.location > 0) and (sel.location - 1) or 0
    local lineStart = vlLineStart(el, blockChar)
    local lineEnd   = vlLineEnd(el, blockChar)
    _vl_anchorLineStart = lineStart; _vl_anchorLineEnd = lineEnd
    _vl_cursorLineStart = lineStart; _vl_cursorLineEnd = lineEnd
    _vlLineCount = 1
    vlog(string.format("_visualLineKJTap lazy-init: lineStart=%d lineEnd=%d", lineStart, lineEnd))
    -- In AX path: select anchor line now. In kb-fallback path: skip — the j/k
    -- handler will inject the full selection in one pass (avoids double-injection).
    if not _vlKbFallback then
      vlApplySelection(el)
    end
  end

  if code == upKey then
    -- k: move cursor line UP by one.
    if _vl_cursorLineStart == 0 then return true end  -- already at top of doc
    -- The char at _vl_cursorLineStart - 1 is the \n ending the previous line.
    local prevLineEnd   = _vl_cursorLineStart - 1        -- \n of previous line
    local prevLineStart = vlLineStart(el, prevLineEnd)   -- BOL of previous line
    _vl_cursorLineStart = prevLineStart
    _vl_cursorLineEnd   = prevLineEnd   -- the \n IS the "end" in our model
    -- _vlLineCount: going UP when cursor was at anchor → count grows; when cursor
    -- was already below anchor → count shrinks back toward 1.
    if _vl_cursorLineStart < _vl_anchorLineStart then
      _vlLineCount = _vlLineCount + 1  -- expanded above anchor
    elseif _vlLineCount > 1 then
      _vlLineCount = _vlLineCount - 1  -- contracted (was below or at anchor)
    end
    vlog(string.format("_visualLineKJTap k: prevLineStart=%d prevLineEnd=%d lines=%d", prevLineStart, prevLineEnd, _vlLineCount))
    vlApplySelection(el)

  else
    -- j: move cursor line DOWN by one.
    -- _vl_cursorLineEnd is the \n (or EOD) at end of cursor line.
    local nlChar = el:parameterizedAttributeValue("AXStringForRange",
                     {location = _vl_cursorLineEnd, length = 1})
    vlog(string.format("_visualLineKJTap j: cursorEnd=%d nlChar=%s", _vl_cursorLineEnd, tostring(nlChar)))
    if not nlChar or nlChar == "" then return true end  -- cursor at EOF
    -- Step past the \n to get to next line.
    local nextStart = _vl_cursorLineEnd + 1
    local nextEnd   = vlLineEnd(el, nextStart)
    _vl_cursorLineStart = nextStart
    _vl_cursorLineEnd   = nextEnd
    -- _vlLineCount: going DOWN when cursor was at or below anchor → count grows;
    -- when cursor was above anchor and moves back → count shrinks.
    if _vl_cursorLineStart > _vl_anchorLineStart then
      -- cursor is now at or below anchor's next line
      if _vl_cursorLineStart > _vl_anchorLineStart then
        _vlLineCount = _vlLineCount + 1
      end
    elseif _vlLineCount > 1 then
      _vlLineCount = _vlLineCount - 1
    end
    vlog(string.format("_visualLineKJTap j: nextStart=%d nextEnd=%d lines=%d", nextStart, nextEnd, _vlLineCount))
    vlApplySelection(el)
  end

  return true   -- consume: don't let shift+up/down reach the app
end)
_visualLineKJTap:start()


-- ─── EOL Guard: block right_arrow (l) from crossing line boundaries ──────────
-- In vim, `l` never moves to the next line. We intercept right_arrow in normal
-- mode and swallow it when the next char is on a different visual row.
-- IMPORTANT: must be stored in a variable — anonymous eventtaps get GC'd.
_eolGuard = hs.eventtap.new({hs.eventtap.event.types.keyDown}, function(e)
  if not _inVimMode then return false end

  local code = e:getKeyCode()
  local isRight = (code == hs.keycodes.map["right"])
  local isLeft  = (code == hs.keycodes.map["left"])
  if not isRight and not isLeft then return false end

  -- Only guard bare arrow keys — let shift/cmd/alt combos pass through
  -- (selection, word-jump, D's shift+left, etc. must not be swallowed)
  local f = e:getFlags()
  if f["shift"] or f["cmd"] or f["alt"] or f["ctrl"] then return false end

  -- In browsers (Chrome, Firefox, Edge) AXBoundsForRange is unreliable —
  -- it returns valid bounds for the current char but nil for neighbours,
  -- causing h/l to be swallowed.  Use AXStringForRange to peek at the
  -- adjacent character instead; if that also returns nil (Google Docs canvas)
  -- we pass through and accept the limitation.
  if _AX_LINE_SKIP_APPS[_focusedBundleId] then
    local bSys = hs.axuielement.systemWideElement()
    local bEl  = bSys and bSys:attributeValue("AXFocusedUIElement")
    local bSel = bEl  and bEl:attributeValue("AXSelectedTextRange")
    if bEl and bSel then
      local bPos = bSel.location
      if isRight then
        -- Block l only if we can positively identify a newline at the next pos.
        -- ch == nil → Google Docs canvas (AXStringForRange unavailable) → let through.
        local ch = bEl:parameterizedAttributeValue("AXStringForRange",
                     {location = bPos, length = 1})
        if ch == "\n" or ch == "\r" then return true end
      end
      if isLeft then
        -- Don't use bPos <= 1 as an early-return: Google Docs canvas reports
        -- location=0 even when the cursor is mid-document, so that check would
        -- swallow every h press.  Only block when AXStringForRange positively
        -- identifies a newline; if it returns nil (canvas), let through.
        if bPos >= 2 then
          local ch = bEl:parameterizedAttributeValue("AXStringForRange",
                       {location = bPos - 2, length = 1})
          if ch == "\n" or ch == "\r" then return true end
          -- ch == nil → can't determine (Google Docs canvas) → let through
        end
        -- bPos == 0 or 1 → canvas app reporting no selection; let through.
      end
    end
    scheduleCursorRedraw(40)
    return false
  end

  -- Let internally-generated right events (normalizeViCursor) pass through.
  if isRight and _skipNextRight > 0 then
    _skipNextRight = _skipNextRight - 1
    return false
  end

  local sys = hs.axuielement.systemWideElement()
  if not sys then return false end
  local el = sys:attributeValue("AXFocusedUIElement")
  if not el then return false end
  local sel = el:attributeValue("AXSelectedTextRange")
  if not sel then return false end
  local pos = sel.location

  local function bOf(n)
    if n < 0 then return nil end
    return el:parameterizedAttributeValue("AXBoundsForRange", {location=n, length=1})
  end

  if isRight then
    -- ── l: block if the NEW block char (pos) is newline or on different row ──
    -- Right-edge model: current block = pos-1, new block after l = pos.
    local bCur  = bOf(pos - 1)   -- current block char
    local bNext = bOf(pos)       -- new block char after moving right
    if bNext and (bNext.w <= 1 or bNext.h <= 2) then return true end
    if bNext and bCur then
      if math.abs(bNext.y - bCur.y) > (bCur.h or 16) * 0.3 then return true end
    end
  end

  if isLeft then
    -- ── h: block if the NEW block char (pos-2) is on a different line ────────
    -- Right-edge model: current block = pos-1, new block after h = pos-2.
    if pos <= 1 then return true end   -- cursor would go to 0, block to -1: invalid
    local bCur  = bOf(pos - 1)   -- current block char
    local bPrev = bOf(pos - 2)   -- new block char after moving left

    -- \n at end-of-line: some apps return same-row bounds with zero/thin width.
    -- Treat width<=1 or height<=2 as a newline sentinel, just like the `l` guard.
    if bPrev and (bPrev.w <= 1 or bPrev.h <= 2) then return true end

    if bCur and not bPrev then return true end
    if bCur and bPrev then
      if math.abs(bPrev.y - bCur.y) > (bCur.h or 16) * 0.3 then return true end
    end

    -- AXStringForRange fallback: catch \n whose bounds look identical to a
    -- real char (e.g. some Electron apps report full-height bounds for \n).
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=pos-2, length=1})
    if ch == "\n" or ch == "\r" then return true end
  end

  -- Key passes through → cursor will move; schedule a fast redraw.
  scheduleCursorRedraw(40)
  return false
end)
_eolGuard:start()

-- ─── cmd+esc: per-window vi toggle ───────────────────────────────────────────
-- hs.hotkey fires in < 5 ms (no subprocess), vs ~150-300 ms for karabiner shell.
hs.hotkey.bind({"cmd"}, "escape", function()
  viToggleForWindow()
end)

-- ─── 0 / ^ motion hotkeys (hyper-g / hyper-h from Karabiner) ─────────────────
-- Karabiner remaps 0→hyper+g and ^→hyper+h inside vim-mode so that we handle
-- them here instantly instead of via an `hs -c` subprocess (~200 ms each).
local _hyper = {"ctrl","alt","cmd","shift"}
hs.hotkey.bind(_hyper, "g", function() viGoToBOL()        end) -- 0 → col 0
hs.hotkey.bind(_hyper, "h", function() viGoToFirstNonWS() end) -- ^ → first non-blank
hs.hotkey.bind(_hyper, "p", function() viPaste()        end)       -- p
hs.hotkey.bind(_hyper, "b", function() viPasteBefore()  end)       -- P (paste before/above)
hs.hotkey.bind(_hyper, "y", function() viYankLine()       end) -- yy (cursor stays put)

-- Visual mode entry/exit — routed through Hammerspoon to avoid subprocess race.
-- Old approach: Karabiner fired `hs -c 'viEnterVisual()'` (~150 ms). If the
-- user typed "ve" quickly, `e` arrived before the subprocess and extended the
-- selection — then the subprocess reset it to 1 char, losing the motion.
hs.hotkey.bind(_hyper, "v", function()
  viEnterVisual()       -- v: char visual mode
end)
hs.hotkey.bind(_hyper, "l", function()
  viEnterVisualLine()   -- V: visual LINE mode
end)
hs.hotkey.bind(_hyper, "n", function()
  -- Return to NORMAL (escape / indent-dedent / other non-delete visual exits)
  viEnterNormal()
  hs.timer.doAfter(0.03, function()
    pcall(normalizeViCursor)
    pcall(showBlockCursor)
  end)
end)

-- hyper+f → re-enter NORMAL after visual d / x (cmd+x was just sent by Karabiner).
-- Problem: cmd+x places the AX cursor at position N (start of the cut range).
-- normalizeViCursor uses right-edge semantics (block = pos−1), so it would land
-- the block on N-1 (the char BEFORE the deletion) instead of N (first remaining char).
-- Fix: nudge cursor from N → N+1 before calling normalizeViCursor, so block = N. ✓
-- EOL exception is self-correcting: normalizeViCursor retreats from N+1 when N is
-- past the last visible char, landing the block on the line's last real character.
hs.hotkey.bind(_hyper, "f", function()
  _inVimMode = true
  _visualLineMode = false
  vlClearState()
  showModeBadge("  NORMAL  ", {red=0.75, green=0.1, blue=0.1, alpha=0.9})
  if _enterNormalTimer then _enterNormalTimer:stop(); _enterNormalTimer = nil end
  _enterNormalTimer = hs.timer.doAfter(0, function()
    _enterNormalTimer = nil
    if not _inVimMode then return end
    local sys = hs.axuielement.systemWideElement()
    local el  = sys and sys:attributeValue("AXFocusedUIElement")
    local sel = el  and el:attributeValue("AXSelectedTextRange")
    if el and sel and sel.length == 0 then
      -- Nudge +1: shift cursor from N to N+1 so normalizeViCursor places block on N.
      local ok = pcall(el.setAttributeValue, el, "AXSelectedTextRange",
                       {location = sel.location + 1, length = 0})
      if not ok then internalRight() end  -- AX unsupported (Chrome/Electron fallback)
    end
    normalizeViCursor()
    showBlockCursor()
  end)
end)
hs.hotkey.bind(_hyper, "u", function()
  -- y in visual mode: copy + restore cursor to selection start
  viVisualYank()
end)
-- hyper+i  →  viEnterInsert()   (i in normal mode)
hs.hotkey.bind(_hyper, "i", function() viEnterInsert() end)
-- hyper+a  →  viEnterAppend()   (a / A / o / O in normal mode)
hs.hotkey.bind(_hyper, "a", function() viEnterAppend() end)
-- hyper+e  →  viEnterNormal()   (esc from insert mode)
hs.hotkey.bind(_hyper, "e", function() viEnterNormal() end)

-- ─── Up/down cursor-move watcher ─────────────────────────────────────────────
-- j/k are remapped by Karabiner to up/down arrows; we schedule a block-cursor
-- redraw after each one so j/k feel as snappy as h/l without extra AX polling.
_upDownTap = hs.eventtap.new({hs.eventtap.event.types.keyDown}, function(e)
  if not _inVimMode then return false end
  local code = e:getKeyCode()
  local isUD  = (code == hs.keycodes.map["up"]) or (code == hs.keycodes.map["down"])
  if not isUD then return false end
  local f = e:getFlags()
  if f["shift"] or f["cmd"] or f["alt"] or f["ctrl"] then return false end
  scheduleCursorRedraw(60)  -- slightly longer delay: vertical move needs scroll settle
  return false
end)
_upDownTap:start()
