-- init.lua — vimac entry point
-- Loads all modules then runs startup and hotkey bindings.
-- Each module lives in the same directory as this file.
require("hs.ipc")

require("core")          -- shared globals, vlog, setKaraVars, AX helpers
require("lib/ax")        -- axChar / axCtype / axLineStart / axLineEnd / axPasteKey
require("shapes/statusbar")  -- showModeBadge / hideModeBadge / showViOffBadge
require("shapes/cursor")     -- block cursor + normalizeViCursor
require("visual_line")   -- vlClearState / viEnterVisualLine / _visualLineKJTap
require("session_state") -- per-window state, watchers, idle, viToggleForWindow
require("mode")          -- viEnterNormal / viEnterInsert / viEnterAppend / viEnterVisual / viKill
require("commands/cmd_0_caret") -- viGoToBOL (0) / viGoToFirstNonWS (^)
require("commands/cmd_b")      -- viWordBack (b)
require("commands/cmd_percent")  -- viMatchBracket (%)
require("commands/cmd_J")      -- viJoinLines (J)
require("commands/cmd_number_g") -- viAccumDigit / viGetCount / viClearCount / viGoToLine (count prefix for G/gg)
require("commands/cmd_shift_g")  -- viGoToEOF (G)
require("commands/cmd_gg")       -- viGoToBOF (gg)
require("commands/cmd_d")        -- viDeleteWord (dw) / viDeleteEndWord (de) / viDeleteToEOF (dG) / viDeleteToBOF (dgg)
require("commands/cmd_dd")       -- viDeleteLine (dd)
require("commands/cmd_shift_d")  -- viDeleteToEOL (D)
require("commands/cmd_y")    -- viYankLine / viVisualYank
require("commands/cmd_p")    -- viPaste / viPasteBefore
require("visual")        -- viVisualUpper / Lower / ToggleCase / viToggleCaseChar
require("commands/cmd_asterisk_questionmark") -- viSearchWordUnderCursor (*) / viOpenSearchBackward (?) / n / N
require("commands/cmd_ctrl_f_b_d_u")         -- viScrollPageDown/Up (^f/^b) / viScrollHalfDown/Up (^d/^u)
require("commands/cmd_ctrl_a_x") -- viIncrementNumber (^a) / viDecrementNumber (^x)
require("eol_guard")     -- _eolGuard + _upDownTap

-- ── Startup: hard-reset all Karabiner vi variables to safe defaults ───────────
-- Karabiner variables survive Hammerspoon reloads; without this, a previous
-- session's vim-mode=1 blocks keys (y/d/w) even in vi-OFF windows.
setKaraVars({["vi-disabled"]=1, ["vim-mode"]=0, ["visual-mode"]=0,
             ["d-pending"]=0,   ["g-pending"]=0, ["y-pending"]=0,
             ["dg-pending"]=0,  ["indent-pending"]=0, ["dedent-pending"]=0})

-- After a short delay, apply the actual vi state for whichever window is focused.
hs.timer.doAfter(0.3, function()
  local win = hs.window.focusedWindow()
  if win then
    _prevWinId = win:id()
    applyWinViState(win:id())
  end
end)

-- ── Hotkeys ───────────────────────────────────────────────────────────────────

-- cmd+esc: per-window vi toggle
hs.hotkey.bind({"cmd"}, "escape", function()
  viToggleForWindow()
end)

-- Hyper shortcuts (ctrl+alt+cmd+shift+letter) — < 5 ms latency vs hs subprocess.
local _hyper = {"ctrl","alt","cmd","shift"}

-- 0 / ^ motion (Karabiner remaps 0→hyper+g and ^→hyper+h inside vim-mode)
hs.hotkey.bind(_hyper, "g", function() viGoToBOL()        end)
hs.hotkey.bind(_hyper, "h", function() viGoToFirstNonWS() end)

-- p / P
hs.hotkey.bind(_hyper, "p", function() viPaste()       end)
hs.hotkey.bind(_hyper, "b", function() viPasteBefore() end)

-- yy (cursor stays put)
hs.hotkey.bind(_hyper, "y", function() viYankLine() end)

-- Visual mode entry / exit
hs.hotkey.bind(_hyper, "v", function() viEnterVisual()     end)  -- v
hs.hotkey.bind(_hyper, "l", function() viEnterVisualLine() end)  -- V

-- Return to NORMAL (escape / indent-dedent / other non-delete visual exits)
hs.hotkey.bind(_hyper, "n", function()
  viEnterNormal()
  hs.timer.doAfter(0.03, function()
    pcall(normalizeViCursor)
    pcall(showBlockCursor)
  end)
end)

-- hyper+f → re-enter NORMAL after visual d/x (nudges cursor +1 to fix block position)
-- cmd+x places the AX cursor at N (start of cut range).  normalizeViCursor uses
-- right-edge semantics (block = pos−1), so without the nudge the block lands on
-- N-1 (the char before the deletion) instead of N (first remaining char).
hs.hotkey.bind(_hyper, "f", function()
  _inVimMode = true
  _visualLineMode = false
  vlClearState()
  showModeBadge("  NORMAL  ", {red=0.75, green=0.1, blue=0.1, alpha=0.9})
  if _enterNormalTimer then _enterNormalTimer:stop(); _enterNormalTimer = nil end
  _enterNormalTimer = hs.timer.doAfter(0, function()
    _enterNormalTimer = nil
    if not _inVimMode then return end
    local sys = hs.axuielement.systemWideElement()
    local el  = sys and sys:attributeValue("AXFocusedUIElement")
    local sel = el  and el:attributeValue("AXSelectedTextRange")
    if el and sel and sel.length == 0 then
      local ok = pcall(el.setAttributeValue, el, "AXSelectedTextRange",
                       {location = sel.location + 1, length = 0})
      if not ok then internalRight() end
    end
    normalizeViCursor()
    showBlockCursor()
  end)
end)

-- y in visual mode: copy + restore cursor to selection start
hs.hotkey.bind(_hyper, "u", function() viVisualYank() end)

-- i / a / esc
hs.hotkey.bind(_hyper, "i", function() viEnterInsert() end)
hs.hotkey.bind(_hyper, "a", function() viEnterAppend() end)
hs.hotkey.bind(_hyper, "e", function() viEnterNormal() end)
