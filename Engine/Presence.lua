-- Presence: is the npc a talk step sends you to there at all? Pure.
--
-- The client lists no npcs around you, but its nameplates do: with friendly npc
-- nameplates on, every friendly npc within the nameplate distance gets one, and its
-- GUID carries the npc id (Adapters/Presence). Standing at the giver's spot for a
-- while, nameplates working (other friendly npcs have one), and never the giver's:
-- it is not there. Another phase, a quest of yours that keeps it away, an event, or
-- the data has it where it does not stand. Then the step's pick-ups are missed
-- (Core/Init ns.GiverGone) and the route goes on; seen later after all, they come back.
--
-- Only npcs that stand in one place: one with a spawn farther than SPAWN_YARDS from
-- the step's spot may simply be at another of them.
local _, ns = ...
local P = ns:NewModule("Presence")
local G = ns.Geo

P.NEAR_YARDS = 12    -- this close to the spot (nameplates reach about 20 yards)
P.SPAWN_YARDS = 40   -- every spawn of the npc this close to the spot: it stands there
P.WAIT = 5           -- seconds at the spot, nameplates working, before it counts as not there
P.LOOK_YARDS = 40    -- this close to the spot, the adapter has friendly npc nameplates on

-- The npc id a talk step is at, when its absence can be told: an npc (not an object)
-- with a hand-in or pick-up of the step still open, that stands in one place.
function P.Target(ds, geo, st)
  if not st or st.kind ~= "talk" or st.done or not st.spot or st.spot.kind ~= "n" or not st.spot.id then return nil end
  local open = false
  for _, l in ipairs(st.lines or {}) do
    if (l.kind == "accept" or l.kind == "turnin") and l.quest and not l.done and not l.also then open = true end
  end
  if not open then return nil end
  for _, s in ipairs(G.Spots(ds, "n", st.spot.id)) do
    if G.Distance(geo, s, st.spot) > P.SPAWN_YARDS then return nil end
  end
  return st.spot.id
end

-- Watch the current step. `w` is the caller's state (a table kept between calls);
-- obs = { pos, now (seconds), seen = { [npcId] = true } (nameplates up now, your
-- target or mouseover lately), plates = true when friendly npc nameplates show }.
-- Returns the npc id once, the moment it counts as not there; nil otherwise.
function P.Watch(w, ds, geo, st, obs)
  local id = P.Target(ds, geo, st)
  if id ~= w.id or st ~= w.step then
    w.id, w.step, w.since, w.seen, w.said = id, st, nil, false, false
  end
  if not id or w.said then return nil end
  if obs.seen and obs.seen[id] then w.seen = true end
  if w.seen then return nil end -- it was here: wandered off, or behind you
  local near = obs.pos and G.Distance(geo, obs.pos, st.spot) <= P.NEAR_YARDS
  if not near or not obs.plates then w.since = nil; return nil end
  w.since = w.since or obs.now
  if obs.now - w.since < P.WAIT then return nil end
  w.said = true
  return id
end

-- Close enough to the step's npc that its nameplate would show: friendly npc
-- nameplates are wanted on.
function P.Looking(ds, geo, st, pos)
  return P.Target(ds, geo, st) ~= nil and pos ~= nil and G.Distance(geo, pos, st.spot) <= P.LOOK_YARDS
end
