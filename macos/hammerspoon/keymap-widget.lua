-- keymap-widget.lua — live keymap widget on the portrait display's wallpaper.
-- Two hs.webviews render keymap-explorer's index.html in widget mode (the
-- Keebio Iris SE on top, the KOMAX macro pad below) and a flagsChanged
-- eventtap feeds them held-modifier state. The summoned overlay is Iris-only.
-- Spec: ~/.dotfiles/macos/keymap-explorer/live-keymap-widget-prd.md
-- Loaded from init.lua via dofile; exposed as the global `keymapWidget` for hs -c.

local M = {}

-- ---- placement constants (edit + hs.reload to adjust) ----------------------
local HTML = os.getenv("HOME") .. "/.dotfiles/macos/keymap-explorer/index.html"
local SCREEN_PATTERN = "S2725HS"          -- the portrait Dell, 1080x1920
-- rects are offsets into the portrait screen's frame
local RECTS = {
  ir = { x = 0, y = 60, w = 1080, h = 520 },     -- iris: 15u wide, shallow
  km = { x = 280, y = 640, w = 520, h = 660 },   -- komax: 5.25u x 6.25u, tall
}
-- Views the summoned overlay shows; the rest hide while it is up.
local OVERLAY = { ir = true }

-- ---- webviews --------------------------------------------------------------
local views = {}      -- board id -> hs.webview
local readyViews = {} -- JavaScript must wait for didFinishNavigation
local visible = true  -- recreated visible by default on every reload
local overlayScreen = nil -- UUID while summoned; wallpaper visibility is kept separately
local dragOffset = nil    -- {x, y} into the overlay screen's frame once dragged; nil = centered
local rememberPosition = false -- when on, summons and display moves keep dragOffset
local lastModsJS = "window.__setMods({cmd:false,alt:false,shift:false,ctrl:false,fn:false})"

local function applyPresentation(wv)
  local overlay = overlayScreen ~= nil
  wv:level(overlay and hs.drawing.windowLevels.floating or hs.drawing.windowLevels.desktopIcon)
  wv:transparent(true)
  wv:shadow(overlay)
  wv:behaviorAsLabels(overlay and {"canJoinAllSpaces", "stationary", "fullScreenAuxiliary"}
    or {"canJoinAllSpaces", "stationary"})
  if readyViews[wv] then
    wv:evaluateJavaScript('document.documentElement.classList.toggle("overlay",'
      .. tostring(overlay) .. ');window.dispatchEvent(new Event("resize"))')
  end
end

local function makeView(hash, initJS)
  local wv = hs.webview.new(hs.geometry.rect(0, 0, 100, 100))
  wv:windowStyle({ "borderless" })
  wv:level(hs.drawing.windowLevels.desktopIcon)
  wv:behaviorAsLabels({ "canJoinAllSpaces", "stationary" })
  wv:allowTextEntry(false)
  wv:shadow(false)
  wv:navigationCallback(function(action, webview)
    -- don't evaluateJavaScript before the page is ready (PRD edge case)
    if action == "didFinishNavigation" then
      readyViews[webview] = true
      webview:evaluateJavaScript(lastModsJS)
      if initJS then webview:evaluateJavaScript(initJS) end
      applyPresentation(webview)
    end
  end)
  wv:url("file://" .. HTML .. hash)
  return wv
end

views.ir = makeView("#widget")
views.km = makeView("#komax&widget")
M.views = views   -- reachable from `hs -c` for debugging

-- Resolve yabai's live numbering, not Hammerspoon's screen enumeration order.
local function displayScreen(index)
  local suffix = ""
  if index ~= nil then
    index = tonumber(index)
    if not index or index % 1 ~= 0 or index < 1 or index > 5 then return nil end
    suffix = " " .. index
  end
  local output, ok = hs.execute("/opt/homebrew/bin/yabai -m query --displays --display" .. suffix)
  if not ok then return nil end
  local decoded, display = pcall(hs.json.decode, output)
  if not decoded or type(display) ~= "table" or type(display.uuid) ~= "string" then return nil end
  return hs.screen.find(display.uuid)
end

-- Popup placement follows a screen UUID through display renumbering.
local function place()
  local screen
  if overlayScreen then
    screen = hs.screen.find(overlayScreen) or displayScreen() or hs.screen.mainScreen()
    if screen then overlayScreen = screen:getUUID() end
  else
    screen = hs.screen.find(SCREEN_PATTERN)
  end
  if not screen or (not overlayScreen and not visible) then
    for _, wv in pairs(views) do wv:hide() end
    return
  end
  local f = screen:frame()
  for id, wv in pairs(views) do
    local r = RECTS[id]
    if overlayScreen and not OVERLAY[id] then
      applyPresentation(wv)
      wv:hide()
      goto continue
    end
    if overlayScreen then
      local width = math.min(1080, f.w - 48)
      local height = math.min(520, f.h - 48, width * 520 / 1080)
      r = {x = (f.w - width) / 2, y = (f.h - height) / 2, w = width, h = height}
      if dragOffset then
        r.x = math.max(0, math.min(dragOffset.x, f.w - width))
        r.y = math.max(0, math.min(dragOffset.y, f.h - height))
      end
    end
    applyPresentation(wv)
    wv:frame(hs.geometry.rect(f.x + r.x, f.y + r.y, r.w, r.h))
    wv:show()
    ::continue::
  end
end

function M.toggle()
  visible = not visible
  place()
end

function M.toggleOverlay()
  if not rememberPosition then dragOffset = nil end -- otherwise every summon starts centered
  if overlayScreen then
    overlayScreen = nil
    -- Reset even if the wallpaper was hidden before summoning.
    for _, wv in pairs(views) do applyPresentation(wv) end
  else
    local screen = displayScreen() or hs.screen.mainScreen()
    if not screen then return end
    overlayScreen = screen:getUUID()
  end
  place()
end

-- Return a routing result for skhd's helper. A missing destination consumes
-- the action while summoned; it must never move the underlying app instead.
function M.moveToDisplay(index)
  if not overlayScreen then return "inactive" end
  local screen = displayScreen(index)
  if not screen then
    hs.alert.show("Keymap: display unavailable")
    return "unavailable"
  end
  overlayScreen = screen:getUUID()
  if not rememberPosition then dragOffset = nil end
  place()
  return "moved"
end

-- ---- optional drag mode for the summoned overlay (cmd+ctrl+alt+D) ----------
-- Off by default, so clicks on the overlay behave as before. While on, a
-- left-drag that starts inside the overlay moves it and is consumed; clicks
-- anywhere else pass through. The wallpaper widget never moves.
local mouseTypes = hs.eventtap.event.types
local grab = nil -- {dx, dy} from the overlay's top-left to the mouse while dragging

local function inside(p, fr)
  return p.x >= fr.x and p.x < fr.x + fr.w and p.y >= fr.y and p.y < fr.y + fr.h
end

M.dragTap = hs.eventtap.new({ mouseTypes.leftMouseDown, mouseTypes.leftMouseDragged,
  mouseTypes.leftMouseUp }, function(e)
  local t, p = e:getType(), e:location()
  local wv = views.ir
  if t == mouseTypes.leftMouseDown then
    local fr = wv:frame()
    if not overlayScreen or not inside(p, fr) then return false end
    grab = { dx = p.x - fr.x, dy = p.y - fr.y }
    return true
  end
  if not grab then return false end
  local fr = wv:frame()
  wv:frame(hs.geometry.rect(p.x - grab.dx, p.y - grab.dy, fr.w, fr.h))
  if t == mouseTypes.leftMouseUp then
    grab = nil
    local screen = overlayScreen and hs.screen.find(overlayScreen)
    if screen then
      local sf, nf = screen:frame(), wv:frame()
      dragOffset = { x = nf.x - sf.x, y = nf.y - sf.y }
    end
  end
  return true
end)

function M.toggleDrag()
  if M.dragTap:isEnabled() then
    M.dragTap:stop()
    grab = nil
    hs.alert.show("Keymap: drag off")
  else
    M.dragTap:start()
    hs.alert.show("Keymap: drag on")
  end
end

-- Put the overlay back in the middle of its display.
function M.recenterOverlay()
  dragOffset = nil
  if overlayScreen then place() end
end

-- Keep the dragged spot across dismiss/summon and Hyper + 1-5 moves.
function M.toggleRememberPosition()
  rememberPosition = not rememberPosition
  hs.alert.show(rememberPosition and "Keymap: remember spot on" or "Keymap: remember spot off")
end

-- ---- live modifiers: one eventtap fans out to every webview ----------------
local function b(v) return v and "true" or "false" end

M.modTap = hs.eventtap.new({ hs.eventtap.event.types.flagsChanged }, function(e)
  local f = e:getFlags()
  lastModsJS = string.format(
    "window.__setMods({cmd:%s,alt:%s,shift:%s,ctrl:%s,fn:%s})",
    b(f.cmd), b(f.alt), b(f.shift), b(f.ctrl), b(f.fn))
  for _, wv in pairs(views) do wv:evaluateJavaScript(lastModsJS) end
  return false
end)
M.modTap:start()
if not M.modTap:isEnabled() then
  hs.printf("keymap-widget: eventtap disabled — grant Accessibility to Hammerspoon; widget will render statically")
end

-- ---- optional per-keypress flash (toggle with cmd+ctrl+shift+K) ------------
-- Its own eventtap so that "off" means the tap is stopped — zero overhead,
-- not just filtered. keyDown/keyUp only; page flips a class, no re-render.
local KEYTOK = {
  space = "space", ["return"] = "enter", padenter = "enter", delete = "bksp",
  forwarddelete = "del", escape = "esc", tab = "tab",
  left = "left", right = "right", up = "up", down = "down",
  home = "home", ["end"] = "end", pageup = "pgup", pagedown = "pgdn",
}

local ktypes = hs.eventtap.event.types
M.keyTap = hs.eventtap.new({ ktypes.keyDown, ktypes.keyUp }, function(e)
  if e:getProperty(hs.eventtap.event.properties.keyboardEventAutorepeat) ~= 0 then
    return false  -- held-key repeats would just re-set the same class
  end
  local name = hs.keycodes.map[e:getKeyCode()]
  if not name then return false end
  local tok = KEYTOK[name]
      or (#name == 1 and name:lower())
      or (name:match("^f%d+$") and name)
      or (name:match("^pad.") and name)   -- KOMAX numpad: pad7, pad*, padclear
  if not tok then return false end
  local js = string.format("window.__flashKey(%q,%s)",
    tok, e:getType() == ktypes.keyDown and "true" or "false")
  for _, wv in pairs(views) do wv:evaluateJavaScript(js) end
  return false
end)

function M.toggleKeys()
  if M.keyTap:isEnabled() then
    M.keyTap:stop()
    -- clear any keycap left lit mid-hold
    for _, wv in pairs(views) do
      wv:evaluateJavaScript(
        "window.__pressed && window.__pressed.clear();" ..
        "document.querySelectorAll('.key.press').forEach(n=>n.classList.remove('press'))")
    end
    hs.printf("keymap-widget: key flash off")
  else
    M.keyTap:start()
    hs.printf("keymap-widget: key flash on")
  end
end

M.keyTap:start()   -- flash enabled by default; ⌘⌃⇧K or keymapWidget.toggleKeys() to flip

-- ---- phase B: live layer tracking from each board's raw HID broadcast ------
-- keymap-widget-hid.py blocking-reads a board's raw HID interface and prints
-- "L<n>" per layer change (the mrx firmware sends [0x4C, layer] on every
-- change and once at boot). One listener per board, each line routed to that
-- board's webview. A task dies on unplug/sleep; respawn with 2s→30s backoff,
-- fall back to the board's resting layer while down.
-- hidapi is installed for this Python version; Homebrew's unversioned
-- python3 can advance to a version without that module after an upgrade.
local HID_PY = "/opt/homebrew/bin/python3.14"
local HID_SCRIPT = os.getenv("HOME") .. "/.dotfiles/macos/scripts/keymap-widget-hid.py"
-- No KOMAX entry: it runs Keychron's stock firmware, which never sends the
-- 0x4C layer frame, so its view stays on its base layer.
local HID_BOARDS = {
  ir = { vid = "0xCB10", pid = "0x8256", fallback = 0 },  -- keebio/iris/rev8
}

local function setLayer(id, n)
  views[id]:evaluateJavaScript(string.format("window.__setLayer(%d)", n))
end

local function spawnHid(id)
  local board = HID_BOARDS[id]
  local started = hs.timer.secondsSinceEpoch()
  board.task = hs.task.new(HID_PY, function(_, _, stdErr)
    -- termination: board gone or listener died — fall back, retry with backoff
    setLayer(id, board.fallback)
    if stdErr and #stdErr > 0 then
      hs.printf("keymap-widget hid[%s]: %s", id, (stdErr:gsub("%s+$", "")))
    end
    if hs.timer.secondsSinceEpoch() - started > 10 then board.backoff = 2 end
    board.timer = hs.timer.doAfter(board.backoff, function() spawnHid(id) end)
    board.backoff = math.min(board.backoff * 2, 30)
  end, function(_, stdOut)
    for n in stdOut:gmatch("L(%d+)") do setLayer(id, tonumber(n)) end
    return true
  end, { HID_SCRIPT, board.vid, board.pid })
  board.task:start()
end

for id, board in pairs(HID_BOARDS) do
  board.backoff = 2
  spawnHid(id)
end
M.hidBoards = HID_BOARDS   -- reachable from `hs -c` for debugging

-- ---- wiring ----------------------------------------------------------------
M.screenWatcher = hs.screen.watcher.new(place)
M.screenWatcher:start()

-- kill the listeners on hs.reload so the respawned config doesn't race zombies
hs.shutdownCallback = function()
  for _, board in pairs(HID_BOARDS) do
    if board.timer then board.timer:stop() end
    if board.task then board.task:terminate() end
  end
end

hs.hotkey.bind({ "cmd", "ctrl" }, "K", M.toggle)
hs.hotkey.bind({ "cmd", "ctrl", "shift" }, "K", M.toggleKeys)
hs.hotkey.bind({ "cmd", "ctrl", "alt" }, "K", M.toggleOverlay)
hs.hotkey.bind({ "cmd", "ctrl", "alt" }, "D", M.toggleDrag)

place()

keymapWidget = M
return M
