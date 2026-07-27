-- commands/cmd_dd.lua — vim `dd`: delete current line into clipboard.
-- Linewise: puts line text + trailing "\n" in clipboard so viPaste knows to paste below.

function viDeleteLine()
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) then return end

  local pos = sel.location

  -- Step 1: find true line start
  local lineStart = axLineStart(el, pos)

  -- Step 2: find \n at end of line (or EOD if last line).
  -- axLineEnd returns position of \n/EOD; check char to distinguish.
  local eolIdx = axLineEnd(el, lineStart)
  local eolCh  = axChar(el, eolIdx)
  local eolPos = (eolCh == "\n" or eolCh == "\r") and eolIdx or nil
  local eodPos = eolPos and (eolIdx + 1) or eolIdx

  -- Step 3: put line text WITH trailing \n into clipboard (signals linewise paste)
  local contentEnd = eolPos or eodPos
  if contentEnd > lineStart then
    local lineText = el:parameterizedAttributeValue("AXStringForRange",
      {location = lineStart, length = contentEnd - lineStart})
    if lineText then hs.pasteboard.setContents(lineText .. "\n") end
  end

  -- Step 4: select range to delete and remove it
  local deleteFrom, deleteTo
  if eolPos then
    deleteFrom = lineStart
    deleteTo   = eolPos + 1       -- include the \n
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
