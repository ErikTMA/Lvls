-- Nav: the way on foot from here to there, around walls, buildings and cliffs.
-- Pure. The graph comes from the client's own map files (a navmesh built
-- offline), shipped per continent in Data/forever/Nav<n>.lua as packed
-- strings (ns.NavData[continent]); positions are world yards (x north, y west), the
-- same as ns.Game.geo.world.
--
-- Nodes are the corners of walkable ways; an edge is a straight walkable line. Its
-- cost is its length times a multiplier that is above 1 where it runs close to a
-- wall, so the way keeps to the middle of streets. A* over that, from the nodes
-- near the start to the nodes near the goal (several of each: on two floors, or
-- either side of a wall, the nearest one is not always the right one).
local _, ns = ...
local N = ns:NewModule("Nav")

N.SNAP_YARDS = 60     -- a start or goal farther than this from the graph: no way
N.SNAP_SLACK = 25     -- also try nodes up to this much farther than the nearest
N.SNAP_MAX = 6        -- at most this many of them
N.SPOT_YARDS = 3      -- a corner this close to the goal is the goal's own (its spot)
N.TICK = 256          -- nodes between calls to the tick (a job yields there)

local CELL = 64
local OFFSET = 20000
local DIGITS = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz+/"
local val = {}
for i = 1, #DIGITS do val[DIGITS:byte(i)] = i - 1 end
local byte, floor, sqrt = string.byte, math.floor, math.sqrt

local function cellKey(cx, cy) return (cx + 1024) * 2048 + (cy + 1024) end

-- A continent's graph with accessors over its strings (nothing decoded up front:
-- a table per node would cost more memory than the strings).
local graphs = {}
function N.Graph(cont)
  local g = graphs[cont]
  if g ~= nil then return g or nil end
  local d = ns.NavData and ns.NavData[cont]
  if not d or not d.nodes then graphs[cont] = false; return nil end
  local nodes, off, adj, w, aw = d.nodes, d.off, d.adj, d.w, d.aw or 3
  g = { n = d.n, cell = d.cell, lands = d.lands or {} }
  function g.X(i)
    local p = (i - 1) * 8 + 1
    local a, b, c = byte(nodes, p, p + 2)
    return (val[a] * 64 + val[b]) * 64 + val[c] - OFFSET
  end
  function g.Y(i)
    local p = (i - 1) * 8 + 4
    local a, b, c = byte(nodes, p, p + 2)
    return (val[a] * 64 + val[b]) * 64 + val[c] - OFFSET
  end
  function g.Comp(i)
    local p = (i - 1) * 8 + 7
    local a, b = byte(nodes, p, p + 1)
    return val[a] * 64 + val[b]
  end
  -- neighbours of node i are adjacency entries First(i) .. First(i + 1) - 1
  function g.First(i)
    local p = (i - 1) * 4 + 1
    local a, b, c, e = byte(off, p, p + 3)
    return ((val[a] * 64 + val[b]) * 64 + val[c]) * 64 + val[e] + 1
  end
  if aw == 3 then
    function g.Adj(k)
      local p = (k - 1) * 3 + 1
      local a, b, c = byte(adj, p, p + 2)
      return (val[a] * 64 + val[b]) * 64 + val[c] + 1
    end
  else
    function g.Adj(k)
      local p = (k - 1) * 4 + 1
      local a, b, c, e = byte(adj, p, p + 3)
      return ((val[a] * 64 + val[b]) * 64 + val[c]) * 64 + val[e] + 1
    end
  end
  function g.Mult(k) return 1 + val[byte(w, k)] / 7 end
  graphs[cont] = g
  return g
end

-- Forget decoded graphs (tests swap ns.NavData).
function N.Reset() graphs = {} end

-- Nodes near (x, y): the nearest, and the others up to SNAP_SLACK yards farther,
-- nearest first, at most SNAP_MAX. Each { node, yards }. Only nodes of `comps`
-- (a set of components) when given. `snap`: instead of N.SNAP_YARDS. `skip`: a set
-- of nodes to leave out.
function N.Near(g, x, y, comps, snap, skip)
  snap = snap or N.SNAP_YARDS
  local found = {}
  local best = math.huge
  local cx, cy = floor(x / CELL), floor(y / CELL)
  local rings = math.ceil((snap + N.SNAP_SLACK) / CELL) + 1
  for r = 0, rings do
    for dx = -r, r do
      for dy = -r, r do
        if math.max(math.abs(dx), math.abs(dy)) == r then
          local i = g.cell[cellKey(cx + dx, cy + dy)]
          while i and i <= g.n do
            local nx, ny = g.X(i), g.Y(i)
            if floor(nx / CELL) ~= cx + dx or floor(ny / CELL) ~= cy + dy then break end
            if (not comps or comps[g.Comp(i)]) and not (skip and skip[i]) then
              local ex, ey = nx - x, ny - y
              local d = sqrt(ex * ex + ey * ey)
              if d <= snap + N.SNAP_SLACK then
                found[#found + 1] = { i, d }
                if d < best then best = d end
              end
            end
            i = i + 1
          end
        end
      end
    end
    -- everything within reach of the nearest is inside the rings searched so far
    if best <= snap and r * CELL >= best + N.SNAP_SLACK then break end
  end
  if best > snap then return {} end
  table.sort(found, function(a, b) return a[2] < b[2] end)
  local out = {}
  for _, f in ipairs(found) do
    if f[2] > best + N.SNAP_SLACK or #out >= N.SNAP_MAX then break end
    out[#out + 1] = f
  end
  return out
end

-- Portals of dungeons whose inside is also in the continent's own map files: the
-- graph walks on through the portal into a walled copy nobody can stand in. Each: the
-- portal as a line (x1, y1)-(x2, y2) across the way in, and a spot (x, y) behind it.
N.DOORS = {
  [0] = {
    { name = "Krol'dok Stronghold", x1 = -7688, y1 = -3690, x2 = -7688, y2 = -3725, x = -7676, y = -3708 },
    { name = "Zul'Gurub", x1 = -11880, y1 = -1236, x2 = -11950, y2 = -1236, x = -11911, y = -1259 },
  },
  [1] = {
    { name = "Zul'Farrak", x1 = -6789, y1 = -2870, x2 = -6789, y2 = -2915, x = -6783, y = -2894 },
  },
}
N.INSIDE_MAX = 2000   -- more corners than this behind a door: the door does not close, leave it

local function side(d, x, y) return (d.x2 - d.x1) * (y - d.y1) - (d.y2 - d.y1) * (x - d.x1) end
local function through(d, ax, ay, bx, by)
  if (side(d, ax, ay) < 0) == (side(d, bx, by) < 0) then return false end
  local function of(x, y) return (bx - ax) * (y - ay) - (by - ay) * (x - ax) end
  return (of(d.x1, d.y1) < 0) ~= (of(d.x2, d.y2) < 0)
end

-- The nodes behind those portals: { [node] = the door's name }. Found once per graph.
function N.Inside(cont)
  local g = N.Graph(cont)
  if not g then return {} end
  if g.inside then return g.inside end
  local inside = {}
  for _, d in ipairs(N.DOORS[cont] or {}) do
    local first = N.Near(g, d.x, d.y, nil, 10)[1]
    if first then
      local seen, list, k = { [first[1]] = true }, { first[1] }, 1
      while list[k] and #list <= N.INSIDE_MAX do
        local u = list[k]
        local ux, uy = g.X(u), g.Y(u)
        for e = g.First(u), g.First(u + 1) - 1 do
          local v = g.Adj(e)
          if not seen[v] and not through(d, ux, uy, g.X(v), g.Y(v)) then
            seen[v] = true
            list[#list + 1] = v
          end
        end
        k = k + 1
      end
      if #list <= N.INSIDE_MAX then
        for _, i in ipairs(list) do inside[i] = d.name end
      end
    end
  end
  g.inside = inside
  return inside
end

-- The lands of the graph a spot at (x, y) on continent `cont` can be on:
-- { [land] = true }. A land is a component, or several that come within a cell of
-- each other (the data's `lands`: Orgrimmar and Durotar meet at the gate, Thunder
-- Bluff's mesas at the elevators). From the nodes the spot
-- is near (several on two floors, as N.Route snaps), up to N.PIECE_YARDS away: a
-- dock at the end of its pier is on its shore's land. nil when there is no graph or
-- the spot is farther off: then nothing is known. Two spots whose lands do not meet
-- have no way on foot between them (Darkshore and Teldrassil: the sea is not a way).
N.PIECE_YARDS = 150
function N.Pieces(cont, x, y)
  local g = N.Graph(cont)
  if not g then return nil end
  local near = N.Near(g, x, y, nil, N.PIECE_YARDS)
  if #near == 0 then return nil end
  local set = {}
  for _, t in ipairs(near) do
    local c = g.Comp(t[1])
    set[g.lands[c] or c] = true
  end
  return set
end

-- The way from (ax, ay) to (bx, by) on continent `cont`: { { x, y }, ... } from the
-- start to the goal (both included), and its length in yards. A point with `open`
-- set is reached by a line of the graph that runs clear of walls (cost multiplier 1),
-- or is the first corner or the goal (the steps on and off the graph, walked straight).
-- nil and why when
-- there is no graph, either end is off it, or no way connects them on foot.
-- tick() is called every N.TICK nodes (a job yields there). With `limit`: nil and
-- "too far" once the search has looked at that many nodes (a way across the continent
-- looks at nearly all of them, some 90 000: a third of a second at once).
function N.Route(cont, ax, ay, bx, by, tick, limit)
  local g = N.Graph(cont)
  if not g then return nil, "no map data" end
  local goals = N.Near(g, bx, by)
  if #goals == 0 then return nil, "goal off the map data" end
  -- the graph has a corner at the goal itself (every npc, object and flight point
  -- spot is one, on each level there): the way ends there, on whichever level the
  -- spot's corners are, not at a corner near it. Ending at the corner 15 yards away on
  -- the hill above a cave left the arrow pointing down through the ground.
  if goals[1][2] <= N.SPOT_YARDS then
    local at = {}
    for _, t in ipairs(goals) do
      if t[2] <= N.SPOT_YARDS then at[#at + 1] = t end
    end
    local comps = {}
    for _, t in ipairs(at) do comps[g.Comp(t[1])] = true end
    if #N.Near(g, ax, ay, comps) > 0 then goals = at end
  end
  local comps = {}
  for _, t in ipairs(goals) do comps[g.Comp(t[1])] = true end
  local starts = N.Near(g, ax, ay, comps)
  if #starts == 0 then return nil, "no way on foot" end
  local X, Y, First, Adj, Mult = g.X, g.Y, g.First, g.Adj, g.Mult
  -- a goal node finishes the way with its own walk to the goal
  local finish, slack = {}, 0
  for _, t in ipairs(goals) do
    finish[t[1]] = t[2]
    if t[2] > slack then slack = t[2] end
  end
  local function h(i)
    local dx, dy = X(i) - bx, Y(i) - by
    local d = sqrt(dx * dx + dy * dy) - slack
    return d > 0 and d or 0
  end
  local cost, came, closed = {}, {}, {}
  local heap, hf, hn = {}, {}, 0
  local function push(i, f)
    hn = hn + 1
    heap[hn], hf[hn] = i, f
    local j = hn
    while j > 1 do
      local p = floor(j / 2)
      if hf[p] <= hf[j] then break end
      heap[p], heap[j], hf[p], hf[j] = heap[j], heap[p], hf[j], hf[p]
      j = p
    end
  end
  local function pop()
    local top, f = heap[1], hf[1]
    heap[1], hf[1] = heap[hn], hf[hn]
    heap[hn], hf[hn] = nil, nil
    hn = hn - 1
    local i = 1
    while true do
      local l, r, m = i * 2, i * 2 + 1, i
      if l <= hn and hf[l] < hf[m] then m = l end
      if r <= hn and hf[r] < hf[m] then m = r end
      if m == i then break end
      heap[i], heap[m], hf[i], hf[m] = heap[m], heap[i], hf[m], hf[i]
      i = m
    end
    return top, f
  end
  for _, s in ipairs(starts) do
    if not cost[s[1]] or s[2] < cost[s[1]] then
      cost[s[1]] = s[2]
      push(s[1], s[2] + h(s[1]))
    end
  end
  local best, bestNode = math.huge, nil
  local count = 0
  while hn > 0 do
    local u, f = pop()
    if f >= best then break end
    if not closed[u] then
      closed[u] = true
      count = count + 1
      if tick and count % N.TICK == 0 then tick() end
      if limit and count > limit then return nil, "too far", count end
      local gu = cost[u]
      if finish[u] and gu + finish[u] < best then best, bestNode = gu + finish[u], u end
      local ux, uy = X(u), Y(u)
      for k = First(u), First(u + 1) - 1 do
        local v = Adj(k)
        if not closed[v] then
          local dx, dy = X(v) - ux, Y(v) - uy
          local nc = gu + sqrt(dx * dx + dy * dy) * Mult(k)
          if not cost[v] or nc < cost[v] then
            cost[v], came[v] = nc, u
            push(v, nc + h(v))
          end
        end
      end
    end
  end
  if not bestNode then return nil, "no way on foot" end
  local nodes, u = {}, bestNode
  while u do
    table.insert(nodes, 1, u)
    u = came[u]
  end
  local pts = { { x = ax, y = ay } }
  for n, i in ipairs(nodes) do
    local p = { x = X(i), y = Y(i), open = n == 1 or nil }
    if n > 1 then
      local u = nodes[n - 1]
      for k = First(u), First(u + 1) - 1 do
        if Adj(k) == i then p.open = Mult(k) == 1 or nil; break end
      end
    end
    pts[#pts + 1] = p
  end
  pts[#pts + 1] = { x = bx, y = by, open = true }
  local length = 0
  for i = 2, #pts do
    local dx, dy = pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y
    length = length + sqrt(dx * dx + dy * dy)
  end
  return pts, length, count
end

-- The way for the arrow: N.Route, or where that finds no way (the goal stands on a
-- ledge or a peak the map data has no way up to, or off the data), the way to the
-- place nearest the goal you can walk to, then the straight line to the goal. That
-- line goes from where the map data stops, not from where you stand, across the
-- mountains. Such a way has `short` set: the yards of that last line (not open).
-- Only when the place is clearly nearer the goal than you are: else nil, as N.Route.
-- Not for measuring trips (Adapters/Travel): there, no way is no way.
-- In the shipped data, a spot on Arathi's eastern ridge (93.6, 71.5) is on a patch
-- of 128 nodes of its own, 1750 yards from Refuge Pointe.
N.SHORT_YARDS = 1000  -- look this far round the goal for such a place
N.SHORT_GAIN = 40     -- yards the place must be nearer the goal than you are
function N.RouteNear(cont, ax, ay, bx, by, tick, limit)
  local pts, length, count = N.Route(cont, ax, ay, bx, by, tick, limit)
  if pts or (length ~= "no way on foot" and length ~= "goal off the map data") then
    return pts, length, count
  end
  local g = N.Graph(cont)
  local starts = N.Near(g, ax, ay)
  if #starts == 0 then return pts, length, count end
  local comps = {}
  for _, t in ipairs(starts) do comps[g.Comp(t[1])] = true end
  -- never a place behind a dungeon's portal
  local near = N.Near(g, bx, by, comps, N.SHORT_YARDS, N.Inside(cont))
  local best = near[1]
  if not best then return pts, length, count end
  local dx, dy = bx - ax, by - ay
  if best[2] > sqrt(dx * dx + dy * dy) - N.SHORT_GAIN then return pts, length, count end
  local cx, cy = g.X(best[1]), g.Y(best[1])
  local way, wayLength, n = N.Route(cont, ax, ay, cx, cy, tick, limit)
  if not way then return way, wayLength, n end
  -- its last point is the place itself (the goal of that search): on to the goal
  way[#way] = { x = bx, y = by }
  way.short = best[2]
  return way, wayLength + best[2], n
end

-- Yards from (px, py) to the segment a-b (points with x, y).
function N.SegmentDistance(px, py, a, b)
  local ax, ay = b.x - a.x, b.y - a.y
  local L = ax * ax + ay * ay
  local t = 0
  if L > 0 then
    t = ((px - a.x) * ax + (py - a.y) * ay) / L
    if t < 0 then t = 0 elseif t > 1 then t = 1 end
  end
  local dx, dy = px - (a.x + t * ax), py - (a.y + t * ay)
  return sqrt(dx * dx + dy * dy)
end

-- Following a way: the index of the point to walk to now, given the last one (i).
-- A point within `reach` yards is reached. So is one you are already past: you are
-- closer to the point after it than the point itself is (a start that snapped
-- behind you, a corner you cut, walking towards the goal before the way was ready)
-- -- unless the point is about as far from you as from the point after it. That is a
-- hairpin (a switchback, the far end of a thin wall): the point after it is near you,
-- but on the other side. Close by (within N.PAST yards) it is past either way.
N.PAST = 20
N.HAIRPIN = 0.8       -- farther from you than this part of the way to the next: kept
function N.Advance(pts, i, px, py, reach)
  while i < #pts do
    local p, q = pts[i], pts[i + 1]
    local dx, dy = p.x - px, p.y - py
    local here = sqrt(dx * dx + dy * dy)
    local ex, ey = q.x - px, q.y - py
    local fx, fy = q.x - p.x, q.y - p.y
    local pq = sqrt(fx * fx + fy * fy)
    local past = sqrt(ex * ex + ey * ey) < pq and (here <= N.PAST or here < pq * N.HAIRPIN)
    if here <= reach or past then
      i = i + 1
    else
      break
    end
  end
  return i
end

-- Yards left along the way: from (px, py) to point i, then on to the end.
function N.Remaining(pts, i, px, py)
  local p = pts[i]
  if not p then return 0 end
  local dx, dy = p.x - px, p.y - py
  local d = sqrt(dx * dx + dy * dy)
  for k = i + 1, #pts do
    local a, b = pts[k - 1], pts[k]
    local ex, ey = b.x - a.x, b.y - a.y
    d = d + sqrt(ex * ex + ey * ey)
  end
  return d
end

-- Worth leading: only when the way on foot is clearly longer than the straight line
-- (into a cave, up a mountain path, around a city's walls). Across open ground you
-- walk straight at the goal and step around a tree or a fence yourself.
-- Not when the way is many times the straight line and far longer: then the graph
-- has a hole (two samples on open ground left unjoined, as on the road south of Dun
-- Modr: Menethil to Longbraid went 9.4k yards round by Arathi for 1.9k straight).
-- Pointing straight is right far more often than such a way.
N.DETOUR = 1.3        -- the way is at least this many times the straight line
N.DETOUR_YARDS = 30   -- and at least this many yards longer
N.HOLE = 3            -- but a way over this many times the straight line
N.HOLE_YARDS = 800    -- and this many yards longer is a hole in the graph
-- How much help (the "Turn-by-turn" sliders, LvlsDB.settings.groundHelp outdoors and
-- groundHelpIndoors in buildings and caves):
-- 0 the straight line always, 1 only big detours, 2 around walls (N.DETOUR and
-- N.DETOUR_YARDS), 3 small detours too, 4 every turn of the way.
-- A way that cannot reach the goal (`short`, N.RouteNear) leads at every level but 0.
N.HELP_MAX = 4
N.HELP = { [1] = { 1.6, 60 }, [3] = { 1.15, 15 }, [4] = { 1, 0 } }
function N.Worth(pts, length, help)
  -- no way to the goal itself (N.RouteNear): the straight line cannot do either
  if pts.short then return true end
  local a, b = pts[1], pts[#pts]
  local dx, dy = b.x - a.x, b.y - a.y
  local straight = sqrt(dx * dx + dy * dy)
  if length > straight * N.HOLE and length - straight > N.HOLE_YARDS then return false end
  local h = help and N.HELP[help]
  local detour, yards = N.DETOUR, N.DETOUR_YARDS
  if h then detour, yards = h[1], h[2] end
  return length >= straight * detour and length - straight >= yards
end

-- The turns that matter: the way with every point dropped that lies within `tol`
-- yards of the line between the points kept around it (Douglas-Peucker). The arrow
-- then holds still along a street instead of twitching from corner to corner.
-- Where every line in between runs clear of walls (each point `open`, N.Route), up to
-- `openTol` yards: on open ground the graph's corners zigzag around the straight way
-- (its corners are random samples), and there is nothing there to steer around.
-- Measured against the navmesh's own paths: a quarter fewer corners, and no more
-- lines over a wall or a cliff than at 10 yards.
N.TURN_YARDS = 10
N.OPEN_TURN_YARDS = 30
function N.Simplify(pts, tol, openTol)
  tol = tol or N.TURN_YARDS
  openTol = math.max(tol, openTol or N.OPEN_TURN_YARDS)
  local n = #pts
  if n <= 2 then return pts end
  -- shut[k]: lines up to point k that are not clear of walls
  local shut = { [1] = 0 }
  for k = 2, n do shut[k] = shut[k - 1] + (pts[k].open and 0 or 1) end
  local keep = { [1] = true, [n] = true }
  local stack = { 1, n }
  while #stack > 0 do
    local j = table.remove(stack)
    local i = table.remove(stack)
    local far, at = shut[j] == shut[i] and openTol or tol, nil
    for k = i + 1, j - 1 do
      local d = N.SegmentDistance(pts[k].x, pts[k].y, pts[i], pts[j])
      if d > far then far, at = d, k end
    end
    if at then
      keep[at] = true
      stack[#stack + 1] = i; stack[#stack + 1] = at
      stack[#stack + 1] = at; stack[#stack + 1] = j
    end
  end
  local out = {}
  for k = 1, n do if keep[k] then out[#out + 1] = pts[k] end end
  return out
end
