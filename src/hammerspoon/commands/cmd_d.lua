-- commands/cmd_d.lua — delete operations: dw (viDeleteWord), de (viDeleteEndWord),
--                                         dG (viDeleteToEOF), dgg (viDeleteToBOF)
-- dd → cmd_dd.lua   D → cmd_shift_d.lua

-- ── nudgeAfterWordDelete (internal helper) ────────────────────────────────────
-- After dw / de, cmd+x leaves cursor at startN (left-edge of deleted span).
-- Move cursor to startN+1 → block on startN ✓, then let normalizeViCursor
-- retreat if startN is now past EOL.
local function nudgeAfterWordDelete(startN)
  hs.timer.doAfter(0.05, function()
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

-- ── viDeleteEndWord ───────────────────────────────────────────────────────────
-- de: delete to end of current word (no trailing whitespace).
function viDeleteEndWord()
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")

  if el and sel then
    local N   = sel.location - 1
    local bt  = axCtype(el, N)
    local endPos = N
    if bt == "letter" or bt == "symbol" then
      while axCtype(el, endPos) == bt do endPos = endPos + 1 end
    else
      while axCtype(el, endPos) == "space" do endPos = endPos + 1 end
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

-- ── viDeleteWord ──────────────────────────────────────────────────────────────
-- dw: delete from block char to start of next word (word chars + trailing spaces).
function viDeleteWord()
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")

  if el and sel then
    local N   = sel.location - 1
    local bt  = axCtype(el, N)
    local endPos = N

    if bt == "letter" or bt == "symbol" then
      while axCtype(el, endPos) == bt do endPos = endPos + 1 end
      -- eat trailing horizontal whitespace (NOT newlines)
      while true do
        local c = axChar(el, endPos)
        if not c or (c ~= " " and c ~= "\t") then break end
        endPos = endPos + 1
      end
    else
      while axCtype(el, endPos) == "space" do endPos = endPos + 1 end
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
  hs.timer.doAfter(0.05, function() normalizeViCursor(); showBlockCursor() end)
end

-- ── viDeleteToEOF ─────────────────────────────────────────────────────────────
-- dG: delete from start of current line to end of file (inclusive).
function viDeleteToEOF()
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) then return end

  local pos  = sel.location
  local fApp = hs.application.frontmostApplication()

  -- Find line start, move cursor there, then extend selection to EOF
  local lineStart = axLineStart(el, pos)
  el:setAttributeValue("AXSelectedTextRange", {location=lineStart, length=0})
  hs.eventtap.event.newKeyEvent({"cmd","shift"}, "down", true) :post(fApp)
  hs.eventtap.event.newKeyEvent({"cmd","shift"}, "down", false):post(fApp)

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

-- ── viDeleteToBOF ─────────────────────────────────────────────────────────────
-- dgg: delete from beginning of file to end of current line (inclusive).
function viDeleteToBOF()
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) then return end

  local pos  = sel.location
  local fApp = hs.application.frontmostApplication()

  -- Find end of current line including the \n
  local eolIdx = axLineEnd(el, pos)
  local eolCh  = axChar(el, eolIdx)
  local lineEnd = (eolCh == "\n" or eolCh == "\r") and (eolIdx + 1) or eolIdx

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