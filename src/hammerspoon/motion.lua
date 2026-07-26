-- motion.lua — cursor motion operations: 0, ^
-- findLineStart, viGoToBOL, viGoToFirstNonWS
-- (viWordBack → commands/cmd_b.lua  |  viJoinLines → commands/cmd_J.lua)

-- ── findLineStart (shared helper) ─────────────────────────────────────────────
-- Scans backward from pos to find the true start of the current line.
local function findLineStart(el, pos)
  if pos <= 1 then return 0 end
  local stop = math.max(0, pos - _VL_MAX_SCAN - 2)
  for i = pos - 2, stop, -1 do
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
    if not ch or ch == "\n" or ch == "\r" then return i + 1 end
  end
  return stop
end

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
  local ls = findLineStart(el, sel.location)
  -- Right-edge model: cursor at ls+1 → block on char ls (first char of line) ✓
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
  if not (el and sel) then return end  -- fix: was missing el/sel declaration
  local ls = findLineStart(el, sel.location)
  -- Scan forward past spaces/tabs
  local target = ls
  for i = ls, ls + 500 do
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
    if not ch or ch == "" or ch == "\n" or ch == "\r" then break end
    if ch ~= " " and ch ~= "\t" then target = i; break end
    target = i + 1
  end
  -- Right-edge model: cursor at target+1 → block on char target ✓
  el:setAttributeValue("AXSelectedTextRange", {location = target + 1, length = 0})
  normalizeViCursor()
  showBlockCursor()
end

-- viJoinLines and viWordBack live in commands/cmd_J.lua and commands/cmd_b.lua
