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
--
-- Each public function (viWordBack / viVisualWordBack) has two fully separate
-- implementations:
--   _AX   path — used when AXBoundsForRange works (square can show).
--                Reads char types via AX, writes AXSelectedTextRange directly.
--   _FB   path — used when AX is unreliable (Google Docs, some Electron apps).
--                Delegates entirely to OS key events; no AX reads or writes.
-- The dispatcher (viWordBack / viVisualWordBack) does nothing but probe and route.

-- ── AX reliability probe ──────────────────────────────────────────────────────
-- AXBoundsForRange and AXSelectedTextRange writes share the same app-side AX
-- implementation.  If bounds queries fail (square can't display), AX writes are
-- unreliable too.  A quick bounds probe decides which path to take.
local function _axIsReliable(el, pos)
  if not el then return false end
  local p = (pos and pos > 0) and (pos - 1) or 0
  local b = el:parameterizedAttributeValue("AXBoundsForRange", {location=p, length=1})
  return type(b) == "table" and b.h > 2
end

-- ══════════════════════════════════════════════════════════════════════════════
-- viWordBack — normal mode `b`
-- ══════════════════════════════════════════════════════════════════════════════

-- ── AX path (square CAN show) ─────────────────────────────────────────────────
-- Reads character types via AXStringForRange, computes the exact target index,
-- and writes AXSelectedTextRange directly.  The readback step handles apps that
-- normalize the cursor to left-edge after an AX write.
local function _viWordBackAX(el, sel)
  local N = sel.location - 1   -- right-edge model: block char is before cursor

  local bt = axCtype(el, N)
  -- "none" with N > 0 means AXStringForRange is unavailable → cannot scan
  if bt == "none" and N > 0 then return false end

  local pt = axCtype(el, N - 1)
  local atStart = (N == 0) or (pt ~= bt) or (bt == "space")

  local target
  if bt == "space" or bt == "none" then
    -- On whitespace / start of doc: skip whitespace backward, then to word start.
    local p = N - 1
    while p >= 0 and axCtype(el, p) == "space" do p = p - 1 end
    if p < 0 then return true end   -- already at document start; nothing to do
    local wt = axCtype(el, p)
    while p > 0 and axCtype(el, p-1) == wt do p = p - 1 end
    target = p
  elseif atStart then
    -- At start of word: skip whitespace, jump to start of previous word.
    local p = N - 1
    while p >= 0 and axCtype(el, p) == "space" do p = p - 1 end
    if p < 0 then return true end
    local wt = axCtype(el, p)
    while p > 0 and axCtype(el, p-1) == wt do p = p - 1 end
    target = p
  else
    -- In middle of word: jump to start of current word.
    local p = N
    while p > 0 and axCtype(el, p-1) == bt do p = p - 1 end
    target = p
  end

  vlog("WB-AX N=" .. N .. " bt=" .. bt .. " atStart=" .. tostring(atStart) .. " target=" .. target)

  -- Right-edge model: cursor at target+1 → block covers char at target.
  local ok = pcall(el.setAttributeValue, el, "AXSelectedTextRange",
                   {location = target + 1, length = 0})
  vlog("WB-AX write ok=" .. tostring(ok))
  if not ok then return false end

  -- Readback: some apps normalize the cursor to left-edge (actual == target).
  hs.timer.doAfter(0.06, function()
    local s2 = el:attributeValue("AXSelectedTextRange")
    local actual = s2 and s2.location
    vlog("WB-AX readback actual=" .. tostring(actual) .. " expected=" .. (target+1))
    if actual == target then
      -- App reset to left-edge; nudge one right to restore right-edge.
      internalRight()
      hs.timer.doAfter(0.04, function() showBlockCursor() end)
    else
      showBlockCursor()
    end
  end)
  return true
end

-- ── OS fallback (square CANNOT show) ─────────────────────────────────────────
-- Used for apps where AXBoundsForRange fails (Google Docs, some Electron apps).
-- option+left lands the insertion caret at the LEFT edge of the first letter
-- of the previous/current word — exactly where the user expects `b` to land.
-- No right-edge nudge: there is no square to position, and the nudge would
-- place the caret between the first and second letter instead.
local function _viWordBackFallback()
  vlog("WB-FB: option+left")
  hs.eventtap.keyStroke({"alt"}, "left", 200)
end

-- ── Dispatcher ────────────────────────────────────────────────────────────────
function viWordBack()
  vlog("WB start app=" .. tostring(_focusedBundleId))
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")

  if el and sel and _axIsReliable(el, sel.location) then
    local handled = _viWordBackAX(el, sel)
    if handled then return end
  end
  _viWordBackFallback()
end

-- ══════════════════════════════════════════════════════════════════════════════
-- viVisualWordBack — visual mode `b`
-- ══════════════════════════════════════════════════════════════════════════════
-- Extends the visual selection backward to the start of the previous/current
-- word, always keeping _visualAnchor inside the selection.
--
-- Why not always use shift+option+left?
--   viEnterVisual() sets {location=N, length=1} — a forward selection with
--   anchor at N.  When shift+option+left jumps the active end from N+1 past N,
--   macOS reverses the anchor, yielding the wrong selection direction.
--   The AX path avoids this by writing the selection rect directly.
--   When AX is unreliable, shift+option+left is the best available fallback.

-- ── AX path (square CAN show) ─────────────────────────────────────────────────
local function _viVisualWordBackAX(el, sel)
  local N = sel.location   -- visual: left edge of selection = active cursor end

  local bt = axCtype(el, N)
  -- "none" with N > 0 → AXStringForRange unavailable → cannot scan
  if bt == "none" and N > 0 then return false end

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

  -- Anchor right edge: one past the original block char.
  local anchorRight = (_visualAnchor ~= nil) and (_visualAnchor + 1)
                      or (sel.location + sel.length)
  if target >= anchorRight then return true end   -- already at/past anchor

  local ok = pcall(el.setAttributeValue, el, "AXSelectedTextRange",
                   {location = target, length = anchorRight - target})
  return ok
end

-- ── OS fallback (square CANNOT show) ─────────────────────────────────────────
-- shift+option+left natively extends the selection one word backward.
-- The anchor-reversal issue described above can occur, but there is no
-- reliable AX-free way to avoid it in apps where AX writes don't work.
local function _viVisualWordBackFallback()
  vlog("VWB-FB: shift+option+left")
  hs.eventtap.keyStroke({"alt", "shift"}, "left", 0)
end

-- ── Dispatcher ────────────────────────────────────────────────────────────────
function viVisualWordBack()
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")

  if el and sel and _axIsReliable(el, sel.location) then
    local handled = _viVisualWordBackAX(el, sel)
    if handled then return end
  end
  if not el then return end
  _viVisualWordBackFallback()
end
