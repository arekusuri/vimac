-- commands/cmd_b.lua — vim `b`: move to first letter of previous/current word.
--
-- Word classes (matching real vim small-word motion):
--   "letter"  = [%w_]  (alphanumeric + underscore)
--   "symbol"  = any non-blank that isn't a letter (=, (, ), !, *, …)
--   "space"   = whitespace separator (never a word destination)
--
-- Rules (same as vim):
--   · In the middle of a word → jump to START of current word
--   · At the start of a word  → skip whitespace backward, jump to START of previous word
-- Both letter-runs AND symbol-runs count as words.

function viWordBack()
  -- ── Browser fallback ─────────────────────────────────────────────────────
  -- AXStringForRange is unavailable in Chrome/Firefox/Edge/Google Docs.
  -- Use option+left (macOS word-back), then nudge right by 1 if the jump
  -- crossed more than 1 char so the block lands on the first letter
  -- (not the char before it, which is where macOS leaves the cursor).
  if _AX_LINE_SKIP_APPS[_focusedBundleId] then
    local bSys   = hs.axuielement.systemWideElement()
    local bEl    = bSys and bSys:attributeValue("AXFocusedUIElement")
    local preSel = bEl  and bEl:attributeValue("AXSelectedTextRange")
    local prePo  = preSel and preSel.location
    hs.eventtap.keyStroke({"alt"}, "left", 0)
    hs.timer.doAfter(0.05, function()
      local postSel = bEl and bEl:attributeValue("AXSelectedTextRange")
      local postPo  = postSel and postSel.location
      -- Moved > 1: landed before a multi-char word → nudge right to first letter.
      -- Moved = 1: single-char "word" (e.g. `(`) — already on correct char.
      if prePo and postPo and (prePo - postPo) > 1 then
        hs.eventtap.keyStroke({}, "right", 0)
      end
      hs.timer.doAfter(0.03, function() normalizeViCursor(); showBlockCursor() end)
    end)
    return
  end

  -- ── AX path (native text apps, VS Code, terminals) ───────────────────────
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")

  if el and sel then
    local N = sel.location - 1   -- right-edge model: block char is BEFORE cursor

    local bt = axCtype(el, N)
    local pt = axCtype(el, N - 1)
    -- Block is at word-start when the char before it is a different class.
    local atStart = (N == 0) or (pt ~= bt) or (bt == "space")

    local target
    if bt == "space" or bt == "none" then
      -- On whitespace: skip whitespace, then walk to start of previous word.
      local p = N - 1
      while p >= 0 and axCtype(el, p) == "space" do p = p - 1 end
      if p < 0 then return end
      local wt = axCtype(el, p)
      while p > 0 and axCtype(el, p-1) == wt do p = p - 1 end
      target = p
    elseif atStart then
      -- At start of word: jump to START of PREVIOUS word.
      local p = N - 1
      while p >= 0 and axCtype(el, p) == "space" do p = p - 1 end
      if p < 0 then return end
      local wt = axCtype(el, p)
      while p > 0 and axCtype(el, p-1) == wt do p = p - 1 end
      target = p
    else
      -- In middle of word: jump to START of current word.
      local p = N
      while p > 0 and axCtype(el, p-1) == bt do p = p - 1 end
      target = p
    end

    -- Right-edge model: cursor at target+1 → block on char target ✓
    local ok = el:setAttributeValue("AXSelectedTextRange",
                 {location = target + 1, length = 0})
    if ok then return end
  end

  -- Fallback: AX write unsupported (Chrome/Electron) — use OS word-back.
  hs.eventtap.keyStroke({"alt"}, "left", 200)
end

-- ── viVisualWordBack ──────────────────────────────────────────────────────────
-- b in visual mode: extend selection backward to start of previous/current word,
-- always keeping the original block char (_visualAnchor) inside the selection.
--
-- Why not just shift+option+left?
--   viEnterVisual() sets {location=N, length=1} — a forward selection with anchor
--   at N (left edge of block char). When shift+option+left jumps the active end
--   from N+1 past N, macOS reverses the anchor, yielding "abc" instead of "abcd".
--   This function uses AX directly so the anchor is never lost.
function viVisualWordBack()
  -- Browser fallback: AX char reads unavailable for word-scanning.
  -- Use option+left (jump to word start without selection), then
  -- extend selection from word start to anchorRight via AX write.
  if _AX_LINE_SKIP_APPS[_focusedBundleId] then
    local bSys = hs.axuielement.systemWideElement()
    local bEl  = bSys and bSys:attributeValue("AXFocusedUIElement")
    if not bEl then return end
    hs.eventtap.keyStroke({"alt"}, "left", 0)  -- move cursor to word start (no selection)
    hs.timer.doAfter(0.06, function()
      local newSel = bEl:attributeValue("AXSelectedTextRange")
      if not newSel then return end
      local wordStart = newSel.location
      local anchorRight = (_visualAnchor ~= nil) and (_visualAnchor + 1) or (wordStart + 1)
      if wordStart < anchorRight then
        bEl:setAttributeValue("AXSelectedTextRange",
          {location = wordStart, length = anchorRight - wordStart})
      end
    end)
    return
  end

  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) then
    hs.eventtap.keyStroke({"shift","alt"}, "left", 0)
    return
  end

  -- The left edge of the current selection is the active (moving) cursor.
  -- Word-back starts FROM that position (the char at sel.location).
  local N = sel.location

  local bt = axCtype(el, N)
  local pt = axCtype(el, N - 1)
  local atStart = (N == 0) or (pt ~= bt) or (bt == "space")

  local target
  if bt == "space" or bt == "none" then
    local p = N - 1
    while p >= 0 and axCtype(el, p) == "space" do p = p - 1 end
    if p < 0 then target = 0
    else
      local wt = axCtype(el, p)
      while p > 0 and axCtype(el, p-1) == wt do p = p - 1 end
      target = p
    end
  elseif atStart then
    local p = N - 1
    while p >= 0 and axCtype(el, p) == "space" do p = p - 1 end
    if p < 0 then target = 0
    else
      local wt = axCtype(el, p)
      while p > 0 and axCtype(el, p-1) == wt do p = p - 1 end
      target = p
    end
  else
    local p = N
    while p > 0 and axCtype(el, p-1) == bt do p = p - 1 end
    target = p
  end

  -- Anchor right edge = one past the original block char.
  -- The selection must always span from target to anchorRight so the
  -- block char is always included regardless of how far back b jumps.
  local anchorRight = (_visualAnchor ~= nil) and (_visualAnchor + 1) or (sel.location + sel.length)
  if target < anchorRight then
    el:setAttributeValue("AXSelectedTextRange",
      {location = target, length = anchorRight - target})
  end
end
