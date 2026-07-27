-- commands/cmd_shift_g.lua — vim `G`: go to end of file (or line N with count prefix).
-- G alone → last line.  5G → line 5.  Count is set by viAccumDigit() (cmd_number_g.lua).

function viGoToEOF()
  local count = viGetCount(nil)
  if count then
    -- Counted: 5G → jump to line 5
    viGoToLine(count)
  else
    -- No count: jump to last line of document
    hs.eventtap.keyStroke({"cmd"}, "down", 0)
    hs.timer.doAfter(0.05, function() normalizeViCursor(); showBlockCursor() end)
  end
end
