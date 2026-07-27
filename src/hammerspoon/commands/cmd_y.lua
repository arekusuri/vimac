-- commands/cmd_y.lua — yank operations: yy (viYankLine), y in visual (viVisualYank)

-- ── viYankLine ────────────────────────────────────────────────────────────────
-- yy: copy current line text into clipboard WITHOUT moving the cursor.
-- Trailing \n is appended to signal viPaste() to use linewise behaviour.
function viYankLine()
  -- AX path for all apps — axLineStart/axLineEnd scan char-by-char via
  -- AXStringForRange, which works in Chrome/Firefox/Edge too (only
  -- AXLineForIndex is broken in browsers; we never call it here).
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) then return end

  local pos = sel.location

  local lineStart = axLineStart(el, pos)
  local lineEnd   = axLineEnd(el, lineStart)

  -- Copy with trailing \n — cursor stays at original position, no key events posted
  local len = lineEnd - lineStart
  if len > 0 then
    local lineText = el:parameterizedAttributeValue("AXStringForRange",
      {location=lineStart, length=len})
    if lineText then hs.pasteboard.setContents(lineText .. "\n") end
  end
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
  if not (el and sel) then return end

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
