-- blackout.lua: cover one chosen screen with a black window.
-- Driven by monitor-mode.sh blackout <screen>, through `hs -c` or, when the
-- message port does not answer, the hammerspoon://blackout URL.
-- Replies are tokens: covered | noscreen | cleared. The URL form cannot reply,
-- so its handler writes the same token to ~/.local/state/monitor-mode/blackout.result,
-- which the script reads. A click on a cover removes it. A cover whose screen goes away is dropped.

blackout = blackout or { covers = {} }
local M = blackout

local function find_screen(uuid)
  for _, s in ipairs(hs.screen.allScreens()) do
    if s:getUUID() == uuid then return s end
  end
  return nil
end

function M.cover(uuid)
  if M.covers[uuid] then return "covered" end
  local screen = find_screen(uuid)
  if not screen then return "noscreen" end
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
  return "covered"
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
  return "cleared"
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
  for _, s in ipairs(hs.screen.allScreens()) do present[s:getUUID()] = s end
  for uuid, canvas in pairs(M.covers) do
    if present[uuid] then canvas:frame(present[uuid]:fullFrame()) else M.uncover(uuid) end
  end
end)
M.watcher:start()

-- URL form, for callers that cannot reach the message port:
--   hammerspoon://blackout?screen=<uuid>   hammerspoon://blackout?off=1
hs.urlevent.bind("blackout", function(_, params)
  local token = "noscreen"
  if params.off then token = M.clear() elseif params.screen then token = M.cover(params.screen) end
  local f = io.open(os.getenv("HOME") .. "/.local/state/monitor-mode/blackout.result", "w")
  if f then f:write(token .. "\n"); f:close() end
end)

return M
