-- World map: the route ahead as numbered waypoints joined by a line, starting where
-- you stand (the current step's dot is the accent colour, the line to it solid; the
-- steps after it are lighter).
--
-- Drawn on a frame of its own on the map canvas, textures and lines only: no pins,
-- so nothing here is a protected call in combat (MapPins has to wait for it to end).
-- API (wow-ui-source branch forever): WorldMapFrame:AddDataProvider(provider);
-- MapCanvasDataProviderMixin:OnMapChanged / OnCanvasScaleChanged / RefreshAllData;
-- MapCanvasMixin:GetCanvas(), :GetCanvasScale(), :GetPinFrameLevelsManager()
-- :GetValidFrameLevel(type); Frame:CreateLine(), Line:SetStartPoint / SetEndPoint /
-- SetThickness (Blizzard_FlightMap draws its routes the same way);
-- C_Map.GetPlayerMapPosition(map, "player").
local _, ns = ...
local MR = ns:NewModule("MapRoute")

MR.AHEAD = 10      -- steps drawn after the current one
MR.MERGE = 0.004   -- points this close on the map (0..1) are one waypoint ("3-4")
MR.DOT = 18        -- dot size and line thickness on screen, whatever the zoom
MR.LINE = 3
MR.ICON = 24       -- a trip's stop (a flight master, a teleporter, where it lands)
local ACCENT = { 1, 0.48, 0.1 }
MR.ACCENT = ACCENT
local AHEAD_COLOR = { 1, 0.86, 0.55 }
MR.AHEAD_COLOR = AHEAD_COLOR

-- The trip's stops on the way to the current step, in order (MR.Points' `lead`): for
-- each ride, where you take it (its icon: the flight master's wing, the boat's sail,
-- a teleporter's portal) and where it puts you (the landing icon); a cave's way in, a
-- path to follow (its points: a tunnel and a swim the map data lacks, a path up a
-- hill). A way on foot has no landing icon: that is for rides and teleporters. A
-- hearth is cast where you stand: only its landing. Pure.
-- { { spot, title, icon, landing, bend }, ... }; empty when the trip is a walk.
-- way: the way on foot of the trip's last walk (MR.WayAhead), drawn as bends after
-- the last stop: the walk from the tunnel's end on to the Hinterlands.
local LAND = { fly = "Land at %s", transit = "The boat puts you here", hearth = "You arrive here" }
function MR.TripPoints(trip, way)
  local out = {}
  if not (trip and trip.legs and #trip.legs > 1 and ns.Travel) then return out end
  for _, l in ipairs(ns.Travel.Lines(trip)) do
    local k = l.kind
    if k == "fly" or k == "transit" or k == "hearth" then
      local icon = (k == "transit" and (l.foot and "path" or l.oneway and "teleport")) or k
      if k ~= "hearth" and l.spot then out[#out + 1] = { spot = l.spot, title = l.text, icon = icon } end
      if l.to and l.foot then
        -- no ride: the line goes on to where the way comes out, no landing icon
        out[#out + 1] = { spot = l.to, title = "You come out here" }
      elseif l.to then
        local title = icon == "teleport" and ("Where it puts you (" .. l.text .. ")")
          or (k == "fly" and l.land and LAND.fly:format(l.land)) or LAND[k] or LAND.hearth
        out[#out + 1] = { spot = l.to, title = title, icon = "landing", landing = true }
      end
    elseif k == "path" and l.way then
      -- a path to follow (a tunnel and a swim): the line through its points, the
      -- path icon where it starts, a plain dot where it ends, the bends without one
      for i, s in ipairs(l.way) do
        out[#out + 1] = { spot = s, title = l.text, icon = i == 1 and "path" or nil, bend = i > 1 and i < #l.way or nil }
      end
    elseif l.spot then
      out[#out + 1] = { spot = l.spot, title = l.text, icon = k }
    end
  end
  for _, s in ipairs(way or {}) do out[#out + 1] = { spot = s, title = "On the way", bend = true } end
  return out
end

-- The way on foot of the trip's last walk, when it follows a ride, a tunnel or a
-- path (the line otherwise stops at that stop, and the goal may be on the next map):
-- spots on the walk's start map or its goal's (none where neither shows them), the
-- start and the goal themselves left out. Searched on the map data (Engine/Nav) a
-- few milliseconds at a time (MR.StepWay); nil until it is ready, or when there is
-- no way. ns.Game.geo: world (cont, wx, wy) and mapPos (back to percent).
MR.WAY_MIN_YARDS = 100 -- a shorter walk: the straight line does
MR.WAY_BUDGET_MS = 4
local wayJob, wayDone = nil, { key = nil, spots = nil }
local function keyOf(s) return ("%d:%.1f:%.1f"):format(s.map, s.x, s.y) end

function MR.WayAhead(trip)
  local legs = trip and trip.legs
  local last = legs and legs[#legs]
  local N, geo = ns.Nav, ns.Game and ns.Game.geo
  if not last or #legs < 2 or last.mode ~= "walk" or last.follow or last.enter or not N or not geo then return nil end
  local key = keyOf(last.from) .. ">" .. keyOf(last.to)
  if wayDone.key == key then return wayDone.spots end
  if wayJob and wayJob.key == key then return nil end
  local c1, ax, ay = geo.world(last.from.map, last.from.x, last.from.y)
  local c2, bx, by = geo.world(last.to.map, last.to.x, last.to.y)
  if not c1 or c1 ~= c2 or not N.Graph(c1) then wayDone = { key = key }; return nil end
  local dx, dy = bx - ax, by - ay
  if dx * dx + dy * dy < MR.WAY_MIN_YARDS * MR.WAY_MIN_YARDS then wayDone = { key = key }; return nil end
  local j = { key = key, cont = c1, maps = { last.from.map, last.to.map } }
  j.co = coroutine.create(function()
    return N.Route(c1, ax, ay, bx, by, function()
      if (debugprofilestop and debugprofilestop() or os.clock() * 1000) > j.deadline then coroutine.yield() end
    end)
  end)
  wayJob = j
  return nil
end

-- Run the search a few ms; true when it finished now (draw again).
function MR.StepWay(budget)
  local j = wayJob
  if not j then return false end
  j.deadline = (debugprofilestop and debugprofilestop() or os.clock() * 1000) + (budget or MR.WAY_BUDGET_MS)
  local ok, pts = coroutine.resume(j.co)
  if ok and coroutine.status(j.co) ~= "dead" then return false end
  wayJob = nil
  local spots
  if ok and pts then
    pts = ns.Nav.Simplify(pts)
    spots = {}
    for i = 2, #pts - 1 do
      for _, m in ipairs(j.maps) do
        local x, y = ns.Game.geo.mapPos(j.cont, pts[i].x, pts[i].y, m)
        if x and x >= 0 and x <= 100 and y >= 0 and y <= 100 then spots[#spots + 1] = { map = m, x = x, y = y }; break end
      end
    end
  elseif not ok then
    ns.Log("debug", "map way ahead: " .. tostring(pts))
  end
  wayDone = { key = j.key, spots = spots }
  return true
end

-- The waypoints of `steps` from step `from` on, placed on a map. Pure.
--   project(spot) -> x, y (0..1) or nil when the spot is not on the map
--   lead          optional: where the trip goes first on the way to the current step,
--                 drawn before it: { spot, title } (the flight master), or a list of
--                 them with icons (MR.TripPoints)
-- Returns { { x, y, n, last, title, current, travel, icon, gap }, ... }: n..last are
-- the step numbers at the point; gap = a point before it is off this map (no line to it).
function MR.Points(steps, from, project, lead, ahead)
  local out, gap = {}, false
  if not steps or not from then return out end
  local stops = lead and (lead.spot and { lead } or lead) or {}
  for _, t in ipairs(stops) do
    local x, y = project(t.spot)
    if x then
      out[#out + 1] = { x = x, y = y, title = t.title, travel = true, icon = t.icon, landing = t.landing, bend = t.bend, gap = gap }
      gap = false
    else
      gap = #out > 0
    end
  end
  for i = from, math.min(#steps, from + (ahead or MR.AHEAD)) do
    local st = steps[i]
    local x, y
    if st.spot then x, y = project(st.spot) end
    if not x then
      gap = #out > 0
    else
      local prev = out[#out]
      if prev and not gap and not prev.travel and math.abs(prev.x - x) <= MR.MERGE and math.abs(prev.y - y) <= MR.MERGE then
        prev.last = i
      else
        out[#out + 1] = { x = x, y = y, n = i, last = i, title = st.title, current = i == from, gap = gap }
      end
      gap = false
    end
  end
  return out
end

-- "3", or "3-4" for steps at one place
function MR.Label(p)
  if not p.n then return "" end
  if p.last and p.last ~= p.n then return p.n .. "-" .. p.last end
  return tostring(p.n)
end

-- What a waypoint is, for its tooltip: the step(s) at it and what to do there. Pure.
-- Returns { { text, r, g, b }, ... }; the first is the title.
function MR.TooltipLines(steps, p)
  local out = {}
  if p.travel or not p.n then
    out[1] = { p.title or "On the way", 1, 0.82, 0 }
    return out
  end
  for i = p.n, p.last or p.n do
    local st = steps and steps[i]
    if st then
      local c = i == p.n and p.current and ACCENT or { 1, 0.82, 0 }
      out[#out + 1] = { ("%d. %s"):format(i, st.title or "?"), c[1], c[2], c[3] }
      for _, l in ipairs(st.lines or {}) do
        if l.text and not l.also then
          local text = l.text
          if l.need and l.need > 1 then text = ("%s (%d/%d)"):format(text, l.have or 0, l.need) end
          local v = l.done and 0.5 or 1
          out[#out + 1] = { "  " .. text, v, v, v }
        end
      end
    end
  end
  return out
end

-- Hovering a waypoint shows MR.TooltipLines; clicks go through to the map below.
function MR.Hoverable(f)
  if f.EnableMouse then f:EnableMouse(true) end
  if f.SetMouseClickEnabled then f:SetMouseClickEnabled(false) end
  f:SetScript("OnEnter", function(self)
    if not GameTooltip or not self.point then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    for k, l in ipairs(MR.TooltipLines(ns.steps, self.point)) do
      if k == 1 then GameTooltip:SetText(l[1], l[2], l[3], l[4]) else GameTooltip:AddLine(l[1], l[2], l[3], l[4]) end
    end
    GameTooltip:Show()
  end)
  f:SetScript("OnLeave", function(self)
    if GameTooltip and GameTooltip:IsOwned(self) then GameTooltip:Hide() end
  end)
end

-- --- drawing ------------------------------------------------------------------------

local Provider = {}
local layer -- the frame on the canvas, with pools of waypoints and lines

-- (not on the taxi: the flight follows its own path; the route shows again on landing)
local function enabled()
  return ns.db and ns.db.settings.mapRoute and (not ns.Viewer or ns.Viewer.Shown())
    and not (ns.Game.OnTaxi and ns.Game.OnTaxi())
end

local function lead()
  local trip = ns.trip
  if not trip or not trip.legs or #trip.legs <= 1 then return nil end
  local stops = MR.TripPoints(trip, MR.WayAhead(trip))
  if #stops > 0 then return stops end
  local spot, title = ns.Travel.NextSpot(trip)
  return spot and { spot = spot, title = title } or nil
end

-- The frame level for a layer of lines on the map: over the art of the explored areas,
-- which the client draws as pins from level 2000 up (Blizzard_WorldMap.lua:
-- PIN_FRAME_LEVEL_MAP_EXPLORATION). A level counted from the canvas is under it.
function MR.LayerLevel(map, canvas)
  local fl = map.GetPinFrameLevelsManager and map:GetPinFrameLevelsManager()
  if fl and fl.GetValidFrameLevel then
    local ok, v = pcall(fl.GetValidFrameLevel, fl, "PIN_FRAME_LEVEL_MAP_HIGHLIGHT")
    if ok and v then return v end
  end
  return (canvas:GetFrameLevel() or 1) + 1
end

local function ensureLayer(map)
  if layer then return layer end
  local canvas = map:GetCanvas()
  layer = CreateFrame("Frame", nil, canvas)
  layer:SetAllPoints(canvas)
  layer:SetFrameLevel(MR.LayerLevel(map, canvas))
  layer.dots, layer.lines = {}, {}
  local acc = 0
  layer:SetScript("OnUpdate", function(_, elapsed)
    -- the way ahead: a few ms a frame while it is searched, drawn when it is ready
    if MR.StepWay() then MR.drawn = nil; MR.Tick(); return end
    acc = acc + (elapsed or 0)
    if acc >= 0.2 then acc = 0; MR.Tick() end
  end)
  return layer
end

local function item(pool, i, make)
  local v = pool[i]
  if not v then v = make(); pool[i] = v end
  v:Show()
  return v
end

local function hideFrom(pool, n)
  for i = n, #pool do pool[i]:Hide() end
end

local function placeLine(l, ax, ay, bx, by, color, alpha, thick)
  local w, h = layer:GetWidth() or 0, layer:GetHeight() or 0
  l:SetStartPoint("TOPLEFT", layer, ax * w, -ay * h)
  l:SetEndPoint("TOPLEFT", layer, bx * w, -by * h)
  l:SetThickness(thick)
  l:SetColorTexture(color[1], color[2], color[3], alpha)
end

local function scale(map)
  local s = map.GetCanvasScale and map:GetCanvasScale()
  return (type(s) == "number" and s > 0) and s or 1
end

local function playerXY(mapID)
  if not (C_Map and C_Map.GetPlayerMapPosition) then return nil end
  local v = C_Map.GetPlayerMapPosition(mapID, "player")
  if not v then return nil end
  local x, y
  if v.GetXY then x, y = v:GetXY() else x, y = v.x, v.y end
  x, y = ns.Util.plain(x), ns.Util.plain(y) -- secret in some places
  if type(x) ~= "number" or type(y) ~= "number" or (x == 0 and y == 0) then return nil end
  return x, y
end

-- Draw the route on `map` (a MapCanvas). Returns the points drawn.
function MR.Draw(map)
  local mapID = map and map.GetMapID and map:GetMapID()
  if not mapID then return {} end
  ensureLayer(map)
  local way = ns.Ground and ns.Ground.Leading() or nil
  MR.drawn = { steps = ns.steps, from = ns.stepIndex, trip = ns.trip, map = mapID, on = enabled(), way = way }
  local pts = {}
  if enabled() and ns.steps and ns.stepIndex then
    pts = MR.Points(ns.steps, ns.stepIndex, function(spot) return ns.Game.geo.onMap(spot, mapID) end, lead())
  end
  local s = scale(map)
  local thick = MR.LINE / s
  local w, h = layer:GetWidth() or 0, layer:GetHeight() or 0
  local nl = 0
  for i, p in ipairs(pts) do
    -- a waypoint: a small frame at 1 / zoom, so it keeps its size on screen (its
    -- anchor offsets are in its own scale: times the zoom)
    local d = item(layer.dots, i, function()
      local f = CreateFrame("Frame", nil, layer)
      f:SetSize(MR.DOT, MR.DOT)
      f.dot = f:CreateTexture(nil, "OVERLAY")
      f.dot:SetTexture("Interface\\AddOns\\Lvls\\Media\\Dot")
      f.dot:SetAllPoints(f)
      f.icon = f:CreateTexture(nil, "OVERLAY")
      f.icon:SetTexture("Interface\\AddOns\\Lvls\\Media\\Icons")
      f.icon:SetAllPoints(f)
      f.label = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      f.label:SetPoint("CENTER", f, "CENTER", 0, 0)
      f.label:SetTextColor(0.1, 0.1, 0.1)
      MR.Hoverable(f)
      return f
    end)
    local c = (p.current or p.travel) and ACCENT or AHEAD_COLOR
    d.dot:SetVertexColor(c[1], c[2], c[3])
    -- a stop of the trip with an icon: the icon, a size up, instead of the dot
    if p.icon and ns.Viewer and ns.Viewer.IconCoords then
      d.icon:SetTexCoord(ns.Viewer.IconCoords(p.icon))
      d.icon:Show(); d.dot:Hide()
      d:SetSize(MR.ICON, MR.ICON)
    else
      d.icon:Hide(); d.dot:Show()
      d:SetSize(MR.DOT, MR.DOT)
    end
    d:SetAlpha((p.current or p.travel) and 1 or 0.85)
    if p.bend then d:Hide() end -- a bend in a path: only the line
    d:SetScale(1 / s)
    d:ClearAllPoints()
    d:SetPoint("CENTER", layer, "TOPLEFT", p.x * w * s, -p.y * h * s)
    d.label:SetText(MR.Label(p))
    d.point = p
    local prev = pts[i - 1]
    if prev and not p.gap then
      nl = nl + 1
      local l = item(layer.lines, nl, function() return layer:CreateLine(nil, "ARTWORK") end)
      local near = p.current or prev.travel
      placeLine(l, prev.x, prev.y, p.x, p.y, near and ACCENT or AHEAD_COLOR, near and 0.9 or 0.6, thick)
    end
  end
  hideFrom(layer.dots, #pts + 1)
  -- from where you stand to the first waypoint (the way on foot draws that stretch
  -- itself when it leads there, around the walls: UI/Ground.lua)
  layer.playerLine = nil
  local first = pts[1]
  if first and (first.current or first.travel) and not first.gap and not way then
    local px, py = playerXY(mapID)
    if px then
      nl = nl + 1
      local l = item(layer.lines, nl, function() return layer:CreateLine(nil, "ARTWORK") end)
      placeLine(l, px, py, first.x, first.y, ACCENT, 0.9, thick)
      layer.playerLine = { line = l, x = first.x, y = first.y, thick = thick, map = mapID }
    end
  end
  hideFrom(layer.lines, nl + 1)
  return pts
end

-- While the map is open: draw again when the plan moved on, else follow the player.
function MR.Tick()
  local map = MR.provider and MR.provider:GetMap()
  if not map or not layer then return end
  local d = MR.drawn or {}
  local mapID = map:GetMapID()
  -- MR.drawn = nil: draw again (the way ahead is ready)
  if d.steps ~= ns.steps or d.from ~= ns.stepIndex or d.trip ~= ns.trip or d.map ~= mapID or d.on ~= enabled()
    or d.way ~= (ns.Ground and ns.Ground.Leading() or nil) then
    MR.Draw(map)
    return
  end
  local pl = layer.playerLine
  if pl then
    local px, py = playerXY(mapID)
    if px then placeLine(pl.line, px, py, pl.x, pl.y, ACCENT, 0.9, pl.thick) else pl.line:Hide() end
  end
end

function Provider:RemoveAllData()
  if layer then hideFrom(layer.dots, 1); hideFrom(layer.lines, 1); layer.playerLine = nil end
end

function Provider:RefreshAllData()
  MR.Draw(self:GetMap())
end

function Provider:OnMapChanged() self:RefreshAllData() end
function Provider:OnCanvasScaleChanged() self:RefreshAllData() end
function Provider:OnCanvasSizeChanged() self:RefreshAllData() end

function MR.Attach()
  if MR.provider or not WorldMapFrame or not WorldMapFrame.AddDataProvider or not MapCanvasDataProviderMixin then
    return MR.provider ~= nil
  end
  local p = CreateFromMixins and CreateFromMixins(MapCanvasDataProviderMixin) or {}
  for k, v in pairs(Provider) do p[k] = v end
  WorldMapFrame:AddDataProvider(p)
  MR.provider = p
  return true
end

ns.Events.On("LVLS_LOADED", function() MR.Attach() end)
