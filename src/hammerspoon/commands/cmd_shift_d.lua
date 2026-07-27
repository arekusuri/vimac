-- commands/cmd_shift_d.lua — vim `D`: delete from block char to end of line.
-- Right-edge model: cursor at N+1. Move to N via AX, then shift+cmd+right cuts.

function viDeleteToEOL()
  local sys  = hs.axuielement.systemWideElement()
  local el   = sys and sys:attributeValue("AXFocusedUIElement")
  local sel  = el  and el:attributeValue("AXSelectedTextRange")
  local fApp = hs.application.frontmostApplication()
  vlog("viDeleteToEOL: app=" .. (fApp and fApp:name() or "?") ..
       " sel=" .. (sel and ("loc="..sel.location) or "nil"))
  if not fApp then return end
  if el and sel and sel.location > 0 then
    el:setAttributeValue("AXSelectedTextRange", {location = sel.location - 1, length = 0})
  end
  hs.eventtap.keyStroke({"shift","cmd"}, "right", 200)
  hs.eventtap.keyStroke({"cmd"}, "x", 200)
end
