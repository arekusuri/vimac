-- mode.lua — vi mode entry / exit functions
-- viEnterNormal, viEnterInsert, viEnterAppend, viEnterVisual, viKill, viRevive

-- ── viEnterNormal ─────────────────────────────────────────────────────────────
function viEnterNormal()
  _inVimMode = true
  _visualLineMode = false
  vlClearState()

  -- Phase 1: badge renders immediately (no AX queries needed).
  showModeBadge("  NORMAL  ", {red=0.75, green=0.1, blue=0.1, alpha=0.9})

  -- Phase 2: AX cursor work deferred so the badge paints before the
  -- (potentially slow) normalize + block-cursor queries run.
  if _enterNormalTimer then _enterNormalTimer:stop(); _enterNormalTimer = nil end
  _enterNormalTimer = hs.timer.doAfter(0, function()
    _enterNormalTimer = nil
    if not _inVimMode then return end

    -- Restore focus if esc caused Chrome to blur the text element.
    if _lastInsertElement then
      local sys2 = hs.axuielement.systemWideElement()
      local cur  = sys2 and sys2:attributeValue("AXFocusedUIElement")
      local curRole = cur and cur:attributeValue("AXRole") or ""
      local isText  = (curRole == "AXTextField") or (curRole == "AXTextArea")
                          or (curRole == "AXComboBox") or (curRole == "AXWebArea")
      if not isText then
        pcall(function()
          _lastInsertElement:setAttributeValue("AXFocused", true)
        end)
      end
    end

    normalizeViCursor()
    showBlockCursor()
  end)
end

-- ── viEnterInsert ─────────────────────────────────────────────────────────────
-- `i` — place cursor at left edge of block char (N), ready to insert before it.
function viEnterInsert()
  _inVimMode = false
  _visualLineMode = false
  vlClearState()

  -- Phase 1: badge + hide block cursor IMMEDIATELY (no AX calls).
  showModeBadge("  INSERT  ", {red=0.1, green=0.55, blue=0.1, alpha=0.9})
  hideBlockCursor()

  -- Phase 2 (deferred): move cursor left 1 so insertion lands BEFORE the block char.
  -- Right-edge model: cursor is at N+1; move to N.
  hs.timer.doAfter(0, function()
    if _inVimMode then return end
    local sys2 = hs.axuielement.systemWideElement()
    local el2  = sys2 and sys2:attributeValue("AXFocusedUIElement")
    if el2 then
      local sel2 = el2:attributeValue("AXSelectedTextRange")
      if sel2 and sel2.location > 0 then
        local ok = el2:setAttributeValue("AXSelectedTextRange",
                     {location = sel2.location - 1, length = 0})
        if not ok then hs.eventtap.keyStroke({}, "left", 500) end
      end
      _lastInsertElement = el2
    end
  end)
end

-- ── viEnterAppend ─────────────────────────────────────────────────────────────
-- `a`/`s`/`A`/`o`/`O` — insert AFTER the block char.
-- Right-edge model: cursor is already at N+1 (right edge of block char N) — no move.
function viEnterAppend()
  _inVimMode = false
  showModeBadge("  INSERT  ", {red=0.1, green=0.55, blue=0.1, alpha=0.9})
  hideBlockCursor()
  hs.timer.doAfter(0, function()
    if _inVimMode then return end
    local sys = hs.axuielement.systemWideElement()
    local el  = sys and sys:attributeValue("AXFocusedUIElement")
    if el then _lastInsertElement = el end
  end)
end

-- ── viEnterVisual ─────────────────────────────────────────────────────────────
function viEnterVisual()
  _visualLineMode = false
  vlClearState()
  showModeBadge("  VISUAL  ", {red=0.1, green=0.35, blue=0.8, alpha=0.9})

  -- Pre-select the block char so it's highlighted immediately on v.
  -- Right-edge model: cursor is at N+1; block char is at N = cursor-1.
  -- Record _visualAnchor = N so viVisualWordBack() (and future visual motions)
  -- know the fixed anchor position and can always include it in the selection.
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if el and sel then
    local N = sel.location - 1
    _visualAnchor = N  -- 0-based position of block char (fixed anchor)
    if N >= 0 then
      el:setAttributeValue("AXSelectedTextRange", {location = N, length = 1})
    end
  end

  hideBlockCursor()
end

-- ── viKill ────────────────────────────────────────────────────────────────────
-- Hard disable vi for the current window (called by Karabiner cmd+esc binding).
function viKill()
  _inVimMode = false
  _viEnabledNow = false
  _stopIdleWatch()
  showViOffBadge()
  hideBlockCursor()
  local win   = hs.window.focusedWindow()
  local winId = win and win:id()
  if winId then
    _winVi[winId] = {enabled=false, mode="normal"}
  end
end

-- ── viRevive ──────────────────────────────────────────────────────────────────
-- Legacy stub — per-window toggle now handled by viToggleForWindow().
function viRevive()
end
