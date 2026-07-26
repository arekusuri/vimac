-- commands/cmd_asterisk_questionmark.lua — search operations: * / ? / n / N
-- _searchDirection remembers whether the last search was / or * (forward) vs ? (backward).
-- viSearchNext / viSearchPrev flip cmd+g / cmd+shift+g accordingly.

local _searchDirection = "forward"

-- ── viSearchWordUnderCursor (*) ────────────────────────────────────────────────
-- Reads the word under the block cursor via AX, opens the app's find bar (cmd+f),
-- replaces its content with that word, and closes the bar.
function viSearchWordUnderCursor()
  local sys = hs.axuielement.systemWideElement()
  local el  = sys and sys:attributeValue("AXFocusedUIElement")
  local sel = el  and el:attributeValue("AXSelectedTextRange")
  if not (el and sel) then return end

  local N = sel.location - 1
  if N < 0 then return end

  -- Shared: once we have a word string, open find and search for it
  local function _doSearch(word)
    if not word or word == "" then return end
    vlog("viSearchWordUnderCursor: word=" .. word)
    _searchDirection = "forward"

    -- Drop out of normal mode so Karabiner lets our keystrokes through.
    setKaraVars({["vim-mode"] = 0})
    _inVimMode = false

    hs.eventtap.keyStroke({"cmd"}, "f", 200)
    hs.timer.doAfter(0.15, function()
      hs.eventtap.keyStroke({"cmd"}, "a", 100)
      hs.timer.doAfter(0.05, function()
        hs.eventtap.keyStrokes(word)
        hs.timer.doAfter(0.08, function()
          -- Re-enter normal mode BEFORE pressing escape so Karabiner's
          -- escape→normal rule does NOT fire.
          setKaraVars({["vim-mode"] = 1})
          _inVimMode = true
          showModeBadge("  NORMAL  ", {red=0.75, green=0.1, blue=0.1, alpha=0.9})
          hs.eventtap.keyStroke({}, "escape", 100)
          hs.timer.doAfter(0.15, function()
            if not _inVimMode then return end
            vlog("viSearchWordUnderCursor: post-search normalize")
            pcall(normalizeViCursor)
            pcall(showBlockCursor)
          end)
        end)
      end)
    end)
  end

  -- Browser / canvas fallback (Chrome, Firefox, Edge, Google Docs)
  -- AXStringForRange returns nil for canvas renderers, so scan char-by-char fails.
  -- Use option+left to jump to word start, option+shift+right to select, then copy.
  if _AX_LINE_SKIP_APPS[_focusedBundleId] then
    hs.eventtap.keyStroke({"alt"}, "left",         50)
    hs.eventtap.keyStroke({"alt","shift"}, "right", 50)
    hs.eventtap.keyStroke({"cmd"}, "c",            100)
    hs.timer.doAfter(0.15, function()
      local word = hs.pasteboard.getContents() or ""
      word = word:gsub("^%s+",""):gsub("%s+$","")
      _doSearch(word)
    end)
    return
  end

  -- AX path (native text apps, VS Code, terminals)
  local function ctype(p)
    if p < 0 then return "none" end
    local c = el:parameterizedAttributeValue("AXStringForRange", {location=p, length=1})
    if not c or c == "" then return "none" end
    if c:match("[%w_]")       then return "letter" end
    if c:match("[ \t\n\r]")   then return "space"  end
    return "symbol"
  end

  local bt = ctype(N)
  if bt == "space" or bt == "none" then return end

  local wStart = N
  while wStart > 0 and ctype(wStart - 1) == bt do wStart = wStart - 1 end

  local wEnd = N + 1
  while ctype(wEnd) == bt do wEnd = wEnd + 1 end

  local word = el:parameterizedAttributeValue("AXStringForRange",
                 {location = wStart, length = wEnd - wStart})
  _doSearch(word)
end

-- ── viOpenSearchBackward (?) ───────────────────────────────────────────────────
-- Opens the find bar and records that the last search direction is backward.
function viOpenSearchBackward()
  vlog("viOpenSearchBackward")
  _searchDirection = "backward"
  setKaraVars({["vim-mode"] = 0})
  _inVimMode = false
  hs.eventtap.keyStroke({"cmd"}, "f", 200)
end

-- ── viSearchNext (n) ──────────────────────────────────────────────────────────
-- Jump to the next match, respecting the direction of the last search.
-- After / or *: n → cmd+g (forward),        N → cmd+shift+g (backward)
-- After ?:      n → cmd+shift+g (backward), N → cmd+g (forward)
function viSearchNext()
  vlog("viSearchNext dir=" .. _searchDirection)
  if _searchDirection == "backward" then
    hs.eventtap.keyStroke({"cmd", "shift"}, "g", 200)
  else
    hs.eventtap.keyStroke({"cmd"}, "g", 200)
  end
  hs.timer.doAfter(0.1, function()
    if not _inVimMode then return end
    pcall(normalizeViCursor)
    pcall(showBlockCursor)
  end)
end

-- ── viSearchPrev (N) ──────────────────────────────────────────────────────────
function viSearchPrev()
  vlog("viSearchPrev dir=" .. _searchDirection)
  if _searchDirection == "backward" then
    hs.eventtap.keyStroke({"cmd"}, "g", 200)
  else
    hs.eventtap.keyStroke({"cmd", "shift"}, "g", 200)
  end
  hs.timer.doAfter(0.1, function()
    if not _inVimMode then return end
    pcall(normalizeViCursor)
    pcall(showBlockCursor)
  end)
end
