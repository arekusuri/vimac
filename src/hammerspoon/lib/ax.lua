-- lib/ax.lua — shared AX character and line helpers used across command modules.
-- All functions are globals so every require'd module can call them without
-- forward declarations (Hammerspoon resolves globals at call time).

-- ── axChar ────────────────────────────────────────────────────────────────────
-- Get the single character at AX position pos.
-- Returns nil or "" when pos is out of range.
function axChar(el, pos)
  return el:parameterizedAttributeValue("AXStringForRange", {location=pos, length=1})
end

-- ── axCtype ───────────────────────────────────────────────────────────────────
-- Classify the character at pos:  "letter" | "symbol" | "space" | "none"
--   letter = [%w_]   (alphanumeric + underscore — matches vim small-word)
--   symbol = any non-blank non-letter (punctuation, operators, …)
--   space  = whitespace incl. newlines (never a word destination)
--   none   = out of range / end of document
function axCtype(el, pos)
  if pos < 0 then return "none" end
  local c = axChar(el, pos)
  if not c or c == "" then return "none" end
  if c:match("[%w_]")     then return "letter" end
  if c:match("[ \t\n\r]") then return "space"  end
  return "symbol"
end

-- ── axLineStart ───────────────────────────────────────────────────────────────
-- Return the index of the first character on the line that contains pos.
-- Scans backward from pos-1 looking for \n / \r (or beginning of document).
-- Pass the AX right-edge cursor position directly; the -1 offset is built in.
function axLineStart(el, pos)
  if pos <= 0 then return 0 end
  local stop = math.max(0, pos - _VL_MAX_SCAN - 1)
  for i = pos - 1, stop, -1 do
    local ch = axChar(el, i)
    if not ch or ch == "\n" or ch == "\r" then return i + 1 end
  end
  return stop
end

-- ── axLineEnd ─────────────────────────────────────────────────────────────────
-- Return the position of the newline (or end-of-document) that terminates the
-- line starting at pos.  The returned index points AT the \n/\r (not past it),
-- or at the first position where axChar returns nil/"" for the last line.
-- Use axChar(el, axLineEnd(el, pos)) to distinguish \n from EOD.
function axLineEnd(el, pos)
  for i = pos, pos + _VL_MAX_SCAN do
    local ch = axChar(el, i)
    if not ch or ch == "" or ch == "\n" or ch == "\r" then return i end
  end
  return pos + _VL_MAX_SCAN  -- safety: should never reach here
end

-- ── axPasteKey ────────────────────────────────────────────────────────────────
-- Post cmd+v key-down + key-up directly to fApp (bypasses Karabiner intercept).
function axPasteKey(fApp)
  hs.eventtap.event.newKeyEvent({"cmd"}, "v", true) :post(fApp)
  hs.eventtap.event.newKeyEvent({"cmd"}, "v", false):post(fApp)
end
