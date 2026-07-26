-- commands/cmd_d.lua — delete operations: dw, de, D, dd, dG, dgg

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
    local N = sel.location - 1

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
      while ctype(endPos) == bt do endPos = endPos + 1 end
    else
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

-- ── viDeleteWord ──────────────────────────────────────────────────────────────
-- dw: delete from block char to start of next word (word chars + trailing spaces).
function viDeleteWord()
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")

  if el and sel then
    local N = sel.location - 1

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
      while ctype(endPos) == bt do endPos = endPos + 1 end
      -- eat trailing horizontal whitespace (NOT newlines)
      while true do
        local c = el:parameterizedAttributeValue("AXStringForRange",
                    {location = endPos, length = 1})
        if not c or (c ~= " " and c ~= "\t") then break end
        endPos = endPos + 1
      end
    else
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
  hs.timer.doAfter(0.05, function() normalizeViCursor(); showBlockCursor() end)
end

-- ── viDeleteToEOL ─────────────────────────────────────────────────────────────
-- D: delete from block char (N inclusive) to EOL.
-- Right-edge model: cursor is at N+1.  Move to N via AX, then shift+cmd+right cuts.
function viDeleteToEOL()
  local sys  = hs.axuielement.systemWideElement()
  local el   = sys and sys:attributeValue("AXFocusedUIElement")
  local sel  = el  and el:attributeValue("AXSelectedTextRange")
  local fApp = hs.application.frontmostApplication()
  vlog("viDeleteToEOL: app=" .. (fApp and fApp:name() or "?") ..
       " sel=" .. (sel and ("loc="..sel.location) or "nil"))
  if not fApp then return end
  if el and sel and sel.location > 0 then
    el:setAttributeValue("AXSelectedTextRange", {location = sel.location - 1, length = 0})
  end
  hs.eventtap.keyStroke({"shift","cmd"}, "right", 200)
  hs.eventtap.keyStroke({"cmd"}, "x", 200)
end

-- ── viDeleteLine ──────────────────────────────────────────────────────────────
-- dd: delete current line (including its \n); put line text in clipboard.
function viDeleteLine()
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) then return end

  local pos = sel.location

  -- Step 1: find true line start (scan backward to \n or BOD)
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

  -- Step 2: find \n at end of line (or end of doc if last line)
  local eolPos = nil
  local eodPos = pos
  for i = lineStart, lineStart + _VL_MAX_SCAN do
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
    if not ch or ch == "" then eodPos = i; break end
    if ch == "\n" or ch == "\r" then eolPos = i; break end
    eodPos = i + 1
  end

  -- Step 3: put line text WITH trailing \n into clipboard (signals linewise paste)
  local contentEnd = eolPos or eodPos
  if contentEnd > lineStart then
    local lineText = el:parameterizedAttributeValue("AXStringForRange",
      {location = lineStart, length = contentEnd - lineStart})
    if lineText then hs.pasteboard.setContents(lineText .. "\n") end
  end

  -- Step 4: select the range to delete and remove it
  local deleteFrom, deleteTo
  if eolPos then
    deleteFrom = lineStart
    deleteTo   = eolPos + 1           -- include the \n
  else
    -- Last line — absorb the preceding \n so no orphan blank line remains
    deleteFrom = math.max(0, lineStart - 1)
    deleteTo   = eodPos
  end

  local deleteLen = deleteTo - deleteFrom
  if deleteLen <= 0 then return end

  el:setAttributeValue("AXSelectedTextRange",
    {location = deleteFrom, length = deleteLen})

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

-- ── viDeleteToEOF ─────────────────────────────────────────────────────────────
-- dG: delete from start of current line to end of file (inclusive).
function viDeleteToEOF()
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) then return end

  local pos  = sel.location
  local fApp = hs.application.frontmostApplication()

  -- Scan backward to find line start
  local lineStart = 0
  for i = pos - 1, math.max(pos - _VL_MAX_SCAN, -1), -1 do
    if i < 0 then break end
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
    if not ch or ch == "\n" or ch == "\r" then lineStart = i + 1; break end
  end

  -- Move cursor to lineStart, then extend selection to EOF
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
