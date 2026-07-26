-- eol_guard.lua — EOL guard (l/h can't cross line boundaries) + up/down redraw tap

-- ── _eolGuard ─────────────────────────────────────────────────────────────────
-- In vim, `l` never moves to the next line and `h` never moves to the previous.
-- We intercept right_arrow/left_arrow in normal mode and swallow them when the
-- adjacent character is on a different visual row.
-- IMPORTANT: stored in a global — anonymous eventtaps get GC'd.
_eolGuard = hs.eventtap.new({hs.eventtap.event.types.keyDown}, function(e)
  if not _inVimMode then return false end

  local code    = e:getKeyCode()
  local isRight = (code == hs.keycodes.map["right"])
  local isLeft  = (code == hs.keycodes.map["left"])
  if not isRight and not isLeft then return false end

  -- Only guard bare arrow keys — shift/cmd/alt combos must pass through.
  local f = e:getFlags()
  if f["shift"] or f["cmd"] or f["alt"] or f["ctrl"] then return false end

  -- Browser path (Chrome, Firefox, Edge): AXBoundsForRange is unreliable.
  -- Use AXStringForRange to peek at the adjacent character instead.
  -- If that also returns nil (Google Docs canvas) we pass through.
  if _AX_LINE_SKIP_APPS[_focusedBundleId] then
    local bSys = hs.axuielement.systemWideElement()
    local bEl  = bSys and bSys:attributeValue("AXFocusedUIElement")
    local bSel = bEl  and bEl:attributeValue("AXSelectedTextRange")
    if bEl and bSel then
      local bPos = bSel.location
      if isRight then
        -- Block l only if we can positively identify a newline at the next pos.
        -- ch == nil → Google Docs canvas (AXStringForRange unavailable) → let through.
        local ch = bEl:parameterizedAttributeValue("AXStringForRange",
                     {location = bPos, length = 1})
        if ch == "\n" or ch == "\r" then return true end
      end
      if isLeft then
        -- Don't use bPos <= 1 as an early-return: Google Docs canvas reports
        -- location=0 even when the cursor is mid-document, so that check would
        -- swallow every h press.  Only block when AXStringForRange positively
        -- identifies a newline; if it returns nil (canvas), let through.
        if bPos >= 2 then
          local ch = bEl:parameterizedAttributeValue("AXStringForRange",
                       {location = bPos - 2, length = 1})
          if ch == "\n" or ch == "\r" then return true end
          -- ch == nil → can't determine (Google Docs canvas) → let through
        end
        -- bPos == 0 or 1 → canvas app reporting no selection; let through.
      end
    end
    scheduleCursorRedraw(40)
    return false
  end

  -- Let internally-generated right events (normalizeViCursor) pass through.
  if isRight and _skipNextRight > 0 then
    _skipNextRight = _skipNextRight - 1
    return false
  end

  local sys = hs.axuielement.systemWideElement()
  if not sys then return false end
  local el = sys:attributeValue("AXFocusedUIElement")
  if not el then return false end
  local sel = el:attributeValue("AXSelectedTextRange")
  if not sel then return false end
  local pos = sel.location

  local function bOf(n)
    if n < 0 then return nil end
    return el:parameterizedAttributeValue("AXBoundsForRange", {location=n, length=1})
  end

  if isRight then
    -- l: block if the NEW block char (pos) is newline or on different row.
    -- Right-edge model: current block = pos-1, new block after l = pos.
    local bCur  = bOf(pos - 1)
    local bNext = bOf(pos)
    if bNext and (bNext.w <= 1 or bNext.h <= 2) then return true end
    if bNext and bCur then
      if math.abs(bNext.y - bCur.y) > (bCur.h or 16) * 0.3 then return true end
    end
  end

  if isLeft then
    -- h: block if the NEW block char (pos-2) is on a different line.
    -- Right-edge model: current block = pos-1, new block after h = pos-2.
    if pos <= 1 then return true end
    local bCur  = bOf(pos - 1)
    local bPrev = bOf(pos - 2)

    -- \n at end-of-line: treat width<=1 or height<=2 as a newline sentinel.
    if bPrev and (bPrev.w <= 1 or bPrev.h <= 2) then return true end

    if bCur and not bPrev then return true end
    if bCur and bPrev then
      if math.abs(bPrev.y - bCur.y) > (bCur.h or 16) * 0.3 then return true end
    end

    -- AXStringForRange fallback: catch \n whose bounds look identical to a real char.
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=pos-2, length=1})
    if ch == "\n" or ch == "\r" then return true end
  end

  -- Key passes through → schedule a fast block cursor redraw.
  scheduleCursorRedraw(40)
  return false
end)
_eolGuard:start()

-- ── _upDownTap ────────────────────────────────────────────────────────────────
-- j/k are remapped by Karabiner to up/down arrows; schedule a block-cursor
-- redraw after each one so j/k feel as snappy as h/l without extra AX polling.
_upDownTap = hs.eventtap.new({hs.eventtap.event.types.keyDown}, function(e)
  if not _inVimMode then return false end
  local code = e:getKeyCode()
  local isUD  = (code == hs.keycodes.map["up"]) or (code == hs.keycodes.map["down"])
  if not isUD then return false end
  local f = e:getFlags()
  if f["shift"] or f["cmd"] or f["alt"] or f["ctrl"] then return false end
  scheduleCursorRedraw(60)  -- slightly longer delay: vertical move needs scroll settle
  return false
end)
_upDownTap:start()
