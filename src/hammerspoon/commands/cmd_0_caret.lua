-- commands/cmd_0_caret.lua — vim `0` and `^` line-start motions
--   0  (viGoToBOL)       → first character of the line
--   ^  (viGoToFirstNonWS) → first non-whitespace character of the line

-- ── viGoToBOL ─────────────────────────────────────────────────────────────────
-- 0: move block to the very first character of the line (column 0).
function viGoToBOL()
  if _AX_LINE_SKIP_APPS[_focusedBundleId] then
    hs.eventtap.keyStroke({"cmd"}, "left", 0)
    hs.timer.doAfter(0.05, function() normalizeViCursor(); showBlockCursor() end)
    return
  end
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) then return end
  -- axLineStart scans from pos-1; pass sel.location-1 so we scan from N-1
  -- (where N = sel.location-1 is the block char). Right-edge model: cursor = ls+1.
  local ls = axLineStart(el, sel.location - 1)
  el:setAttributeValue("AXSelectedTextRange", {location = ls + 1, length = 0})
  normalizeViCursor()
  showBlockCursor()
end

-- ── viGoToFirstNonWS ──────────────────────────────────────────────────────────
-- ^: move block to the first non-whitespace character on the line.
function viGoToFirstNonWS()
  if _AX_LINE_SKIP_APPS[_focusedBundleId] then
    hs.eventtap.keyStroke({"cmd"}, "left", 0)
    hs.timer.doAfter(0.05, function() normalizeViCursor(); showBlockCursor() end)
    return
  end
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) then return end
  local ls = axLineStart(el, sel.location - 1)
  -- Scan forward past spaces/tabs to first non-whitespace
  local target = ls
  for i = ls, ls + 500 do
    local ch = axChar(el, i)
    if not ch or ch == "" or ch == "\n" or ch == "\r" then break end
    if ch ~= " " and ch ~= "\t" then target = i; break end
    target = i + 1
  end
  -- Right-edge model: cursor at target+1 → block on char target ✓
  el:setAttributeValue("AXSelectedTextRange", {location = target + 1, length = 0})
  normalizeViCursor()
  showBlockCursor()
end

