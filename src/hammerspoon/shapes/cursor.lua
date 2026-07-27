-- shapes/cursor.lua — block cursor overlay + cursor normalisation
-- Draws a hollow blue rectangle over the character under the vim block cursor.
-- Primary path: macOS Accessibility API (native apps, VS Code, Terminal…).
-- Fallback:     pulsing blue dot at last mouse position (Sublime, Chrome, etc.).

local _blockCursor        = nil
local _blockCursorTimer   = nil
local _fallbackRetryCount = 0
local _cursorMoveTimer    = nil

local _padT = 5   -- extra pixels above (taller toward top)
local _padB = 2   -- extra pixels below
local _padR = 2   -- extra pixels to the right

-- ── normalizeViCursor ─────────────────────────────────────────────────────────
-- One-time snap when entering NORMAL mode.
-- Ensures the macOS cursor is at the RIGHT edge of the block char (pos = blockChar+1).
-- Three progressively broader detection paths; key-event fallback when AX write fails.
function normalizeViCursor()
  local sys = hs.axuielement.systemWideElement()
  if not sys then return end
  local el = sys:attributeValue("AXFocusedUIElement")
  if not el then return end
  local sel = el:attributeValue("AXSelectedTextRange")
  if not sel then return end
  local pos = sel.location

  -- If entering normal mode with an active selection (e.g. after * / ? / n find
  -- result), collapse it so the block lands on the FIRST selected character.
  -- Right-edge model: block on char N requires cursor at N+1.
  if sel.length > 0 then
    pos = sel.location + 1
    pcall(el.setAttributeValue, el, "AXSelectedTextRange", {location=pos, length=0})
  end

  local function isVis(n)
    if n < 0 then return false end
    local b = el:parameterizedAttributeValue("AXBoundsForRange", {location=n, length=1})
    return b and b.h > 2
  end

  local function applyDelta(delta)
    if delta == 0 then return end
    local newPos = pos + delta
    -- Try AX write first. If it raises → fall back to key event.
    -- IMPORTANT: do NOT fall back when write didn't error — AX writes are async;
    -- reading immediately after can return a stale value, causing double-move bugs.
    local writeOk = pcall(el.setAttributeValue, el, "AXSelectedTextRange",
                          {location=newPos, length=0})
    if writeOk then return end
    if delta > 0 then internalRight()
    else hs.eventtap.keyStroke({}, "left", 500) end
  end

  -- Empty-line guard: if pos is at a \n with nothing before it on the line, leave alone.
  local function isEmptyLine()
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=pos, length=1})
    if ch ~= "\n" and ch ~= "\r" and ch ~= nil then return false end
    if pos == 0 then return true end
    local prev = el:parameterizedAttributeValue("AXStringForRange", {location=pos-1, length=1})
    return prev == "\n" or prev == "\r" or prev == nil
  end

  if isEmptyLine() then
    -- Cursor is at P (start of empty line, on the \n char). Move to P+1 so
    -- viEnterInsert() can safely subtract 1 and land back on this same line.
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=pos, length=1})
    if ch == "\n" or ch == "\r" then applyDelta(1) end
    return
  end

  -- ── Path 1: AXLineForIndex — native apps (TextEdit, Terminal…) ──────────────
  local _MAX_LINE = 500
  local lineNum = (not _skipAXLinePath()) and
                  el:parameterizedAttributeValue("AXLineForIndex", pos)
  if lineNum ~= nil then
    local lr = el:parameterizedAttributeValue("AXRangeForLine", lineNum)
    if lr and lr.length <= _MAX_LINE then
      local ls = lr.location
      local le = ls + lr.length
      if pos < ls or pos > le then
        -- fall-through to Path 2/3
      elseif le - ls <= 1 then
        applyDelta(ls + 1 - pos)  -- empty line: place cursor at right edge of \n
        return
      else
        local lastVis = le - 1
        local scanned = 0
        while lastVis > ls and not isVis(lastVis) and scanned < 50 do
          lastVis = lastVis - 1; scanned = scanned + 1
        end
        if pos < ls + 1 then applyDelta(ls + 1 - pos)
        elseif pos > lastVis + 1 then applyDelta(lastVis + 1 - pos) end
        return
      end
    end
  end

  -- ── Path 2: AXStringForRange — right-edge model ───────────────────────────
  local prevStr = pos > 0 and
    el:parameterizedAttributeValue("AXStringForRange", {location = pos-1, length = 1})
  if pos == 0 or prevStr == "\n" or prevStr == "\r" or prevStr == nil or prevStr == "" then
    local nextStr = el:parameterizedAttributeValue("AXStringForRange", {location = pos, length = 1})
    if nextStr and nextStr ~= "" then
      applyDelta(1)    -- regular char or \n: right edge of that char
    else
      applyDelta(-1)   -- end of document: retreat to last visible char
    end
    return
  end

  -- ── Path 3: bounds check ──────────────────────────────────────────────────
  local bPrev = pos > 0 and
    el:parameterizedAttributeValue("AXBoundsForRange", {location = pos-1, length = 1})
  if not bPrev or (type(bPrev) == "table" and bPrev.h <= 2) then
    local bNext = el:parameterizedAttributeValue("AXBoundsForRange", {location = pos, length = 1})
    if bNext and bNext.h > 2 then
      applyDelta(1)
    elseif bPrev == false then
      applyDelta(1)
    elseif type(bPrev) == "table" then
      applyDelta(-1)
    end
  end
end

-- ── getCaretBounds ────────────────────────────────────────────────────────────
-- Returns screen bounds for the character the vim block covers.
-- NEVER moves the insertion point — drawing only.
local function getCaretBounds()
  local sys = hs.axuielement.systemWideElement()
  if not sys then return nil end
  local el = sys:attributeValue("AXFocusedUIElement")
  if not el then return nil end

  local selRange = el:attributeValue("AXSelectedTextRange")
  if not selRange then return nil end
  local pos = selRange.location

  local function charBounds(n)
    if n < 0 then return nil end
    local b = el:parameterizedAttributeValue("AXBoundsForRange", {location=n, length=1})
    if b and b.h > 2 then return b end
    return nil
  end

  -- ── Line-aware path ───────────────────────────────────────────────────────
  local _MAX_LINE = 500
  local lineNum = (not _skipAXLinePath()) and
                  el:parameterizedAttributeValue("AXLineForIndex", pos)
  if lineNum then
    local lr = el:parameterizedAttributeValue("AXRangeForLine", lineNum)
    if lr and lr.length <= _MAX_LINE then
      local ls = lr.location
      local le = ls + lr.length
      local lastVis = le - 1
      local scanned = 0
      while lastVis > ls and not charBounds(lastVis) and scanned < 50 do
        lastVis = lastVis - 1; scanned = scanned + 1
      end
      local charIdx = math.min(pos - 1, lastVis)
      charIdx = math.max(charIdx, ls)
      local b = charBounds(charIdx)
      if b then return b end
    end
  end

  -- ── Fallback A ────────────────────────────────────────────────────────────
  local b = charBounds(pos - 1)
  if b then return b end
  b = charBounds(pos - 2)
  if b then return b end
  b = charBounds(pos)
  if b then return b end

  -- ── Fallback B: raw insertion-point bounds ────────────────────────────────
  return el:parameterizedAttributeValue("AXBoundsForRange", selRange)
end

-- ── drawBlock ─────────────────────────────────────────────────────────────────
local function drawBlock(b)
  local h = math.max(b.h, 15) + _padT + _padB
  local w = ((b.w > 2) and b.w or math.floor(h * 0.60)) + _padR
  local y = b.y - _padT

  if not _blockCursor then
    _blockCursor = hs.canvas.new({ x = b.x, y = y, w = w, h = h })
    _blockCursor:appendElements({
      type             = "rectangle",
      frame            = { x = "0%", y = "0%", w = "100%", h = "100%" },
      fillColor        = { red = 0.0, green = 0.4, blue = 1.0, alpha = 0.35 },
      strokeColor      = { red = 0.0, green = 0.4, blue = 1.0, alpha = 1.0 },
      strokeWidth      = 2,
      roundedRectRadii = { xRadius = 1, yRadius = 1 },
    })
    _blockCursor:appendElements({
      type        = "segments",
      coordinates = { { x = "100%", y = "0%" }, { x = "100%", y = "100%" } },
      strokeColor = { red = 0.0, green = 0.4, blue = 1.0, alpha = 1.0 },
      strokeWidth = 7,
    })
    _blockCursor:level(hs.canvas.windowLevels.overlay)
    _blockCursor:show()
  else
    _blockCursor:frame({ x = b.x, y = y, w = w, h = h })
  end
end

-- ── updateBlockCursor ─────────────────────────────────────────────────────────
local function updateBlockCursor()
  if not _blockCursor then return end
  if _usingFallback then
    -- Periodically attempt to escape fallback (AX may become available after a delay).
    _fallbackRetryCount = (_fallbackRetryCount or 0) + 1
    if _fallbackRetryCount % 2 ~= 0 then return end  -- retry every ~600 ms
    local ok2, b2 = pcall(getCaretBounds)
    if ok2 and b2 and b2.h > 0 then
      showBlockCursor()
    end
    return
  end
  local ok, b = pcall(getCaretBounds)
  if ok and b and b.h > 0 then drawBlock(b) end
end

-- ── scheduleCursorRedraw ──────────────────────────────────────────────────────
-- Lightweight "cursor moved" nudge.  Called from EOL guard after arrow keys.
function scheduleCursorRedraw(delayMs)
  if not _inVimMode then return end
  if _cursorMoveTimer then _cursorMoveTimer:stop() end
  _cursorMoveTimer = hs.timer.doAfter((delayMs or 40) / 1000, function()
    _cursorMoveTimer = nil
    if not _inVimMode then return end
    updateBlockCursor()
  end)
end

-- ── showBlockCursor ───────────────────────────────────────────────────────────
function showBlockCursor()
  if _blockCursorTimer then _blockCursorTimer:stop() end
  if _blockCursor then _blockCursor:hide(); _blockCursor:delete() end
  _blockCursor = nil; _blockCursorTimer = nil; _usingFallback = false

  local ok, b = pcall(getCaretBounds)
  if ok and b and b.h > 0 then
    drawBlock(b)
    -- 300 ms safety-net poll (catches mouse clicks, programmatic moves).
    _blockCursorTimer = hs.timer.doEvery(0.3, updateBlockCursor)
  else
    -- Fallback: pulsing blue dot at last mouse position
    _usingFallback = true
    local mp = hs.mouse.absolutePosition()
    local sz = 12
    local canvas = hs.canvas.new({ x = mp.x - sz/2, y = mp.y - sz, w = sz, h = sz })
    canvas:appendElements({
      type        = "circle",
      fillColor   = { red = 0.0, green = 0.4, blue = 1.0, alpha = 0.9 },
      strokeColor = { red = 0.0, green = 0.4, blue = 1.0, alpha = 1.0 },
      strokeWidth = 1.5,
    })
    canvas:level(hs.canvas.windowLevels.overlay)
    canvas:show()
    _blockCursor = canvas
    local phase = 0
    _blockCursorTimer = hs.timer.doEvery(0.08, function()
      if not _blockCursor then return end
      phase = phase + 0.18
      local a = 0.55 + 0.35 * math.sin(phase)
      _blockCursor:elementAttribute(1, "fillColor",
        { red = 0.2, green = 0.9, blue = 0.2, alpha = a })
    end)
  end
end

-- ── hideBlockCursor ───────────────────────────────────────────────────────────
function hideBlockCursor()
  if _blockCursorTimer then _blockCursorTimer:stop(); _blockCursorTimer = nil end
  if _blockCursor then _blockCursor:hide(); _blockCursor:delete(); _blockCursor = nil end
  _usingFallback = false
end

-- ── viNudgeCursor ─────────────────────────────────────────────────────────────
-- Public wrapper: re-normalize after undo/redo/any op that leaves cursor at left edge.
function viNudgeCursor()
  hs.timer.doAfter(0.07, function()
    normalizeViCursor()
  end)
end
