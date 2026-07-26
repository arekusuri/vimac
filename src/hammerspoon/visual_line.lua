-- visual_line.lua — visual LINE mode (V)
-- Vim visual-LINE semantics: anchor line is fixed (where V was pressed).
-- Cursor line moves with k/j; selection always spans min…max complete lines.

-- ── State ─────────────────────────────────────────────────────────────────────
local _vl_anchorLineStart = nil
local _vl_anchorLineEnd   = nil
local _vl_cursorLineStart = nil
local _vl_cursorLineEnd   = nil
local _vlLineCount        = 1      -- total lines in current VL selection (≥ 1)
local _vlKbFallback       = false  -- true once AX write is silently ignored
-- Lets re-injected shift+up/down (browser whole-line sequences) bypass the tap.
local _vlBrowserSkipKeys  = 0

-- ── vlLineStart ───────────────────────────────────────────────────────────────
-- First char of the line containing pos.  Scans backward up to _VL_MAX_SCAN.
local function vlLineStart(el, pos)
  if pos == 0 then return 0 end
  local stop = math.max(0, pos - _VL_MAX_SCAN)
  for i = pos - 1, stop, -1 do
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
    if not ch or ch == "\n" or ch == "\r" then return i + 1 end
  end
  return stop
end

-- ── vlLineEnd ─────────────────────────────────────────────────────────────────
-- Position of the \n (or EOD) ending the line.  Scans forward up to _VL_MAX_SCAN.
local function vlLineEnd(el, fromPos)
  local stop = fromPos + _VL_MAX_SCAN
  for i = fromPos, stop do
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
    if not ch or ch == "" or ch == "\n" or ch == "\r" then return i end
  end
  return stop
end

-- ── vlApplySelection ──────────────────────────────────────────────────────────
local function vlApplySelection(el)
  if _vl_anchorLineStart == nil then return end
  local topStart = math.min(_vl_anchorLineStart, _vl_cursorLineStart)
  local botEnd   = math.max(_vl_anchorLineEnd,   _vl_cursorLineEnd)
  local len = (botEnd + 1) - topStart
  vlog(string.format("vlApplySelection: loc=%d len=%d (anchor=%d..%d cursor=%d..%d)",
       topStart, len,
       _vl_anchorLineStart, _vl_anchorLineEnd,
       _vl_cursorLineStart, _vl_cursorLineEnd))

  if not _vlKbFallback then
    -- Primary: AX write (fast and exact — works for most apps).
    vlog("vlApplySelection: attempting AX write")
    local ok = pcall(function()
      el:setAttributeValue("AXSelectedTextRange", {location = topStart, length = len})
    end)
    if ok then
      vlog("vlApplySelection: AX write accepted ✓")
      return
    end
    vlog("vlApplySelection: AX write raised error, switching to keyboard fallback")
    _vlKbFallback = true
  end

  -- ── Keyboard fallback ─────────────────────────────────────────────────────
  -- Used when AX selection writes are silently ignored (Chrome/Firefox/Edge).
  -- Strategy:
  --   1. Reposition cursor to topStart — try AX first, then cmd+left.
  --   2. For each line except the last: shift+cmd+right (→EOL) + shift+right (\n).
  --   3. Final line: shift+cmd+right (→EOL).
  vlog("vlApplySelection: attempting cursor-only AX reposition to " .. topStart)
  local cursorOk = pcall(function()
    el:setAttributeValue("AXSelectedTextRange", {location = topStart, length = 0})
  end)
  if not cursorOk then
    vlog("vlApplySelection: AX cursor reposition failed, using cmd+left for BOL")
    hs.eventtap.keyStroke({"cmd"}, "left", 0)
  end
  local nLines = _vlLineCount
  for _ = 1, nLines - 1 do
    hs.eventtap.keyStroke({"shift","cmd"}, "right", 0)
    hs.eventtap.keyStroke({"shift"}, "right", 0)
  end
  hs.eventtap.keyStroke({"shift","cmd"}, "right", 0)
  vlog(string.format("vlApplySelection: keyboard fallback applied (%d lines)", nLines))
end

-- ── vlClearState ──────────────────────────────────────────────────────────────
-- Resets all visual-LINE state.  Called from mode.lua, window.lua, hotkeys.
function vlClearState()
  _vl_anchorLineStart = nil; _vl_anchorLineEnd   = nil
  _vl_cursorLineStart = nil; _vl_cursorLineEnd   = nil
  _vlLineCount  = 1
  _vlKbFallback = false
  _vlBrowserSkipKeys = 0
end

-- ── viEnterVisualLine ─────────────────────────────────────────────────────────
-- V: visual LINE mode — selects the entire current line immediately.
-- k/j extend the selection (handled by _visualLineKJTap below).
function viEnterVisualLine()
  vlog("viEnterVisualLine called")
  _visualLineMode = true
  vlClearState()
  showModeBadge("VISUAL LINE", {red=0.1, green=0.35, blue=0.8, alpha=0.9})
  hideBlockCursor()

  -- Browser fallback: AXStringForRange unavailable in Chrome/GDocs.
  if _AX_LINE_SKIP_APPS[_focusedBundleId] then
    hs.eventtap.keyStroke({"cmd"}, "left", 0)
    hs.eventtap.keyStroke({"cmd","shift"}, "right", 0)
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

    local blockChar = sel.location - 1
    if blockChar < 0 then blockChar = 0 end

    local lineStart = vlLineStart(el, blockChar)
    local lineEnd   = vlLineEnd(el, blockChar)

    vlog(string.format("viEnterVisualLine._initVL: cursor=%d blockChar=%d lineStart=%d lineEnd=%d",
         sel.location, blockChar, lineStart, lineEnd))

    _vl_anchorLineStart = lineStart; _vl_anchorLineEnd = lineEnd
    _vl_cursorLineStart = lineStart; _vl_cursorLineEnd = lineEnd
    _vlLineCount = 1

    vlApplySelection(el)
    return true
  end

  if not _initVL() then
    hs.timer.doAfter(0.05, function()
      if _visualLineMode then _initVL() end
    end)
  end
end

-- ── _visualLineKJTap ──────────────────────────────────────────────────────────
-- Intercepts shift+up/down (Karabiner's k/j in visual mode) in visual LINE mode.
-- Moves the cursor line while keeping the anchor line fixed (exactly like vim).
_visualLineKJTap = hs.eventtap.new({hs.eventtap.event.types.keyDown}, function(e)
  if not _visualLineMode then return false end

  local code    = e:getKeyCode()
  local upKey   = hs.keycodes.map["up"]
  local downKey = hs.keycodes.map["down"]
  if code ~= upKey and code ~= downKey then return false end

  local f = e:getFlags()
  if not f.shift or f.cmd or f.alt or f.ctrl then return false end

  -- Browser fallback: inject whole-line extend/retract sequences.
  if _AX_LINE_SKIP_APPS[_focusedBundleId] then
    if _vlBrowserSkipKeys > 0 then
      _vlBrowserSkipKeys = _vlBrowserSkipKeys - 1
      return false
    end
    _vlBrowserSkipKeys = 1
    if code == downKey then
      hs.eventtap.keyStroke({"shift"}, "down", 0)
      hs.eventtap.keyStroke({"shift","cmd"}, "right", 0)
    else
      hs.eventtap.keyStroke({"shift"}, "up", 0)
      hs.eventtap.keyStroke({"shift","cmd"}, "right", 0)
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

  -- Lazy-init: rebuild anchor state from current cursor if viEnterVisualLine
  -- failed silently (AX not settled when hyper+l fired).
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
    if not _vlKbFallback then
      vlApplySelection(el)
    end
  end

  if code == upKey then
    -- k: move cursor line UP by one.
    if _vl_cursorLineStart == 0 then return true end
    local prevLineEnd   = _vl_cursorLineStart - 1
    local prevLineStart = vlLineStart(el, prevLineEnd)
    _vl_cursorLineStart = prevLineStart
    _vl_cursorLineEnd   = prevLineEnd
    if _vl_cursorLineStart < _vl_anchorLineStart then
      _vlLineCount = _vlLineCount + 1
    elseif _vlLineCount > 1 then
      _vlLineCount = _vlLineCount - 1
    end
    vlog(string.format("_visualLineKJTap k: prevLineStart=%d prevLineEnd=%d lines=%d",
         prevLineStart, prevLineEnd, _vlLineCount))
    vlApplySelection(el)

  else
    -- j: move cursor line DOWN by one.
    local nlChar = el:parameterizedAttributeValue("AXStringForRange",
                     {location = _vl_cursorLineEnd, length = 1})
    vlog(string.format("_visualLineKJTap j: cursorEnd=%d nlChar=%s",
         _vl_cursorLineEnd, tostring(nlChar)))
    if not nlChar or nlChar == "" then return true end
    local nextStart = _vl_cursorLineEnd + 1
    local nextEnd   = vlLineEnd(el, nextStart)
    _vl_cursorLineStart = nextStart
    _vl_cursorLineEnd   = nextEnd
    if _vl_cursorLineStart > _vl_anchorLineStart then
      _vlLineCount = _vlLineCount + 1
    elseif _vlLineCount > 1 then
      _vlLineCount = _vlLineCount - 1
    end
    vlog(string.format("_visualLineKJTap j: nextStart=%d nextEnd=%d lines=%d",
         nextStart, nextEnd, _vlLineCount))
    vlApplySelection(el)
  end

  return true   -- consume: don't let shift+up/down reach the app
end)
_visualLineKJTap:start()
