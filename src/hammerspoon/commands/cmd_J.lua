-- commands/cmd_J.lua — vim `J`: join next line onto current line with one space.
--
-- Algorithm:
--   1. Scan forward (AXStringForRange) from cursor to find this line's \n.
--   2. Count how many chars to remove: the \n itself + any leading whitespace
--      on the next line (vim strips indentation on the joined line).
--   3. Move cursor to the \n position via AX (bypasses Karabiner normal-mode block).
--   4. Wait for VS Code / async AX to settle, then forwarddelete those chars
--      and insert exactly one space.
--   5. Reposition block cursor on the joining space.

function viJoinLines()
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) then return end

  local pos = sel.location   -- right edge of block char (N+1)

  -- ── Step 1: scan forward to find this line's \n ────────────────────────────
  local eolPos = nil
  for i = pos, pos + _VL_MAX_SCAN do
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
    if not ch or ch == "" then return end   -- last line — nothing to join
    if ch == "\n" or ch == "\r" then eolPos = i; break end
  end
  if not eolPos then return end

  -- ── Step 2: count chars to delete ─────────────────────────────────────────
  -- deleteCount = 1 (\n) + leading spaces/tabs on the next line.
  local deleteCount = 1
  for i = eolPos + 1, eolPos + 200 do
    local ch = el:parameterizedAttributeValue("AXStringForRange", {location=i, length=1})
    if not ch or (ch ~= " " and ch ~= "\t") then break end
    deleteCount = deleteCount + 1
  end

  -- ── Step 3: place cursor at the \n via AX ──────────────────────────────────
  el:setAttributeValue("AXSelectedTextRange", {location = eolPos, length = 0})

  -- ── Step 4: delete and insert space ───────────────────────────────────────
  -- forwarddelete removes the char AT the cursor (not before it).
  -- We post directly to fApp so Karabiner's normal-mode block doesn't swallow them.
  local fApp = hs.application.frontmostApplication()
  if not fApp then return end

  hs.timer.doAfter(0.03, function()
    for _ = 1, deleteCount do
      hs.eventtap.event.newKeyEvent({}, "forwarddelete", true) :post(fApp)
      hs.eventtap.event.newKeyEvent({}, "forwarddelete", false):post(fApp)
    end
    hs.eventtap.event.newKeyEvent({}, "space", true) :post(fApp)
    hs.eventtap.event.newKeyEvent({}, "space", false):post(fApp)

    -- ── Step 5: reposition block cursor on the joining space ──────────────────
    hs.timer.doAfter(0.08, function()
      normalizeViCursor()
      showBlockCursor()
    end)
  end)
end
