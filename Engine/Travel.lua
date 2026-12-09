-- Travel: the fastest way from here to a spot, as legs ("Fly to Lakeshire", "Take
-- the boat to Auberdine", "Hearth to Goldshire", "Enter Jasperlode Mine", walk).
-- Pure; everything about the world comes in through ctx:
--
--   ctx.geo        Engine/Geo resolver (world positions, map sizes)
--   ctx.speed      yards per second on foot / mounted
--   ctx.fly        discovered flight points: { { id, name, spot, npc = {kind,id,name} }, ... }
--   ctx.flyTime    function(fromId, toId) -> measured seconds or nil
--   ctx.transit    links: { { a = spot, b = spot, title_ab, title_ba, secs, oneway, foot, via }, ... }
--                  (foot: a way on foot the map data lacks, a tunnel or a swim, not a ride;
--                  via: its course from a to b, { spot, ... } between them: the trip
--                  follows it, and joins it where you are when you are on it)
--   ctx.ports      ways to port yourself (hearthstone, Astral Recall, a mage's
--                  teleports, Teleport: Moonglade): { { id, title, spot, secs = cast
--                  and loading, cd = the full cooldown, ready = seconds until it can
--                  be used (0: now), reagent = true when it uses one up }, ... }
--   ctx.entrance   function(spot) -> { spot = entrance, name } when the spot is inside
--                  a cave / building whose way in is known, else nil
--   ctx.path       function(spot) -> { title, points = { spot, ... } } a recorded path
--                  that ends at the spot (up a hill, through a mine), else nil
--   ctx.walk       function(a, b) -> yards on foot around walls and mountains
--                  (Engine/Nav), nil when not known: the straight line stands in
--   ctx.pieces     function(spot) -> { [land] = true } the lands of the map data the
--                  spot is on (Engine/Nav N.Pieces), nil when not known. Spots on
--                  lands that do not meet have no way on foot between them: no walk
--                  from Darkshore across the sea to Teldrassil, take the boat. Only
--                  lands a flight point or a transit end is on count: a land with
--                  neither (an islet) you swam to, and can swim from.
--
-- Method: Dijkstra over start, goal, flight points, transit ends and the ports'
-- spots. Walking connects any two of them on the same continent; flights connect
-- discovered flight points on one continent (all of a faction's points are linked
-- there); transit links connect their two ends.
-- A walk is first priced as the straight line, which is never longer than the way
-- on foot. The walks of the best trip are then measured on foot (ctx.walk) and the
-- search runs again, until the best trip has only measured walks: then it is the
-- best by the real ways too (Ironforge to the Wetlands is 2200 yards straight,
-- 3800 around the mountains: the flight to Menethil wins). Only a few walks are
-- measured, not every pair.
local _, ns = ...
local T = ns:NewModule("Travel")
local G = ns.Geo

T.FLY_SPEED = 25     -- yards per second, straight-line equivalent (routes bend)
T.FLY_OVERHEAD = 20  -- seconds: talk, take off, land
T.HEARTH_SECS = 15   -- cast and loading (a port without its own)
-- A port is not free: what it costs is charged on top of its seconds, so it is used
-- only when it wins at least that much over the next best way.
T.COOLDOWN_SHARE = 0.1 -- of the cooldown: a 60-minute hearthstone must win 6 minutes,
                       --   Astral Recall's 15 minutes 90 s (it is not there for the next trip)
T.REAGENT_SECS = 60    -- a port that uses up a reagent (a Rune of Teleportation: money, bags)
T.TRANSIT_SECS = 150 -- waiting and riding when a link has no measured time
T.MEASURE_ROUNDS = 8 -- searches at most, measuring the best trip's walks on foot

-- What using a port costs, in seconds on top of its own.
function T.PortCost(p)
  return (p.cd or 0) * T.COOLDOWN_SHARE + (p.reagent and T.REAGENT_SECS or 0)
end

-- The ports usable now: `usable` { [id] = true } (the route's simulation says which),
-- or, without it, the ones ready now.
local function usablePort(p, usable)
  if usable then return usable[p.id] == true end
  return (p.ready or 0) <= 0
end
T.UsablePort = usablePort

local function continent(geo, spot)
  if not geo or not geo.world then return spot.map end
  local c = geo.world(spot.map, spot.x, spot.y)
  return c or spot.map
end

-- The lands that count (see ctx.pieces): { [land] = true } of the nodes' pieces.
local function linkedLands(nodes)
  local out = {}
  for _, n in ipairs(nodes) do
    if (n.kind == "fly" or n.kind == "transit") and n.pieces then
      for k in pairs(n.pieces) do out[k] = true end
    end
  end
  return out
end

local function counts(p, linked)
  for k in pairs(p) do if linked[k] then return true end end
  return false
end

-- True when the map data says there is no way on foot between the two spots: both
-- are on it, their lands do not meet (ctx.pieces) and both lands count (`linked`).
-- pa / pb: the lands when already looked up.
local function apart(ctx, linked, a, b, pa, pb)
  if not ctx.pieces then return false end
  pa = pa or ctx.pieces(a)
  if not pa or not counts(pa, linked) then return false end
  pb = pb or ctx.pieces(b)
  if not pb or not counts(pb, linked) then return false end
  for k in pairs(pa) do if pb[k] then return false end end
  return true
end

-- Straight-line yards on foot, math.huge when there is no way on foot at all.
local function footDistance(geo, ctx, linked, a, b, pa, pb)
  if apart(ctx, linked, a, b, pa, pb) then return math.huge end
  return G.Distance(geo, a, b)
end

T.VIA_JOIN = 80   -- yards: this close to a foot link's course, you are on it
T.VIA_REACH = 20  -- yards: a point of the course this close is reached (the arrow
                  --   moves on at 12, UI/Arrow.lua AR.LEG_YARDS)

-- A foot link's course: { a, via..., b }, or from b back to a.
local function course(l, back)
  local pts = { l.a }
  for _, p in ipairs(l.via or {}) do pts[#pts + 1] = p end
  pts[#pts + 1] = l.b
  if back then
    local r = {}
    for i = #pts, 1, -1 do r[#r + 1] = pts[i] end
    pts = r
  end
  return pts
end

-- Joining a course `pts` (in the order it is walked) from `from`: the index of the
-- point to walk to first (the end of the stretch you are nearest, or the one after
-- it once that is reached), the yards from you along the rest of it, its whole
-- length and how far you are from it. Distances only (G.Distance): the foot of the
-- perpendicular from the triangle's sides.
local function join(geo, from, pts)
  local total, near, k = 0, math.huge, nil
  for i = 1, #pts - 1 do
    local a, b = pts[i], pts[i + 1]
    local L, da, db = G.Distance(geo, a, b), G.Distance(geo, from, a), G.Distance(geo, from, b)
    if L == math.huge or da == math.huge then return nil end
    total = total + L
    local d = math.min(da, db)
    if L > 0 then
      local t = (da * da - db * db + L * L) / (2 * L)
      if t > 0 and t < L then d = math.sqrt(math.max(0, da * da - t * t)) end
    end
    if d <= near then near, k = d, i + 1 end -- a tie: the later stretch, you are past the point
  end
  if not k then return nil end
  if k < #pts and G.Distance(geo, from, pts[k]) <= T.VIA_REACH then k = k + 1 end
  local rest = G.Distance(geo, from, pts[k])
  for i = k, #pts - 1 do rest = rest + G.Distance(geo, pts[i], pts[i + 1]) end
  return k, rest, total, near
end

local function slice(pts, k)
  local out = {}
  for i = k, #pts do out[#out + 1] = pts[i] end
  return out
end

-- Fastest trip. Returns { legs = { { mode, from, to, title, secs } }, secs, walk }.
function T.Plan(from, to, ctx)
  local geo, speed = ctx.geo, ctx.speed or 7
  local nodes = {}
  local function add(n)
    nodes[#nodes + 1] = n; n.i = #nodes; n.cont = continent(geo, n.spot)
    n.pieces = ctx.pieces and ctx.pieces(n.spot)
    return n
  end
  local start = add({ kind = "start", spot = from })
  local goal = add({ kind = "goal", spot = to })
  local flyNodes = {}
  for _, f in ipairs(ctx.fly or {}) do
    flyNodes[#flyNodes + 1] = add({ kind = "fly", fly = f, spot = f.spot })
  end
  local edges = {} -- [i] = { { j, secs, leg }, ... }
  local function edge(a, b, secs, leg, yards)
    edges[a.i] = edges[a.i] or {}
    table.insert(edges[a.i], { b.i, secs, leg, yards })
  end
  local onWay = false -- you stand on a foot link's course, away from both its ends
  for _, l in ipairs(ctx.transit or {}) do
    local a, b = add({ kind = "transit", spot = l.a }), add({ kind = "transit", spot = l.b })
    local secs = l.secs or T.TRANSIT_SECS
    local ab, ba = l.via and course(l), l.via and course(l, true)
    local tab, tba = l.title_ab or "Take the boat", l.title_ba or "Take the boat"
    edge(a, b, secs, { mode = "transit", title = tab, oneway = l.oneway or nil, foot = l.foot or nil, pts = ab and slice(ab, 2) })
    if not l.oneway then edge(b, a, secs, { mode = "transit", title = tba, foot = l.foot or nil, pts = ba and slice(ba, 2) }) end
    -- on the course (in the cove, in the tunnel): on from here, not from an end
    if l.foot and ab then
      local ways = { { ab, b, tab } }
      if not l.oneway then ways[2] = { ba, a, tba } end
      for _, c in ipairs(ways) do
        local k, rest, total, near = join(geo, from, c[1])
        if k and near <= T.VIA_JOIN and total > 0 then
          edge(start, c[2], secs * rest / total, { mode = "transit", title = c[3], foot = true, pts = slice(c[1], k) })
          if G.Distance(geo, from, l.a) > T.VIA_JOIN and G.Distance(geo, from, l.b) > T.VIA_JOIN then onWay = true end
        end
      end
    end
  end
  for _, p in ipairs(ctx.ports or {}) do
    if p.spot and usablePort(p) then
      local h = add({ kind = "port", spot = p.spot })
      local cost = T.PortCost(p)
      edge(start, h, (p.secs or T.HEARTH_SECS) + cost, { mode = "hearth", title = p.title or "Hearth", port = p.id, cost = cost })
    end
  end
  for i = 1, #flyNodes do
    for j = 1, #flyNodes do
      local a, b = flyNodes[i], flyNodes[j]
      if i ~= j and a.cont == b.cont then
        local secs = ctx.flyTime and ctx.flyTime(a.fly.id, b.fly.id)
        if not secs then secs = G.Distance(geo, a.spot, b.spot) / T.FLY_SPEED + T.FLY_OVERHEAD end
        edge(a, b, secs, { mode = "fly", title = "Fly to " .. (b.fly.name or "?"), npc = a.fly.npc, node = b.fly.id, nodeName = b.fly.name })
      end
    end
  end
  -- walking between everything on the same continent (never out of the goal; not
  -- off a foot link's course you are on: in the tunnel, the way out is the tunnel)
  local linked = linkedLands(nodes)
  for _, a in ipairs(nodes) do
    if a ~= goal and not (a == start and onWay) then
      for _, b in ipairs(nodes) do
        if a ~= b and b ~= start and a.cont == b.cont then
          local d = footDistance(geo, ctx, linked, a.spot, b.spot, a.pieces, b.pieces)
          if d < math.huge then edge(a, b, d / speed, { mode = "walk" }, d) end -- yards: not measured yet
        end
      end
    end
  end
  -- the way on foot between two nodes, measured once
  local function measure(e, a)
    e[4] = nil
    local y = ctx.walk and ctx.walk(nodes[a].spot, nodes[e[1]].spot)
    if y and y > 0 and y < math.huge then e[2] = y / speed end
  end
  -- Dijkstra (few dozen nodes: a linear scan is enough)
  local dist, prev, prevLeg, prevEdge
  local function search()
    local done = {}
    dist, prev, prevLeg, prevEdge = {}, {}, {}, {}
    dist[start.i] = 0
    while true do
      local u, best
      for i = 1, #nodes do
        if not done[i] and dist[i] and (not best or dist[i] < best) then u, best = i, dist[i] end
      end
      if not u or u == goal.i then break end
      done[u] = true
      for _, e in ipairs(edges[u] or {}) do
        local v, w = e[1], e[2]
        local nd = best + w
        if not dist[v] or nd < dist[v] then dist[v], prev[v], prevLeg[v], prevEdge[v] = nd, u, e[3], e end
      end
    end
  end
  local measured = true
  for _ = 1, T.MEASURE_ROUNDS do
    if not measured then break end
    search()
    measured = false
    local v = goal.i
    while ctx.walk and dist[goal.i] and prev[v] do
      local e = prevEdge[v]
      if e[4] then measure(e, prev[v]); measured = true end
      v = prev[v]
    end
  end
  if measured then search() end -- the last round's measures counted
  -- walking all the way, on foot (the straight line when the way is not known;
  -- math.huge when there is no way on foot)
  local walk = footDistance(geo, ctx, linked, from, to, start.pieces, goal.pieces) / speed
  local direct
  for _, e in ipairs(edges[start.i] or {}) do if e[1] == goal.i then direct = e end end
  if direct then
    if direct[4] then measure(direct, start.i) end
    walk = direct[2]
  end
  if onWay then walk = math.huge end
  if not dist[goal.i] then
    -- no way at all that we know of (no boat, no flight point you have) on one
    -- continent: the straight line, as before the map data knew better
    local straight = G.Distance(geo, from, to) / speed
    if walk < math.huge or straight == math.huge then return { legs = {}, secs = math.huge, walk = walk } end
    return { legs = { { mode = "walk", from = from, to = to, secs = straight } }, secs = straight, walk = straight }
  end
  local legs = {}
  local v = goal.i
  while prev[v] do
    local u = prev[v]
    local leg = {}
    for k, val in pairs(prevLeg[v]) do leg[k] = val end
    leg.from, leg.to = nodes[u].spot, nodes[v].spot
    leg.secs = dist[v] - dist[u] - (leg.cost or 0) -- the seconds it takes; secs below is the price
    table.insert(legs, 1, leg)
    v = u
  end
  -- flights one after the other are one flight: the flight master routes you
  -- through the points between ("fly to Southshore", not via Menethil Harbor)
  for i = #legs, 2, -1 do
    local a, b = legs[i - 1], legs[i]
    if a.mode == "fly" and b.mode == "fly" then
      a.to, a.secs, a.title, a.node, a.nodeName = b.to, a.secs + b.secs, b.title, b.node, b.nodeName
      table.remove(legs, i)
    end
  end
  local trip = { legs = legs, secs = dist[goal.i], walk = walk }
  -- a flight, boat or port only when it is faster than walking there; a trip of
  -- walks only (past a flight point) is the walk straight there
  local travels = false
  for _, l in ipairs(legs) do if l.mode ~= "walk" then travels = true end end
  if #legs > 1 and (not travels or trip.secs >= walk) then
    trip = { legs = { { mode = "walk", from = from, to = to, secs = walk } }, secs = walk, walk = walk }
  end
  -- a foot link with a course (the tunnel to Faldir's Cove): its points, one walk
  -- each, to follow (the arrow from point to point, the map draws the way)
  local out = {}
  for _, l in ipairs(trip.legs) do
    if l.mode == "transit" and l.pts then
      local len, d = 0, {}
      local at = l.from
      for i, p in ipairs(l.pts) do d[i] = G.Distance(geo, at, p); len = len + d[i]; at = p end
      at = l.from
      for i, p in ipairs(l.pts) do
        out[#out + 1] = { mode = "walk", from = at, to = p, secs = len > 0 and l.secs * d[i] / len or 0,
          title = l.title, follow = true, foot = true }
        at = p
      end
    else
      out[#out + 1] = l
    end
  end
  trip.legs = out
  -- the last walk ends inside a cave whose entrance is known: go to the entrance first
  local last = trip.legs[#trip.legs]
  local inside = ctx.entrance and ctx.entrance(to)
  local here = ctx.entrance and ctx.entrance(from)
  if last and last.mode == "walk" and not last.follow and inside and not (here and here.name == inside.name) then
    local split = G.Distance(geo, last.from, inside.spot) / speed
    trip.legs[#trip.legs] = { mode = "walk", from = last.from, to = inside.spot, secs = split,
      title = "Enter " .. (inside.name or "the cave"), enter = true }
    trip.legs[#trip.legs + 1] = { mode = "walk", from = inside.spot, to = to,
      secs = G.Distance(geo, inside.spot, to) / speed }
  end
  -- a recorded path leads to the goal ("Run up the hill"): follow it from the point
  -- nearest to where you are
  last = trip.legs[#trip.legs]
  local path = ctx.path and ctx.path(to)
  if last and last.mode == "walk" and not last.enter and not last.follow and path and #path.points > 0 then
    local k, kd = nil, math.huge
    for i, pnt in ipairs(path.points) do
      local d = G.Distance(geo, last.from, pnt)
      if d < kd then k, kd = i, d end
    end
    local endD = G.Distance(geo, last.from, to)
    if k and endD > 30 and k < #path.points then
      local legs, at = {}, last.from
      for i = k + 1, #path.points do
        local pnt = path.points[i]
        legs[#legs + 1] = { mode = "walk", from = at, to = pnt, secs = G.Distance(geo, at, pnt) / speed,
          title = path.title or "Follow the path", follow = true }
        at = pnt
      end
      legs[#legs + 1] = { mode = "walk", from = at, to = to, secs = G.Distance(geo, at, to) / speed }
      trip.legs[#trip.legs] = nil
      for _, l in ipairs(legs) do trip.legs[#trip.legs + 1] = l end
    end
  end
  return trip
end

-- trip.secs is what the trip was chosen by: its seconds plus what its ports cost
-- (T.PortCost); the legs' secs are the seconds they take.

-- Seconds to get there (for the route's costs): T.Plan(from, to, ctx).secs, fast,
-- and the port the trip starts with, if any. usable: as T.Plan, or the ports the
-- route's simulation has ready ({ [id] = true }).
-- The route asks thousands of times per plan, and T.Plan builds and searches the
-- whole graph each time (seconds per plan: the game froze). What does not depend
-- on from / to is computed once per ctx: the fastest time between any two network
-- nodes (flight points, transit ends, the ports' spots; Floyd-Warshall). A question
-- is then walk(from -> node i) + net[i][j] + walk(node j -> to), against walking;
-- and the first part, per `from`, once (the route asks from one spot many times).
local nets = setmetatable({}, { __mode = "k" })

local function network(ctx)
  local net = nets[ctx]
  if net then return net end
  local geo = ctx.geo
  local nodes = {}
  local function add(n)
    nodes[#nodes + 1] = n; n.cont = continent(geo, n.spot)
    n.pieces = ctx.pieces and ctx.pieces(n.spot)
    return n
  end
  for _, f in ipairs(ctx.fly or {}) do add({ kind = "fly", fly = f, spot = f.spot }) end
  local links = {}
  for _, l in ipairs(ctx.transit or {}) do
    local a, b = add({ kind = "transit", spot = l.a }), add({ kind = "transit", spot = l.b })
    links[#links + 1] = { a, b, l.secs or T.TRANSIT_SECS, l.oneway }
  end
  local ports = {}
  for _, p in ipairs(ctx.ports or {}) do
    if p.spot then ports[#ports + 1] = { node = add({ kind = "port", spot = p.spot }), port = p } end
  end
  for i, n in ipairs(nodes) do n.i = i end
  local linked = linkedLands(nodes)
  local n, speed, D = #nodes, ctx.speed or 7, {}
  for i = 1, n do
    D[i] = {}
    for j = 1, n do
      local a, b = nodes[i], nodes[j]
      local d = 0
      if i ~= j then
        d = math.huge
        if a.cont == b.cont then
          local w = G.Distance(geo, a.spot, b.spot)
          if w < math.huge and not apart(ctx, linked, a.spot, b.spot, a.pieces, b.pieces) then d = w / speed end
          if a.kind == "fly" and b.kind == "fly" then
            local secs = ctx.flyTime and ctx.flyTime(a.fly.id, b.fly.id)
            if not secs then secs = w / T.FLY_SPEED + T.FLY_OVERHEAD end
            if secs < d then d = secs end
          end
        end
      end
      D[i][j] = d
    end
  end
  for _, l in ipairs(links) do
    local a, b, secs = l[1].i, l[2].i, l[3]
    if secs < D[a][b] then D[a][b] = secs end
    if not l[4] and secs < D[b][a] then D[b][a] = secs end
  end
  for k = 1, n do
    local Dk = D[k]
    for i = 1, n do
      local Di = D[i]
      local dik = Di[k]
      if dik < math.huge then
        for j = 1, n do
          local v = dik + Dk[j]
          if v < Di[j] then Di[j] = v end
        end
      end
    end
  end
  net = { nodes = nodes, D = D, ports = ports, speed = speed, from = {}, ctx = ctx, linked = linked }
  nets[ctx] = net
  return net
end

-- seconds from `from` to every node, through the network (best first leg per node),
-- and the port that best way starts with
local function reach(net, from, geo, usable)
  local use, ids = {}, {}
  for _, pp in ipairs(net.ports) do
    if usablePort(pp.port, usable) then use[#use + 1] = pp; ids[#ids + 1] = tostring(pp.port.id) end
  end
  local key = from.map .. ":" .. from.x .. ":" .. from.y .. ":" .. table.concat(ids, ",")
  local r = net.from[key]
  if r then return r end
  local nodes, D, n = net.nodes, net.D, #net.nodes
  local first, firstVia = {}, {}
  local pf = net.ctx.pieces and net.ctx.pieces(from)
  for i = 1, n do
    local w = footDistance(geo, net.ctx, net.linked, from, nodes[i].spot, pf, nodes[i].pieces)
    first[i] = w < math.huge and w / net.speed or math.huge
  end
  for _, pp in ipairs(use) do
    local h, p = pp.node.i, pp.port
    local secs = (p.secs or T.HEARTH_SECS) + T.PortCost(p)
    if secs < first[h] then first[h], firstVia[h] = secs, p.id end
  end
  r = { via = {} }
  for j = 1, n do
    local best, via = math.huge, nil
    for i = 1, n do
      local v = first[i] + D[i][j]
      if v < best then best, via = v, firstVia[i] end
    end
    r[j], r.via[j] = best, via
  end
  net.from[key] = r
  return r
end

function T.Time(from, to, ctx, usable)
  local geo = ctx.geo
  local net = network(ctx)
  local pt = ctx.pieces and ctx.pieces(to)
  local walk = footDistance(geo, ctx, net.linked, from, to, nil, pt) / (ctx.speed or 7)
  local r = reach(net, from, geo, usable)
  local best, via = walk, nil
  for j, node in ipairs(net.nodes) do
    if r[j] < best then
      local w = footDistance(geo, ctx, net.linked, node.spot, to, node.pieces, pt)
      if w < math.huge then
        local v = r[j] + w / net.speed
        if v < best then best, via = v, r.via[j] end
      end
    end
  end
  -- no way at all that we know of: the straight line, as T.Plan walks it
  if best == math.huge then return G.Distance(geo, from, to) / (ctx.speed or 7), nil end
  return best, via
end

-- No way on foot between the two spots (the map data's lands, as T.Plan sees them)?
function T.Apart(ctx, a, b)
  return apart(ctx, network(ctx).linked, a, b)
end

-- What the arrow and the viewer show for a trip: the legs that are not plain walks
-- become lines ("Fly to ...", "Enter ..."); the arrow points at the first leg's end
-- (the flight master, the boat, the cave entrance), or at the goal.
function T.Lines(trip)
  local out = {}
  for _, l in ipairs(trip.legs or {}) do
    if l.mode == "fly" then
      local who = l.npc and l.npc.name
      out[#out + 1] = { kind = "fly", text = (who and ("Talk to " .. who .. ", ") or "") .. l.title:gsub("^F", who and "f" or "F"),
        spot = l.from, to = l.to, land = l.nodeName }
    elseif l.mode == "transit" or l.mode == "hearth" then
      -- to: where the ride puts you; oneway: a teleporter, foot: a tunnel or a swim
      -- (Data/forever/Travel.lua)
      out[#out + 1] = { kind = l.mode, text = l.title, spot = l.from, to = l.to, oneway = l.oneway, foot = l.foot }
    elseif l.enter then
      out[#out + 1] = { kind = "enter", text = l.title, spot = l.to }
    elseif l.follow then
      -- way: the points of the path from here on (the map draws the line through them)
      local p = out[#out]
      if p and p.kind == "path" and p.text == l.title then
        p.way[#p.way + 1] = l.to
      else
        out[#out + 1] = { kind = "path", text = l.title, spot = l.to, way = { l.to }, foot = l.foot }
      end
    end
  end
  return out
end

-- Where the arrow should point now: the end of the first leg that is a walk.
-- The title is the first travel line ("Talk to Dungar, fly to Lakeshire") so the
-- arrow says what to do where it points.
function T.NextSpot(trip)
  local l = trip and trip.legs and trip.legs[1]
  if not l then return nil end
  local line = T.Lines(trip)[1]
  local title = line and line.text or l.title
  if l.mode == "walk" then return l.to, title end
  return l.from, title
end
