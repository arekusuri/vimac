-- commands/cmd_percent.lua — % motion: jump to the bracket matching the one
-- under the block cursor.  Supports (, ), {, }, [, ].
--
-- Algorithm (right-edge cursor model):
--   block char index N = sel.location - 1
--   Open bracket at N  → scan forward  counting nesting depth → find close
--   Close bracket at N → scan backward counting nesting depth → find open
--   Jump: write {location = match + 1, length = 0} to AXSelectedTextRange
--         so the block lands on the matched char.
--
-- Vim also scans the rest of the current line when the cursor is not on a
-- bracket; that extension can be added later.

local _OPEN  = { ["("] = ")", ["["] = "]", ["{"] = "}" }
local _CLOSE = { [")"] = "(", ["]"] = "[", ["}"] = "{" }

function viMatchBracket()
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) then
    vlog("viMatchBracket: no AX element/selection"); return
  end

  -- Block char is at sel.location - 1 (right-edge model: cursor sits after
  -- the block char, so block = index N, cursor = N + 1).
  local N = sel.location - 1
  if N < 0 then N = 0 end

  local ch = axChar(el, N)
  vlog("viMatchBracket: N=" .. N .. " ch='" .. tostring(ch) .. "'")

  if not ch or ch == "" then
    vlog("viMatchBracket: no char at cursor"); return
  end

  local target

  if _OPEN[ch] then
    -- ── Scan forward for the matching close bracket ──────────────────────────
    local close = _OPEN[ch]
    local depth = 1
    for i = N + 1, N + _VL_MAX_SCAN do
      local c = axChar(el, i)
      if not c or c == "" then break end          -- reached end of document
      if c == ch    then depth = depth + 1 end    -- nested open
      if c == close then
        depth = depth - 1
        if depth == 0 then target = i; break end  -- found the match
      end
    end

  elseif _CLOSE[ch] then
    -- ── Scan backward for the matching open bracket ──────────────────────────
    local open  = _CLOSE[ch]
    local depth = 1
    for i = N - 1, math.max(0, N - _VL_MAX_SCAN), -1 do
      local c = axChar(el, i)
      if not c or c == "" then break end          -- start of document
      if c == ch   then depth = depth + 1 end     -- nested close
      if c == open then
        depth = depth - 1
        if depth == 0 then target = i; break end  -- found the match
      end
    end

  else
    vlog("viMatchBracket: cursor not on a bracket (" .. ch .. ")"); return
  end

  if not target then
    vlog("viMatchBracket: no matching bracket found"); return
  end

  vlog("viMatchBracket: jumping to target=" .. target)

  -- Write target+1 so the block sits on the matched bracket char (right-edge model).
  local ok = pcall(el.setAttributeValue, el, "AXSelectedTextRange",
                   {location = target + 1, length = 0})
  vlog("viMatchBracket: AX write ok=" .. tostring(ok))

  hs.timer.doAfter(0.03, function()
    normalizeViCursor()
    showBlockCursor()
  end)
end
