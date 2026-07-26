-- shapes/statusbar.lua — draggable floating mode badge (NORMAL / INSERT / VISUAL / VI OFF)
-- Replaces hs.alert for the persistent NORMAL label.
-- _badgeOffTimer is global (core.lua) — also used by window.lua (applyWinViState).

local _badge         = nil
local _badgePos      = nil
local _badgeDrag     = {active=false}
local _badgeMouseTap = nil
local _viAlert       = nil   -- legacy alert handle (kept for cleanup)

function showModeBadge(text, fillColor)
  local sf = hs.screen.mainScreen():frame()
  if not _badgePos then
    -- Default: bottom-right corner, 20 px from edges
    _badgePos = {x = sf.x + sf.w - 110, y = sf.y + sf.h - 44}
  end
  local w, h = 100, 30

  if not _badge then
    _badge = hs.canvas.new({x=_badgePos.x, y=_badgePos.y, w=w, h=h})
    _badge:level(hs.canvas.windowLevels.overlay + 1)
    _badge:appendElements(
      {type="rectangle", frame={x=0,y=0,w="100%",h="100%"},
       fillColor=fillColor, strokeColor={alpha=0},
       roundedRectRadii={xRadius=5,yRadius=5}},
      {type="text", frame={x=0,y=4,w="100%",h="100%"},
       text=text, textColor={white=1,alpha=1},
       textSize=14, textAlignment="center"}
    )
    _badge:show()
  else
    _badge[1].fillColor = fillColor
    _badge[2].text      = text
    _badge:show()
  end

  -- Mouse drag support — start tap only once
  if not _badgeMouseTap then
    _badgeMouseTap = hs.eventtap.new({
      hs.eventtap.event.types.leftMouseDown,
      hs.eventtap.event.types.leftMouseDragged,
      hs.eventtap.event.types.leftMouseUp,
    }, function(ev)
      local p = ev:location()
      local t = ev:getType()
      if t == hs.eventtap.event.types.leftMouseDown then
        if not _badge then return false end
        local f = _badge:frame()
        if p.x>=f.x and p.x<=f.x+f.w and p.y>=f.y and p.y<=f.y+f.h then
          _badgeDrag = {active=true, sx=p.x, sy=p.y,
                        fx=f.x, fy=f.y, fw=f.w, fh=f.h}
          return true
        end
      elseif t == hs.eventtap.event.types.leftMouseDragged and _badgeDrag.active then
        local nx = _badgeDrag.fx + (p.x - _badgeDrag.sx)
        local ny = _badgeDrag.fy + (p.y - _badgeDrag.sy)
        _badgePos = {x=nx, y=ny}
        _badge:topLeft({x=nx, y=ny})
        return true
      elseif t == hs.eventtap.event.types.leftMouseUp and _badgeDrag.active then
        _badgeDrag = {active=false}
        return true
      end
      return false
    end)
    _badgeMouseTap:start()
  end
end

function hideModeBadge()
  if _badge   then _badge:hide() end
  if _viAlert then hs.alert.closeSpecific(_viAlert); _viAlert = nil end
end

-- Show the "VI OFF" badge for 5 seconds then hide it automatically.
function showViOffBadge()
  if _badgeOffTimer then _badgeOffTimer:stop(); _badgeOffTimer = nil end
  showModeBadge("  VI OFF  ", {white=0.25, alpha=0.85})
  _badgeOffTimer = hs.timer.doAfter(5, function()
    hideModeBadge()
    _badgeOffTimer = nil
  end)
end
