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

-- ── AX reliability probe ──────────────────────────────────────────────────────
-- AXBoundsForRange and AXSelectedTextRange writes share the same app-side AX
-- implementation.  If bounds queries fail (square can't display), AX writes are
-- unreliable too — the app may silently ignore them or return stale cached values.
-- Use a quick bounds probe to decide which code path to take.
local function _axIsReliable(el, pos)
  if not el then return false end
  local p = (pos and pos > 0) and (pos - 1) or 0
  local b = el:parameterizedAttributeValue("AXBoundsForRange", {location=p, length=1})
  return type(b) == "table" and b.h > 2
end

function viWordBack()
  vlog("WB start loc=" .. tostring(
    (function()
      local s=hs.axuielement.systemWideElement()
      local e=s and s:attributeValue("AXFocusedUIElement")
      local r=e and e:attributeValue("AXSelectedTextRange")
      return r and r.location
    end)()
  ) .. " app=" .. tostring(_focusedBundleId))

  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")

  -- ── AX char-scan path ─────────────────────────────────────────────────────
  -- Only attempted when AX is proven reliable (AXBoundsForRange works at the
  -- cursor position).  Skipped entirely for apps where the square can't display.
  if el and sel and _axIsReliable(el, sel.location) then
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
        -- Readback: some apps normalize to left-edge (actual == target).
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
  -- Used when: AX unreliable (square can't display), AXStringForRange unavailable,
  -- or AX write threw a hard error.
  -- option+left lands at the LEFT edge of the word-start char.
  -- Nudge right to right-edge so the block covers the first letter.
  vlog("WB fallback: option+left + nudge")
  hs.eventtap.keyStroke({"alt"}, "left", 200)
  hs.timer.doAfter(0.08, function()
    internalRight()
    hs.timer.doAfter(0.04, function() showBlockCursor() end)
  end)
end

-- ── viVisualWordBack ──────────────────────────────────────────────────────────
-- b in visual mode: extend selection backward to start of previous/current word,
-- always keeping the original block char (_visualAnchor) inside the selection.
--
-- Why not always use shift+option+left?
--   viEnterVisual() sets {location=N, length=1} — a forward selection with anchor
--   at N (left edge of block char). When shift+option+left jumps the active end
--   from N+1 past N, macOS reverses the anchor, yielding "abc" instead of "abcd".
--   The AX path avoids this by writing the selection directly.
--   When AX is unreliable, shift+option+left is used as the best available fallback.
function viVisualWordBack()
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")

  -- ── AX char-scan path (reliable AX only) ─────────────────────────────────
  if el and sel and _axIsReliable(el, sel.location) then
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

  -- ── OS fallback ───────────────────────────────────────────────────────────
  -- shift+option+left natively extends the selection one word backward.
  -- Used when AX is unreliable or AXStringForRange is unavailable.
  if not el then return end
  hs.eventtap.keyStroke({"alt", "shift"}, "left", 0)
end
