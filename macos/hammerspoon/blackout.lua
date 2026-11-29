-- blackout.lua: cover one chosen screen with a black window.
-- Driven by monitor-mode.sh blackout <screen>, through `hs -c` or, when the
-- message port does not answer, the hammerspoon://blackout URL.
-- A click on a cover removes it. A cover whose screen goes away is dropped.

blackout = blackout or { covers = {} }
local M = blackout

local function find_screen(uuid)
  for _, s in ipairs(hs.screen.allScreens()) do
    if s:getUUID() == uuid then return s end
  end
  return nil
end

function M.cover(uuid)
  if M.covers[uuid] then return true end
  local screen = find_screen(uuid)
  if not screen then return false end
  local canvas = hs.canvas.new(screen:fullFrame())
  canvas:appendElements({
    type = "rectangle", action = "fill",
    fillColor = { red = 0, green = 0, blue = 0, alpha = 1 },
    frame = { x = 0, y = 0, w = "100%", h = "100%" },
    trackMouseUp = true,
  })
  canvas:level(hs.canvas.windowLevels.screenSaver)
  canvas:behavior({ "canJoinAllSpaces", "stationary" })
  canvas:mouseCallback(function(_, message)
    if message == "mouseUp" then M.uncover(uuid) end
  end)
  canvas:show()
  M.covers[uuid] = canvas
  return true
end

function M.uncover(uuid)
  local canvas = M.covers[uuid]
  if canvas then
    canvas:delete()
    M.covers[uuid] = nil
  end
end

function M.clear()
  for uuid in pairs(M.covers) do M.uncover(uuid) end
  return true
end

function M.covered()
  local list = {}
  for uuid in pairs(M.covers) do list[#list + 1] = uuid end
  return list
end

-- Drop covers whose screen is gone.
if M.watcher then M.watcher:stop() end
M.watcher = hs.screen.watcher.new(function()
  local present = {}
  for _, s in ipairs(hs.screen.allScreens()) do present[s:getUUID()] = true end
  for uuid in pairs(M.covers) do
    if not present[uuid] then M.uncover(uuid) end
  end
end)
M.watcher:start()

-- URL form, for callers that cannot reach the message port:
--   hammerspoon://blackout?screen=<uuid>   hammerspoon://blackout?off=1
hs.urlevent.bind("blackout", function(_, params)
  if params.off then M.clear() elseif params.screen then M.cover(params.screen) end
end)

return M
