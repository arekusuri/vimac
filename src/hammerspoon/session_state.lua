-- session_state.lua — per-window vi state, app/window watchers, idle auto-exit,
--                     viToggleForWindow (cmd+esc handler).

-- ── Idle auto-exit ────────────────────────────────────────────────────────────
-- If vi mode is active and no key is pressed for _IDLE_SECS seconds, vimac
-- automatically disables itself for the current window (same as cmd+esc).
local _IDLE_SECS        = 120    -- 2 minutes
local _lastActivityTime = 0
local _idleWatcher      = nil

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
      _scheduleIdleCheck(_IDLE_SECS - elapsed)
    end
  end)
end

function _startIdleWatch()
  _lastActivityTime = hs.timer.secondsSinceEpoch()
  _scheduleIdleCheck(_IDLE_SECS)
end

function _stopIdleWatch()
  if _idleWatcher then _idleWatcher:stop(); _idleWatcher = nil end
end

-- Lightweight tap: records last-activity timestamp on any keypress while vi is active.
_idleKeyTap = hs.eventtap.new({hs.eventtap.event.types.keyDown}, function(_)
  if _viEnabledNow then
    _lastActivityTime = hs.timer.secondsSinceEpoch()
  end
  return false
end)
_idleKeyTap:start()

-- ── applyWinViState ───────────────────────────────────────────────────────────
-- Reads the saved state for winId and syncs Karabiner, badge, and block cursor.
function applyWinViState(winId)
  local st = _winVi[winId] or {enabled=false, mode="normal"}
  _viEnabledNow = st.enabled
  if st.enabled then
    if _badgeOffTimer then _badgeOffTimer:stop(); _badgeOffTimer = nil end
    if st.mode == "normal" then
      setKaraVars({["vi-disabled"]=0,["vim-mode"]=1,["visual-mode"]=0,
                   ["d-pending"]=0,["g-pending"]=0,["y-pending"]=0})
      _inVimMode = true
      showModeBadge("  NORMAL  ", {red=0.75, green=0.1, blue=0.1, alpha=0.9})

      -- Retry block cursor every 100 ms (max 4 retries / 400 ms) until the
      -- real block appears — AX focus can take >30 ms to settle after a window switch.
      local _retryCount = 0
      local function _tryShowBlock()
        if not _inVimMode then return end
        local _sys = hs.axuielement.systemWideElement()
        local _el  = _sys and _sys:attributeValue("AXFocusedUIElement")
        local _sel = _el  and _el:attributeValue("AXSelectedTextRange")
        vlog("applyWinViState try#" .. _retryCount ..
          " app=" .. tostring(hs.application.frontmostApplication() and
                   hs.application.frontmostApplication():name()) ..
          " sel=" .. (_sel and ("loc=" .. tostring(_sel.location)) or "nil"))
        local _curApp  = hs.application.frontmostApplication()
        local _axBlind = _curApp and _AX_BLIND_APPS[_curApp:bundleID()] or false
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
      hs.timer.doAfter(0.03, _tryShowBlock)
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
    hideModeBadge()
  end
end

-- ── viToggleForWindow ─────────────────────────────────────────────────────────
-- cmd+esc: toggle vi mode for the focused window.
function viToggleForWindow()
  local win   = hs.window.focusedWindow()
  local winId = win and win:id()
  if not winId then return end

  local st = _winVi[winId] or {enabled=false, mode="normal"}
  st.enabled = not st.enabled
  if st.enabled then st.mode = "normal" end
  _winVi[winId] = st

  vlog("viToggleForWindow enabled=" .. tostring(st.enabled) .. " winId=" .. tostring(winId))
  applyWinViState(winId)

  if st.enabled then _startIdleWatch() else _stopIdleWatch() end

  -- When enabling vi, retry block cursor until it appears (cmd+esc can transiently
  -- disrupt AX focus for longer than the 30 ms delay inside applyWinViState).
  if st.enabled then
    local _retryCount = 0
    local function _retryBlock()
      _retryCount = _retryCount + 1
      if not _inVimMode    then return end
      if not _usingFallback then return end
      if _retryCount > 4   then return end
      pcall(normalizeViCursor)
      pcall(showBlockCursor)
      hs.timer.doAfter(0.1, _retryBlock)
    end
    hs.timer.doAfter(0.1, _retryBlock)
  end

  local msg = st.enabled and "  VI ON  " or "  VI OFF  "
  local col = st.enabled and {red=0.15,green=0.6,blue=0.15,alpha=0.85}
                          or  {white=0.15,alpha=0.85}
  hs.alert.show(msg, {textColor={white=0.9,alpha=1}, fillColor=col,
    strokeColor={alpha=0}, textSize=14, radius=5, atScreenEdge=2},
    hs.screen.mainScreen(), 1.5)
end

-- ── onWindowFocus ─────────────────────────────────────────────────────────────
local function onWindowFocus(win)
  if not win then return end
  local newId = win:id()
  if newId == _prevWinId then return end
  if _prevWinId then
    local prev = _winVi[_prevWinId] or {enabled=false, mode="normal"}
    if prev.enabled then prev.mode = _inVimMode and "normal" or "insert" end
    _winVi[_prevWinId] = prev
  end
  _prevWinId = newId
  local focusedApp = win:application()
  _focusedBundleId = focusedApp and focusedApp:bundleID() or ""
  applyWinViState(newId)
  local st = _winVi[newId] or {enabled=false}
  if st.enabled then _startIdleWatch() else _stopIdleWatch() end
end

-- ── App-level watcher ─────────────────────────────────────────────────────────
-- Fires the moment you switch apps (< 20 ms latency).
_appWatcher = hs.application.watcher.new(function(_, event, app)
  if event == hs.application.watcher.activated then
    if app then _focusedBundleId = app:bundleID() or "" end
    hs.timer.doAfter(0.02, function()
      onWindowFocus(hs.window.focusedWindow())
    end)
  end
end)
_appWatcher:start()

-- ── Window-level watcher ──────────────────────────────────────────────────────
-- Tracks focus at individual-window level (catches same-app window switches).
-- Log level 0 = silent (avoids verbose system-window event spam).
_winFocusFilter = hs.window.filter.new(nil, "viWinFilter", 0)
_winFocusFilter:subscribe(hs.window.filter.windowFocused, function(win)
  onWindowFocus(win)
end)
