-- commands/cmd_p.lua — paste operations: p (viPaste), P (viPasteBefore)
-- Linewise detection: clipboard ending with "\n" (set by yy / viYankLine / viVisualYank).
-- Helpers: axLineStart / axLineEnd / axPasteKey from lib/ax.lua.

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
      axPasteKey(fApp); return
    end
    local lineEnd = axLineEnd(el, sel.location)
    el:setAttributeValue("AXSelectedTextRange", {location=lineEnd, length=0})
    -- Paste "\n"+text — no Return keypress (avoids auto-indent)
    hs.pasteboard.setContents("\n" .. lineText)
    axPasteKey(fApp)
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
    axPasteKey(fApp)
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
      axPasteKey(fApp); return
    end
    local lineStart = axLineStart(el, sel.location)
    el:setAttributeValue("AXSelectedTextRange", {location=lineStart, length=0})
    hs.pasteboard.setContents(lineText .. "\n")
    axPasteKey(fApp)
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
      axPasteKey(fApp)
      hs.timer.doAfter(0.03, function() normalizeViCursor(); showBlockCursor() end)
    end)
  end
end
