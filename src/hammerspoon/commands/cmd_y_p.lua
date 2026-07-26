-- commands/cmd_y_p.lua — yank and paste operations: yy, y (visual), p, P

-- ── Internal AX line helpers ──────────────────────────────────────────────────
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

-- ── viYankLine ────────────────────────────────────────────────────────────────
-- yy: copy current line text into clipboard WITHOUT moving the cursor.
function viYankLine()
  -- Browser fallback: can't read chars via AX.
  if _AX_LINE_SKIP_APPS[_focusedBundleId] then
    hs.eventtap.keyStroke({"cmd"}, "left", 0)
    hs.eventtap.keyStroke({"cmd","shift"}, "right", 0)
    hs.eventtap.keyStroke({"cmd"}, "c", 0)
    hs.timer.doAfter(0.06, function()
      local txt = hs.pasteboard.getContents() or ""
      if txt:sub(-1) ~= "\n" then hs.pasteboard.setContents(txt .. "\n") end
      hs.eventtap.keyStroke({"cmd"}, "left", 0)
    end)
    return
  end

  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) then return end  -- fix: was missing el/sel declaration

  local pos = sel.location

  -- Find true line start (scan back to \n or BOD)
  local lineStart = 0
  if pos > 0 then
    local stop = math.max(0, pos - _VL_MAX_SCAN - 1)
    for i = pos - 1, stop, -1 do
      local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
      if not ch or ch == "\n" or ch == "\r" then lineStart = i + 1; break end
    end
  end

  -- Find line end (scan forward to \n or EOD)
  local lineEnd = lineStart
  for i = lineStart, lineStart + _VL_MAX_SCAN do
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
    if not ch or ch == "" or ch == "\n" or ch == "\r" then lineEnd = i; break end
    lineEnd = i + 1
  end

  -- Copy text WITH trailing \n (signals viPaste() to use linewise behaviour)
  local len = lineEnd - lineStart
  if len > 0 then
    local lineText = el:parameterizedAttributeValue("AXStringForRange",
      {location=lineStart, length=len})
    if lineText then hs.pasteboard.setContents(lineText .. "\n") end
  end
  -- Cursor stays at its original position — no key events posted
end

-- ── viVisualYank ──────────────────────────────────────────────────────────────
-- y in visual mode: copy selected text, then place cursor back at selection start.
function viVisualYank()
  -- Browser fallback: just cmd+c the live selection.
  if _AX_LINE_SKIP_APPS[_focusedBundleId] then
    hs.eventtap.keyStroke({"cmd"}, "c", 0)
    hs.timer.doAfter(0.05, function()
      if _visualLineMode then
        local txt = hs.pasteboard.getContents() or ""
        if txt:sub(-1) ~= "\n" then hs.pasteboard.setContents(txt .. "\n") end
      end
      viEnterNormal()
    end)
    return
  end

  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) then return end  -- fix: was missing el/sel declaration

  local startPos = sel.location
  local len      = sel.length

  -- Copy via AX (no cmd+c key event needed)
  if len > 0 then
    local txt = el:parameterizedAttributeValue("AXStringForRange",
                  {location=startPos, length=len}) or ""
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

-- ── viPaste ───────────────────────────────────────────────────────────────────
-- p: paste after cursor.  Linewise when clipboard ends with "\n".
function viPaste()
  local raw  = hs.pasteboard.getContents() or ""
  local fApp = hs.application.frontmostApplication()

  if raw:sub(-1) == "\n" then
    -- LINEWISE: paste line below current line
    local lineText = raw:sub(1, -2)
    local sys = hs.axuielement.systemWideElement()
    local el  = sys and sys:attributeValue("AXFocusedUIElement")
    local sel = el  and el:attributeValue("AXSelectedTextRange")
    if not (el and sel) then
      hs.eventtap.keyStroke({"cmd"}, "right")
      hs.eventtap.keyStroke({}, "return")
      _pasteKey(fApp); return
    end
    local lineEnd = _axLineEnd(el, sel.location)
    el:setAttributeValue("AXSelectedTextRange", {location=lineEnd, length=0})
    -- Paste "\n"+text — no Return keypress (avoids auto-indent)
    hs.pasteboard.setContents("\n" .. lineText)
    _pasteKey(fApp)
    hs.timer.doAfter(0.08, function()
      hs.pasteboard.setContents(lineText .. "\n")  -- restore with \n for next p
      -- Move cursor to first char of pasted line (lineEnd+1)
      local el2 = hs.axuielement.systemWideElement():attributeValue("AXFocusedUIElement")
      if el2 then
        el2:setAttributeValue("AXSelectedTextRange", {location = lineEnd + 1, length = 0})
      end
      normalizeViCursor(); showBlockCursor()
    end)
  else
    -- INLINE: paste after cursor (current macOS insertion point)
    _pasteKey(fApp)
    hs.timer.doAfter(0.03, function() normalizeViCursor(); showBlockCursor() end)
  end
end

-- ── viPasteBefore ─────────────────────────────────────────────────────────────
-- P: paste before cursor / above current line.
function viPasteBefore()
  local raw  = hs.pasteboard.getContents() or ""
  local fApp = hs.application.frontmostApplication()

  if raw:sub(-1) == "\n" then
    -- LINEWISE: paste line ABOVE current line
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
    el:setAttributeValue("AXSelectedTextRange", {location=lineStart, length=0})
    hs.pasteboard.setContents(lineText .. "\n")
    _pasteKey(fApp)
    hs.timer.doAfter(0.08, function()
      hs.pasteboard.setContents(lineText .. "\n")
      local el2 = hs.axuielement.systemWideElement():attributeValue("AXFocusedUIElement")
      if el2 then
        el2:setAttributeValue("AXSelectedTextRange", {location=lineStart+1, length=0})
      end
      normalizeViCursor(); showBlockCursor()
    end)
  else
    -- INLINE: paste BEFORE block char (P)
    -- Right-edge model: cursor is at N+1. Move to N so paste inserts before block char.
    hs.timer.doAfter(0, function()
      local sys2 = hs.axuielement.systemWideElement()
      local el2  = sys2 and sys2:attributeValue("AXFocusedUIElement")
      local sel2 = el2  and el2:attributeValue("AXSelectedTextRange")
      if el2 and sel2 and sel2.location > 0 then
        el2:setAttributeValue("AXSelectedTextRange", {location = sel2.location - 1, length = 0})
      end
      _pasteKey(fApp)
      hs.timer.doAfter(0.03, function() normalizeViCursor(); showBlockCursor() end)
    end)
  end
end
