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
  vlog("WB start loc=" .. tostring(
    (function()
      local s=hs.axuielement.systemWideElement()
      local e=s and s:attributeValue("AXFocusedUIElement")
      local r=e and e:attributeValue("AXSelectedTextRange")
      return r and r.location
    end)()
  ) .. " app=" .. tostring(_focusedBundleId))

  -- ── AX char-scan path ─────────────────────────────────────────────────────
  -- Try AXStringForRange first regardless of app (even Chrome).
  -- _AX_LINE_SKIP_APPS only affects AXLineForIndex; AXStringForRange often works
  -- in those apps too.  We detect failure by bt=="none" with a valid position.
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")

  if el and sel then
    local N = sel.location - 1   -- right-edge model: block char is before cursor

    local bt = axCtype(el, N)
    -- "none" with N > 0 means AXStringForRange is unavailable → skip to OS fallback
    if bt ~= "none" or N <= 0 then
      local pt = axCtype(el, N - 1)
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

      vlog("WB N=" .. tostring(N) .. " bt=" .. tostring(bt) .. " atStart=" .. tostring(atStart) .. " target=" .. tostring(target))
      -- Right-edge model: cursor at target+1 → block on char target ✓
      local ok = pcall(el.setAttributeValue, el, "AXSelectedTextRange",
                       {location = target + 1, length = 0})
      vlog("WB AX write ok=" .. tostring(ok))
      if ok then
        -- Read back to check if the app honoured the write (some normalise to target).
        hs.timer.doAfter(0.06, function()
          local s2 = el:attributeValue("AXSelectedTextRange")
          local actual = s2 and s2.location
          vlog("WB readback loc=" .. tostring(actual) .. " expected=" .. tostring(target+1))
          if actual == target then
            -- App reset cursor to left-edge; nudge to right-edge.
            internalRight()
            hs.timer.doAfter(0.04, function() showBlockCursor() end)
          else
            showBlockCursor()
          end
        end)
        return
      end
    end
  end

  -- ── OS fallback ───────────────────────────────────────────────────────────
  -- AXStringForRange unavailable or AX write failed.
  -- option+left lands at the LEFT edge of the word-start char.
  -- Nudge right to right-edge so block covers the first letter.
  vlog("WB fallback: option+left + nudge")
  local fbEl = el  -- capture for timer closure
  local fbPre = sel and sel.location
  hs.eventtap.keyStroke({"alt"}, "left", 200)
  hs.timer.doAfter(0.08, function()
    local s3 = fbEl and fbEl:attributeValue("AXSelectedTextRange")
    local fbPost = s3 and s3.location
    vlog("WB fallback: pre=" .. tostring(fbPre) .. " post=" .. tostring(fbPost))
    internalRight()
    hs.timer.doAfter(0.04, function()
      local s4 = fbEl and fbEl:attributeValue("AXSelectedTextRange")
      vlog("WB fallback: after nudge loc=" .. tostring(s4 and s4.location))
      showBlockCursor()
    end)
  end)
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
  -- Try AX char scan first regardless of app (same reasoning as viWordBack).
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")

  if el and sel then
    local N = sel.location  -- visual: left edge of selection is the active cursor

    local bt = axCtype(el, N)
    -- "none" with N > 0 → AXStringForRange unavailable → skip to OS fallback
    if bt ~= "none" or N == 0 then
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
      local anchorRight = (_visualAnchor ~= nil) and (_visualAnchor + 1) or (sel.location + sel.length)
      if target < anchorRight then
        local ok = pcall(el.setAttributeValue, el, "AXSelectedTextRange",
                         {location = target, length = anchorRight - target})
        if ok then return end
      else
        return  -- already at or past anchor; nothing to do
      end
    end
  end

  -- OS fallback: AXStringForRange unavailable or AX write failed.
  -- Move cursor to word start without selection, then extend via AX write.
  if not el then return end
  hs.eventtap.keyStroke({"alt"}, "left", 0)
  hs.timer.doAfter(0.06, function()
    local newSel = el:attributeValue("AXSelectedTextRange")
    if not newSel then return end
    local wordStart = newSel.location
    local anchorRight = (_visualAnchor ~= nil) and (_visualAnchor + 1) or (wordStart + 1)
    if wordStart < anchorRight then
      el:setAttributeValue("AXSelectedTextRange",
        {location = wordStart, length = anchorRight - wordStart})
    end
  end)
end
