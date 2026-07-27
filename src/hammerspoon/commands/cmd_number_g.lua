-- commands/cmd_number_g.lua — count prefix for G/gg motions (e.g. 5G = go to line 5)
--
-- Usage pattern:
--   Karabiner maps digits 1-9 → viAccumDigit(n)
--   G / gg call viGetCount(nil) to consume the count, then pass to viGoToLine()
--
-- Limitations:
--   • Digit 0 is already bound to viGoToBOL(), so counts containing 0
--     (e.g. 10, 20) are not supported. Digits 1–9 only.
--   • Count auto-expires after 2 s of inactivity so stale counts don't
--     silently affect later G presses.

_viCount = nil                    -- accumulated digit string (e.g. "12" for 12G)
local _viCountTimer = nil         -- auto-clear timer

-- ── viAccumDigit ──────────────────────────────────────────────────────────────
-- Called by Karabiner for each digit key 1–9 in normal mode.
-- Arg d is passed as a Lua number (hs -c 'viAccumDigit(3)').
function viAccumDigit(d)
  _viCount = (_viCount or "") .. tostring(d)
  -- Reset auto-clear timer on every new digit
  if _viCountTimer then _viCountTimer:stop() end
  _viCountTimer = hs.timer.doAfter(2, function()
    _viCount = nil
    _viCountTimer = nil
  end)
end

-- ── viGetCount ────────────────────────────────────────────────────────────────
-- Consume and return the accumulated count as a number, or `default` if none.
-- Always resets _viCount and cancels the timer.
function viGetCount(default)
  if _viCountTimer then _viCountTimer:stop(); _viCountTimer = nil end
  local n = _viCount and tonumber(_viCount)
  _viCount = nil
  return n or default
end

-- ── viClearCount ──────────────────────────────────────────────────────────────
-- Discard any pending count without using it.
function viClearCount()
  if _viCountTimer then _viCountTimer:stop(); _viCountTimer = nil end
  _viCount = nil
end

-- ── viGoToLine ────────────────────────────────────────────────────────────────
-- Jump the cursor to line n (1-based, vim convention).
-- Tries AXRangeForLine first (fast, native apps), falls back to keystroke
-- navigation for browsers and apps where AX line APIs are unreliable.
function viGoToLine(n)
  if n < 1 then n = 1 end

  -- AX path: AXRangeForLine is 0-indexed
  if not _AX_LINE_SKIP_APPS[_focusedBundleId] then
    local sys = hs.axuielement.systemWideElement()
    local el  = sys and sys:attributeValue("AXFocusedUIElement")
    if el then
      local lineRange = el:parameterizedAttributeValue("AXRangeForLine", n - 1)
      if lineRange then
        -- Right-edge model: cursor at loc+1 → block on first char of line ✓
        el:setAttributeValue("AXSelectedTextRange",
          {location = lineRange.location + 1, length = 0})
        normalizeViCursor()
        showBlockCursor()
        return
      end
    end
  end

  -- Keystroke fallback (browsers, Google Docs canvas, etc.)
  hs.eventtap.keyStroke({"cmd"}, "up", 0)
  hs.timer.doAfter(0.05, function()
    for _ = 1, n - 1 do
      hs.eventtap.keyStroke({}, "down", 0)
    end
    hs.timer.doAfter(0.08, function() normalizeViCursor(); showBlockCursor() end)
  end)
end
