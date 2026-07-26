-- commands/cmd_ctrl_f_b_d_u.lua — vim scroll / page navigation
--
--   ctrl+f  (viScrollPageDown)  — scroll forward  one full page
--   ctrl+b  (viScrollPageUp)    — scroll backward one full page
--   ctrl+d  (viScrollHalfDown)  — scroll down     half a page (cursor moves too)
--   ctrl+u  (viScrollHalfUp)    — scroll up       half a page (cursor moves too)
--
-- Full-page (ctrl+f / ctrl+b): send pagedown / pageup to the app, then redraw
-- block cursor once the view settles (300 ms poll would catch it eventually, but
-- an explicit redraw feels snappier).
--
-- Half-page (ctrl+d / ctrl+u): send N down/up arrow events so the CURSOR moves
-- along with the scroll — matching real vim behaviour.  N is calculated from the
-- screen height and an estimated line height so it adapts to different monitors.

-- ── Shared helper ─────────────────────────────────────────────────────────────
-- Estimate how many lines make up half the visible screen.
local function _halfPageLines()
  local screenH   = hs.screen.mainScreen():frame().h
  local lineH     = 22    -- typical line height in pixels (good for 13–16 pt fonts)
  local halfLines = math.floor((screenH / lineH) / 2)
  return math.max(5, math.min(halfLines, 30))   -- clamp: 5 .. 30 lines
end

-- ── ctrl+f — scroll forward one full page ────────────────────────────────────
function viScrollPageDown()
  local fApp = hs.application.frontmostApplication()
  if not fApp then return end
  hs.eventtap.event.newKeyEvent({}, "pagedown", true) :post(fApp)
  hs.eventtap.event.newKeyEvent({}, "pagedown", false):post(fApp)
  hs.timer.doAfter(0.15, function()
    if not _inVimMode then return end
    pcall(normalizeViCursor)
    pcall(showBlockCursor)
  end)
end

-- ── ctrl+b — scroll backward one full page ───────────────────────────────────
function viScrollPageUp()
  local fApp = hs.application.frontmostApplication()
  if not fApp then return end
  hs.eventtap.event.newKeyEvent({}, "pageup", true) :post(fApp)
  hs.eventtap.event.newKeyEvent({}, "pageup", false):post(fApp)
  hs.timer.doAfter(0.15, function()
    if not _inVimMode then return end
    pcall(normalizeViCursor)
    pcall(showBlockCursor)
  end)
end

-- ── ctrl+d — scroll down half a page ─────────────────────────────────────────
-- Sends N down-arrow events so both the cursor AND the view move together,
-- matching real vim ctrl+d semantics.
function viScrollHalfDown()
  local fApp = hs.application.frontmostApplication()
  if not fApp then return end
  local n = _halfPageLines()
  for _ = 1, n do
    hs.eventtap.event.newKeyEvent({}, "down", true) :post(fApp)
    hs.eventtap.event.newKeyEvent({}, "down", false):post(fApp)
  end
  hs.timer.doAfter(0.15, function()
    if not _inVimMode then return end
    pcall(normalizeViCursor)
    pcall(showBlockCursor)
  end)
end

-- ── ctrl+u — scroll up half a page ───────────────────────────────────────────
function viScrollHalfUp()
  local fApp = hs.application.frontmostApplication()
  if not fApp then return end
  local n = _halfPageLines()
  for _ = 1, n do
    hs.eventtap.event.newKeyEvent({}, "up", true) :post(fApp)
    hs.eventtap.event.newKeyEvent({}, "up", false):post(fApp)
  end
  hs.timer.doAfter(0.15, function()
    if not _inVimMode then return end
    pcall(normalizeViCursor)
    pcall(showBlockCursor)
  end)
end
