-- commands/cmd_gg.lua — vim `gg`: go to beginning of file (or line N with count prefix).
-- gg alone → first line.  5gg → line 5.  Count is set by viAccumDigit() (cmd_number_g.lua).

function viGoToBOF()
  local count = viGetCount(nil)
  if count then
    -- Counted: 5gg → jump to line 5
    viGoToLine(count)
  else
    -- No count: jump to first line of document
    hs.eventtap.keyStroke({"cmd"}, "up", 0)
    hs.timer.doAfter(0.05, function() normalizeViCursor(); showBlockCursor() end)
  end
end
