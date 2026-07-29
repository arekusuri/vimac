-- visual.lua — visual mode case-change operations: U, u, ~, and normal-mode ~

-- ── viVisualCaseChange (internal helper) ──────────────────────────────────────
local function viVisualCaseChange(transform)
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")

  if not el then
    vlog("viVisualCaseChange: no element, bailing"); viEnterNormal(); return
  end

  -- ── Clipboard-only path ───────────────────────────────────────────────────
  -- Used when: AX doesn't report a selection length (sel nil or length==0).
  -- The visual selection is still live in the app; cmd+c copies it even when
  -- AXSelectedTextRange.length reports 0 (GPU-rendered text views, some Electron apps).
  if not sel or sel.length == 0 then
    vlog("viVisualCaseChange: no AX selection length, trying clipboard-only path")
    local savedClip = hs.pasteboard.getContents()
    hs.pasteboard.setContents("")
    hs.eventtap.keyStroke({"cmd"}, "c", 0)
    hs.timer.doAfter(0.06, function()
      local txt = hs.pasteboard.getContents() or ""
      vlog("viVisualCaseChange: clipboard-only got='" .. txt .. "'")
      if txt == "" then
        hs.pasteboard.setContents(savedClip)
        viEnterNormal(); return
      end
      local transformed = transform(txt)
      hs.pasteboard.setContents(transformed)
      hs.eventtap.keyStroke({"cmd"}, "v", 0)
      hs.timer.doAfter(0.06, function()
        hs.pasteboard.setContents(savedClip)
        _inVimMode = true; _visualLineMode = false; vlClearState()
        setKaraVars({["vim-mode"]=1, ["visual-mode"]=0})
        showModeBadge("  NORMAL  ", {red=0.75, green=0.1, blue=0.1, alpha=0.9})
        pcall(normalizeViCursor); pcall(showBlockCursor)
      end)
    end)
    return
  end

  -- ── AX-aware path (sel.length > 0) ───────────────────────────────────────
  local startPos = sel.location
  local selLen   = sel.length
  vlog("viVisualCaseChange: sel loc=" .. startPos .. " len=" .. selLen)

  local savedClip = hs.pasteboard.getContents()

  -- Primary: AXStringForRange (fast, no clipboard side-effect)
  local txt = el:parameterizedAttributeValue("AXStringForRange",
                {location = startPos, length = selLen})
  vlog("viVisualCaseChange: AXStringForRange='" .. tostring(txt) .. "'")

  if not txt or txt == "" then
    -- AX read failed — use clipboard copy as fallback
    vlog("viVisualCaseChange: AX read failed, falling back to cmd+c")
    hs.pasteboard.setContents("")
    hs.eventtap.keyStroke({"cmd"}, "c", 0)
    hs.timer.doAfter(0.06, function()
      txt = hs.pasteboard.getContents() or ""
      vlog("viVisualCaseChange: clipboard fallback got='" .. txt .. "'")
      if txt == "" then
        hs.pasteboard.setContents(savedClip)
        viEnterNormal(); return
      end
      local transformed = transform(txt)
      hs.pasteboard.setContents(transformed)
      hs.eventtap.keyStroke({"cmd"}, "v", 0)
      hs.timer.doAfter(0.06, function()
        local el2 = sys:attributeValue("AXFocusedUIElement")
        if el2 then
          pcall(el2.setAttributeValue, el2, "AXSelectedTextRange",
                {location = startPos + 1, length = 0})
        end
        hs.pasteboard.setContents(savedClip)
        _inVimMode = true; _visualLineMode = false; vlClearState()
        setKaraVars({["vim-mode"]=1, ["visual-mode"]=0})
        showModeBadge("  NORMAL  ", {red=0.75, green=0.1, blue=0.1, alpha=0.9})
        pcall(normalizeViCursor); pcall(showBlockCursor)
      end)
    end)
    return
  end

  -- AX read succeeded — transform and paste
  local transformed = transform(txt)
  hs.pasteboard.setContents(transformed)
  hs.eventtap.keyStroke({"cmd"}, "v", 0)

  hs.timer.doAfter(0.06, function()
    local el2 = sys:attributeValue("AXFocusedUIElement")
    if el2 then
      pcall(el2.setAttributeValue, el2, "AXSelectedTextRange",
            {location = startPos + 1, length = 0})
    end
    hs.pasteboard.setContents(savedClip)
    _inVimMode = true
    _visualLineMode = false
    vlClearState()
    setKaraVars({["vim-mode"] = 1, ["visual-mode"] = 0})
    showModeBadge("  NORMAL  ", {red=0.75, green=0.1, blue=0.1, alpha=0.9})
    pcall(normalizeViCursor)
    pcall(showBlockCursor)
  end)
end

-- ── Public case-change commands ───────────────────────────────────────────────

function viVisualUpper()
  viVisualCaseChange(function(s) return s:upper() end)
end

function viVisualLower()
  viVisualCaseChange(function(s) return s:lower() end)
end

function viVisualToggleCase()
  viVisualCaseChange(function(s)
    return (s:gsub(".", function(c)
      if     c:match("%u") then return c:lower()
      elseif c:match("%l") then return c:upper()
      else                      return c
      end
    end))
  end)
end

-- ── viVisualPaste ─────────────────────────────────────────────────────────────
-- p in visual mode: replace the live selection with clipboard contents, then
-- return to NORMAL mode.
-- cmd+v naturally replaces whatever is selected, so no special AX wrangling needed.
function viVisualPaste()
  local fApp = hs.application.frontmostApplication()
  axPasteKey(fApp)
  hs.timer.doAfter(0.08, function()
    _inVimMode = true
    _visualLineMode = false
    vlClearState()
    -- Karabiner already set visual-mode=0 before the hs -c call; mirror it here.
    setKaraVars({["vim-mode"] = 1, ["visual-mode"] = 0})
    showModeBadge("  NORMAL  ", {red=0.75, green=0.1, blue=0.1, alpha=0.9})
    pcall(normalizeViCursor)
    pcall(showBlockCursor)
  end)
end

-- ── viToggleCaseChar ──────────────────────────────────────────────────────────
-- ~ in normal mode: toggle case of the character under the block cursor, then
-- advance the cursor one position (standard Vim behaviour).
function viToggleCaseChar()
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) then return end

  local pos      = sel.location
  local blockPos = pos - 1
  if blockPos < 0 then return end

  local ch = el:parameterizedAttributeValue("AXStringForRange",
               {location = blockPos, length = 1})
  if not ch or ch == "" then return end

  local toggled
  if     ch:match("%u") then toggled = ch:lower()
  elseif ch:match("%l") then toggled = ch:upper()
  else                       return
  end

  el:setAttributeValue("AXSelectedTextRange", {location = blockPos, length = 1})
  local savedClip = hs.pasteboard.getContents()
  hs.pasteboard.setContents(toggled)
  hs.eventtap.keyStroke({"cmd"}, "v", 0)

  -- Advance cursor: block should now sit on what was pos (blockPos+1).
  hs.timer.doAfter(0.04, function()
    local el2 = sys:attributeValue("AXFocusedUIElement")
    if el2 then
      pcall(el2.setAttributeValue, el2, "AXSelectedTextRange",
            {location = pos + 1, length = 0})
    end
    hs.pasteboard.setContents(savedClip)
    pcall(normalizeViCursor)
    pcall(showBlockCursor)
  end)
end
