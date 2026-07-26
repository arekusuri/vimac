-- commands/cmd_ctrl_a_x.lua — ctrl+a / ctrl+x: increment / decrement number under cursor.
-- Supports decimal (including negative) and hex (0x/0X with case + zero-padding).
-- Cursor lands on the LAST digit of the new number (standard Vim behaviour).

local function viChangeNumber(delta)
  -- AXStringForRange / AXLineForIndex unreliable in browsers — skip silently.
  if _AX_LINE_SKIP_APPS[_focusedBundleId] then return end

  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) then return end

  local N = sel.location  -- AX cursor (right-edge; block char = N-1)

  -- 1. Resolve current line range
  local lineIdx   = el:parameterizedAttributeValue("AXLineForIndex", N)
  local lineRange = lineIdx ~= nil and
                    el:parameterizedAttributeValue("AXRangeForLine", lineIdx)
  if not lineRange then return end

  local lineText = el:parameterizedAttributeValue("AXStringForRange", lineRange)
  if not lineText or lineText == "" then return end

  -- 2. Find first number at or after the block char within the line
  local blockInLine = math.max(0, (N - 1) - lineRange.location)
  local from = blockInLine + 1  -- Lua string indices are 1-based

  -- Hex: 0x... or 0X...  (always unsigned in Vim)
  local hexS, hexE, hexStr = lineText:find("(0[xX][0-9a-fA-F]+)", from)
  -- Decimal: optional leading minus (only when directly attached to digits)
  local decS, decE, decStr = lineText:find("(%-?%d+)", from)

  local numS, numE, numStr, isHex
  if hexS and (not decS or hexS <= decS) then
    numS, numE, numStr, isHex = hexS, hexE, hexStr, true
  elseif decS then
    numS, numE, numStr, isHex = decS, decE, decStr, false
  else
    return  -- no number found on this line at/after cursor
  end

  -- 3. Parse, apply delta, reformat
  local newStr
  if isHex then
    local prefix     = numStr:sub(1, 2)     -- "0x" or "0X"
    local origDigits = numStr:sub(3)        -- original hex digits string
    local origLen    = #origDigits          -- digit count to preserve
    local value      = (tonumber(numStr) or 0) + delta
    if value < 0 then value = 0 end        -- clamp: no negative hex
    local hexResult  = string.format("%x", value)
    -- Preserve zero-padding (e.g. 0x0f → 0x10 keeps 2 digits)
    if #hexResult < origLen then
      hexResult = string.rep("0", origLen - #hexResult) .. hexResult
    end
    -- Preserve uppercase if original used uppercase hex letters
    if origDigits:match("[A-F]") then hexResult = hexResult:upper() end
    newStr = prefix .. hexResult
  else
    local value = (tonumber(numStr) or 0) + delta
    newStr = tostring(value)
  end

  -- 4. Replace the number span via AX
  local absStart = lineRange.location + (numS - 1)  -- 0-indexed AX position
  local absLen   = numE - numS + 1
  el:setAttributeValue("AXSelectedTextRange", {location = absStart, length = absLen})
  el:setAttributeValue("AXSelectedText", newStr)
  -- Cursor after last digit → block on last digit (Vim behaviour)
  el:setAttributeValue("AXSelectedTextRange",
    {location = absStart + #newStr, length = 0})
  hs.timer.doAfter(0.03, function() normalizeViCursor(); showBlockCursor() end)
end

function viIncrementNumber() viChangeNumber( 1) end
function viDecrementNumber() viChangeNumber(-1) end
