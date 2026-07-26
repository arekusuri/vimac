-- motion.lua — cursor motion operations: 0, ^, b, J
-- findLineStart, viGoToBOL, viGoToFirstNonWS, viJoinLines, viWordBack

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

-- ── viJoinLines ───────────────────────────────────────────────────────────────
-- J: append next line onto current line, separated by one space.
function viJoinLines()
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) then return end

  local pos = sel.location

  -- Step 1: scan forward to find this line's \n
  local eolPos = nil
  for i = pos, pos + _VL_MAX_SCAN do
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
    if not ch or ch == "" then return end
    if ch == "\n" or ch == "\r" then eolPos = i; break end
  end
  if not eolPos then return end

  -- Step 2: count \n + leading whitespace on next line
  local deleteCount = 1
  for i = eolPos + 1, eolPos + 200 do
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
    if not ch or (ch ~= " " and ch ~= "\t") then break end
    deleteCount = deleteCount + 1
  end

  -- Step 3: place cursor exactly at the \n via AX
  el:setAttributeValue("AXSelectedTextRange", {location = eolPos, length = 0})

  -- Step 4: wait for AX cursor to settle, then fire forwarddeletes + space
  local fApp = hs.application.frontmostApplication()
  if not fApp then return end

  hs.timer.doAfter(0.03, function()
    for _ = 1, deleteCount do
      hs.eventtap.event.newKeyEvent({}, "forwarddelete", true) :post(fApp)
      hs.eventtap.event.newKeyEvent({}, "forwarddelete", false):post(fApp)
    end
    hs.eventtap.event.newKeyEvent({}, "space", true) :post(fApp)
    hs.eventtap.event.newKeyEvent({}, "space", false):post(fApp)

    hs.timer.doAfter(0.08, function()
      normalizeViCursor()
      showBlockCursor()
    end)
  end)
end

-- ── viWordBack ────────────────────────────────────────────────────────────────
-- b: move to first letter of previous/current word.
-- Two word classes: "letter" = [%w_]  "symbol" = non-blank non-letter.
function viWordBack()
  -- Browser fallback: AXStringForRange unavailable — use opt+left.
  if _AX_LINE_SKIP_APPS[_focusedBundleId] then
    local bSys = hs.axuielement.systemWideElement()
    local bEl  = bSys and bSys:attributeValue("AXFocusedUIElement")
    local preSel = bEl  and bEl:attributeValue("AXSelectedTextRange")
    local prePo  = preSel and preSel.location
    hs.eventtap.keyStroke({"alt"}, "left", 0)
    hs.timer.doAfter(0.05, function()
      local postSel = bEl and bEl:attributeValue("AXSelectedTextRange")
      local postPo  = postSel and postSel.location
      if prePo and postPo and (prePo - postPo) > 1 then
        hs.eventtap.keyStroke({}, "right", 0)
      end
      hs.timer.doAfter(0.03, function() normalizeViCursor(); showBlockCursor() end)
    end)
    return
  end

  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")

  if el and sel then
    local N = sel.location - 1

    local function ctype(p)
      if p < 0 then return "none" end
      local c = el:parameterizedAttributeValue("AXStringForRange", {location=p, length=1})
      if not c or c == "" then return "none" end
      if c:match("[%w_]")       then return "letter" end
      if c:match("[ \t\n\r]")   then return "space"  end
      return "symbol"
    end

    local bt = ctype(N)
    local pt = ctype(N - 1)
    local atStart = (N == 0) or (pt ~= bt) or (bt == "space")

    local target
    if bt == "space" or bt == "none" then
      local p = N - 1
      while p >= 0 and ctype(p) == "space" do p = p - 1 end
      if p < 0 then return end
      local wt = ctype(p)
      while p > 0 and ctype(p-1) == wt do p = p - 1 end
      target = p
    elseif atStart then
      local p = N - 1
      while p >= 0 and ctype(p) == "space" do p = p - 1 end
      if p < 0 then return end
      local wt = ctype(p)
      while p > 0 and ctype(p-1) == wt do p = p - 1 end
      target = p
    else
      local p = N
      while p > 0 and ctype(p-1) == bt do p = p - 1 end
      target = p
    end

    -- Right-edge model: cursor at target+1 → block on char target ✓
    local ok = el:setAttributeValue("AXSelectedTextRange",
                 {location = target + 1, length = 0})
    if ok then return end
  end

  -- Fallback (AX write unsupported)
  hs.eventtap.keyStroke({"alt"}, "left", 200)
end
