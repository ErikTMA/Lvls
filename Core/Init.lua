-- Bootstrap: SavedVariables, state refresh, slash command. Loaded LAST (see Lvls.toc).
local _, ns = ...

local LEVELS = { error = 1, warn = 2, info = 3, debug = 4 }
ns.logLevel = LEVELS.info

function ns.Log(level, msg)
  if (LEVELS[level] or 3) > ns.logLevel then return end
  local line = "|cff3fbf3fLvls!|r " .. (level == "info" and "" or ("[" .. level .. "] ")) .. tostring(msg)
  if DEFAULT_CHAT_FRAME then DEFAULT_CHAT_FRAME:AddMessage(line) else print(line) end
end

function ns.ActiveDataset()
  local flavor = (ns.Game and ns.Game.Flavor and ns.Game.Flavor()) or "forever"
  return ns.Registry.Get(flavor), flavor
end

ns.DEFAULT_SETTINGS = {
  worldMap = true, mapRoute = true, minimap = true, minimapRoute = true, minimapButton = true, objectives = true, arrow = true, nativeArrow = false,
  groundHelp = 2,        -- lead the way on foot out in the world: 0 straight line .. 4 every turn (Engine/Nav.lua N.HELP)
  groundHelpIndoors = 2, -- the same inside buildings and caves (UI/Ground.lua)
  showLow = true, showTrivial = false, showDungeon = false, showRepeatable = false,
  zoneFirst = true, debug = false,
  -- automation (Adapters/Automation.lua); hold Shift at an npc to pause it
  autoAccept = true, autoDeliver = true, autoReward = true, rewardGold = true,
  skipFlightGossip = true, -- a flight master with nothing but the flight opens the map at once
  autoEquip = false, autoEquipBind = false, equipMaxQuality = 2,
  autoSellJunk = true, autoRepair = true, -- at a vendor: sell grey items, then repair with your own money
  classQuests = true,    -- class quests in the leveling route (Engine/Route), marked with the class
  trainSteps = true,     -- go to your class trainer when spells wait there (Engine/Training)
  learnFights = true,    -- record fights (Adapters/FightLog) to learn what is hard for you
  groupSync = true,      -- tell group members with Lvls! your quest state (Adapters/GroupSync)
  askSync = true,        -- ask to catch up / to follow when it makes sense
  suggestGrind = true,   -- grind steps when quests here wait only because they are too hard
  itemBar = true,        -- buttons for the quest items to use (UI/ItemBar.lua)
  lockItemBar = false,
  viewerGrowUp = false,  -- the step viewer keeps its bottom edge and grows upwards (UI/Viewer.lua)
  farGrey = false,       -- offer to abandon grey quests this far away (UI/Abandon.lua)
  farGreyMinutes = 10,
  gather = true,         -- keep what you see to share (Engine/Gather.lua, /lvls share)
  detectGiver = true,    -- at a talk step's npc that is not there, go on without its quests (Engine/Presence.lua)
}

function ns.InitDB(db)
  db = db or {}
  db.settings = db.settings or {}
  db.settings.askClassQuests = nil -- replaced by classQuests (no more questions)
  -- the old on/off for the way on foot: off stays off on the slider
  if db.settings.groundRoute == false and db.settings.groundHelp == nil then db.settings.groundHelp = 0 end
  db.settings.groundRoute = nil
  db.settings.gearWeights = nil -- replaced by the Pawn scale picked per character (LvlsCharDB.pawnScale)
  -- one slider before: inside starts where it was set
  if db.settings.groundHelpIndoors == nil and db.settings.groundHelp ~= nil then
    db.settings.groundHelpIndoors = db.settings.groundHelp
  end
  for k, v in pairs(ns.DEFAULT_SETTINGS) do
    if db.settings[k] == nil then db.settings[k] = v end
  end
  return db
end

function ns.InitCharDB(cdb)
  cdb = cdb or {}
  if cdb.viewer == nil then cdb.viewer = true end
  if type(cdb.skip) ~= "table" then cdb.skip = {} end
  if type(cdb.trainIgnore) ~= "table" then cdb.trainIgnore = {} end
  if type(cdb.buffIgnore) ~= "table" then cdb.buffIgnore = {} end -- Engine/Buffs: [item] = "get" | "use"
  if type(cdb.spec) ~= "number" then cdb.spec = 0 end -- 0: from the talents
  if type(cdb.pawnScale) ~= "string" then cdb.pawnScale = "" end -- "": Lvls' own weights, else a Pawn scale's Name
  cdb.stepsDone = nil -- the old step counter, gone
  if type(cdb.fights) ~= "table" then cdb.fights = {} end -- Adapters/FightLog
  return cdb
end

-- The plan: route -> steps. Kept while it holds, so the step number counts up as
-- you play; re-planned when it runs short, goes wrong (a quest became impossible or
-- was abandoned), or you took a quest it does not know about.
ns.REPLAN_BELOW = 5
-- The guide in use, or nil: a dungeon (LvlsCharDB.guide = its area), a class
-- quest chain (LvlsCharDB.classGuide = its id) or a zone (LvlsCharDB.zoneGuide =
-- its map: the leveling route with only that zone's quests, Engine/Zones).
local function guideSet(ds)
  local area, chainId = ns.cdb and ns.cdb.guide, ns.cdb and ns.cdb.classGuide
  local buffItem = ns.cdb and ns.cdb.buffGuide
  local zone = ns.cdb and ns.cdb.zoneGuide
  local before = ns.guideName -- the name it ran under (a chain's name moves on with its parts)
  ns.guide, ns.guideName = nil, nil
  local g, name
  -- group sync comes first: catching up with a member, or following one
  local sync = ns.sync
  if sync and sync.mode == "follow" then
    ns.guide, ns.guideName = { set = {}, order = {}, roots = {}, follow = true }, "Helping " .. sync.with
    return ns.guide
  end
  if sync and sync.mode == "catchup" then
    local peer = ns.GroupSync.peers[sync.with]
    if not (peer and peer.state) then return nil end
    g = ns.Sync.Set(ds, ns.char, peer.state, sync.with)
    if #g.order == 0 or ns.Dungeons.Done(ds, ns.char, g) then
      ns.Log("info", ("caught up with %s"):format(sync.with))
      ns.GroupSync.Send("X")
      ns.sync = nil
      return guideSet(ds) -- back to the guide (or route) you had
    end
    ns.guide, ns.guideName = g, "Catching up with " .. sync.with
    return g
  end
  if zone then
    g = ns.Zones.Set(ds, ns.char, zone)
    if ns.Zones.Done(ds, ns.char, zone, ns.DifficultyModel().above) then
      ns.Log("info", ("%s: nothing left for you there now, back to the leveling route"):format(g.name))
      ns.cdb.zoneGuide = nil
      return nil
    end
    g.zone = zone
    ns.guide, ns.guideName = g, g.name
    return g
  end
  if area then
    g, name = ns.Dungeons.Set(ds, ns.char, area), ns.DungeonInfo.Name(area)
  elseif chainId then
    local chain = ns.ClassQuests.Find(ds, ns.char, chainId)
    if chain then g, name = ns.ClassQuests.Set(ds, ns.char, chain), chain.name end
  elseif buffItem then
    -- a leveling buff's quest chain (Engine/Buffs), as a class quest chain is done
    local b = ns.Buffs.Find(buffItem)
    local chain = b and ns.Buffs.Chain(ds, ns.char, b)
    if chain and #chain.reach > 0 then g, name = ns.ClassQuests.Set(ds, ns.char, chain), chain.name end
  else
    return nil
  end
  if not g or #g.order == 0 or ns.Dungeons.Done(ds, ns.char, g) then
    ns.Log("info", ("%s guide: all done"):format(before or name or "class quest"))
    ns.cdb.guide, ns.cdb.classGuide, ns.cdb.buffGuide = nil, nil, nil
    return nil
  end
  ns.guide, ns.guideName = g, name
  return g
end

-- What the fights say (Engine/Difficulty), kept until a fight is recorded.
local model
function ns.DifficultyModel()
  local style = ns.Difficulty.Style(ns.char and ns.char.class)
  if not model and ns.cdb then model = ns.Difficulty.Model(ns.cdb.fights, ns.lastModel, style) end
  return model or ns.Difficulty.Model({}, nil, style)
end
ns.Events.On("LVLS_FIGHT", function()
  local before = model and model.above
  ns.lastModel = model
  model = nil
  local m = ns.DifficultyModel()
  if before and m.above ~= before then
    ns.Log("info", m.above < before
      and ("fights have been hard lately: quests up to %+d levels for now"):format(m.above)
      or ("fights are going well: quests up to %+d levels again"):format(m.above))
    ns.replanSoon = true
  end
end)

-- The player's spot on the zone's map (the client reports some places on a
-- building's or the continent's map), a copy; nil when unknown.
local function here(pos)
  if not pos then return nil end
  local z = ns.Game.geo.zone and ns.Game.geo.zone(pos)
  z = z or pos
  return { map = z.map, x = z.x, y = z.y }
end

-- A plan holds while you follow it. It is made again, without any command, when
-- you are in another zone than the one it was made in, or OFF_ROUTE yards from
-- where it was made with its first step still to do: it was made from a spot you
-- are not at (a position the client reported wrong, a stale plan) or you went
-- your own way.
ns.OFF_ROUTE = 400
local function offRoute()
  local at, now = ns.planAt, here(ns.char and ns.char.pos)
  if not at or not now or (ns.guide and ns.guide.follow) then return false end
  if now.map ~= at.map then return true end
  if (ns.stepIndex or 1) > 1 then return false end
  local geo, D = ns.Game.geo, ns.Geo.Distance
  if D(geo, at, now) <= ns.OFF_ROUTE then return false end
  -- on the way to the first step (a long walk) is following it
  local st = ns.steps and ns.steps[1]
  local goal = st and st.spot and here(st.spot)
  return not (goal and D(geo, now, goal) < D(geo, at, goal) - ns.OFF_ROUTE / 2)
end

-- The plan's result in place: route, steps, and what the plan was made for. `char`
-- is the character the plan was made for (planAt / planLog compare with it).
local function finishPlan(ds, g, char, route)
  ns.route = route
  -- where the plan was made (on the zone's map): going elsewhere plans again (offRoute)
  ns.planAt = here(char.pos)
  -- the log the plan was made for: a quest it leaves out on purpose (for later, no
  -- experience) is not a reason to plan again; one taken since is, and so is one
  -- finished since (in a dungeon, or work the route left to you): its hand-in
  ns.planLog = {}
  for qid, entry in pairs(char.active or {}) do ns.planLog[qid] = entry.complete and "complete" or true end
  ns.backlog = ns.Route.Backlog(ds, char, route) -- in the log, not handed in by this plan
  ns.steps = ns.Steps.Build(ds, char, route, ns.Game.geo)
  if g and g.zone and #route == 0 then
    -- quests left there, none the route can plan (too far up, too long, not on the map)
    ns.Log("info", ("%s: nothing there the route can plan for you now, back to the leveling route"):format(g.name))
    ns.cdb.zoneGuide = nil
    ns.replanSoon = true
  elseif g and not g.zone then
    local planned = {}
    for _, a in ipairs(route) do if a.kind == "accept" then planned[a.quest] = true end end
    local st
    if g.area then
      -- the guide ends at the dungeon: go in and do its quests
      st = ns.Dungeons.Step(ds, char, g, ns.guideName, ns.DungeonInfo.Entrance(g.area), planned)
    else
      -- a class quest guide ends with what the route could not place
      st = ns.ClassQuests.Step(ds, char, g, ns.guideName, planned)
    end
    if st then ns.steps[#ns.steps + 1] = st end
  end
  ns.Steps.AddFlightPaths(ns.steps, ns.flyUnknown, ns.Game.geo)
  ns.Viewer.view = nil
end

-- Quests a step had you pick up that you did not: the npc does not offer them (its
-- quest list showed without them), or you talked to it and walked off without them.
-- Left out of the plan for this session (a quest you take after all is planned
-- again); /lvls unskip all takes them back.
ns.missed = {}
ns.LEAVE_YARDS = 60 -- this far from the npc you talked to: you left it

local function skipSet(char)
  local out = {}
  for qid in pairs(ns.cdb and ns.cdb.skip or {}) do out[qid] = true end
  for qid in pairs(ns.missed) do
    if not (char.active and char.active[qid]) and not char.completed[qid] then out[qid] = true end
  end
  return out
end

-- Mark quests missed (ns.missed) and say so; the caller plans again.
local function miss(ds, qids, title, why)
  for _, qid in ipairs(qids) do
    ns.missed[qid] = true
    local q = ds.quests[qid]
    ns.Log("info", ("%s: %s %s, planning without it (/lvls unskip all takes it back)"):format(
      title or "Talk", q and q.n or tostring(qid), why))
  end
  ns.visit = nil
end

-- You walked off from the npc you talked to (ns.TalkedTo) with quests of its step
-- still not taken: missed. Not while a hand-in of the step is still open there (you
-- went to finish it; it can be what opens the quest). True when quests were missed.
local function leftBehind(ds)
  local v, char = ns.visit, ns.char
  if not v or not char.pos then return false end
  if ns.Geo.Distance(ns.Game.geo, char.pos, v.spot) <= ns.LEAVE_YARDS then return false end
  ns.visit = nil
  for _, l in ipairs(v.step.lines) do
    if l.kind == "turnin" and not ns.Steps.LineState(ds, char, l) then return false end
  end
  local gone = {}
  for _, qid in ipairs(v.quests) do
    if not (char.active and char.active[qid]) and not char.completed[qid] then gone[#gone + 1] = qid end
  end
  if #gone == 0 then return false end
  miss(ds, gone, v.step.title, "not taken")
  return true
end

-- You are talking to an npc / object (kind "n" or "o", id; Adapters/Automation, from
-- its quest dialogs). At the current talk step's npc: a quest to pick up that its
-- quest list (`offered`, { [questId] = true }; nil: not a list) does not have is
-- missed now, and the step moves on; the rest are missed if you walk off without them.
function ns.TalkedTo(kind, id, offered)
  local ds = ns.ActiveDataset()
  if not ds or not ns.db or not ns.steps or not id then return end
  ns.Refresh() -- the log as it is now: a quest just taken is not missed
  local st = ns.stepIndex and ns.steps[ns.stepIndex]
  local open = ns.Steps.OpenAccepts(st, kind, id)
  if not open or #open == 0 then return end
  ns.visit = { spot = st.spot, step = st, quests = open }
  local gone = offered and ns.Steps.NotOffered(st, kind, id, offered) or {}
  if #gone > 0 then
    miss(ds, gone, st.title, "is not offered here")
    ns.Refresh(true)
  end
end

-- The talk step's npc is not where it should stand (Engine/Presence: you waited at
-- its spot and it never showed): its quests to pick up are missed, the route goes
-- on. Kept by npc (ns.goneBy) so they come back if it shows up after all.
ns.goneBy = {}
function ns.GiverGone(st, npcId)
  local ds = ns.ActiveDataset()
  if not ds or not st or ns.goneBy[npcId] then return end
  ns.Refresh()
  local open = ns.Steps.OpenAccepts(st, "n", npcId) or {}
  local rec = ds.npcs[npcId]
  local who = rec and rec.n or ("npc " .. npcId)
  ns.goneBy[npcId] = open
  if #open == 0 then
    ns.Log("info", ("%s is not here (another phase or zone?): talk to it when you find it"):format(who))
    return
  end
  miss(ds, open, st.title, "can not be picked up: " .. who .. " is not here (another phase or zone?)")
  ns.Refresh(true)
end

-- An npc taken for gone shows up after all: its quests are planned again.
function ns.GiverBack(npcId)
  local open = ns.goneBy[npcId]
  if not open then return end
  ns.goneBy[npcId] = nil
  if #open == 0 then return end
  local ds = ns.ActiveDataset()
  local rec = ds and ds.npcs[npcId]
  for _, qid in ipairs(open) do ns.missed[qid] = nil end
  ns.Log("info", ("%s is here after all: planning its quests again"):format(rec and rec.n or ("npc " .. npcId)))
  ns.Refresh(true)
end

-- The quest log is the one the last plan was made for: no quest taken, handed in,
-- abandoned or finished since. Only then does a plan made again keep the step you
-- are walking to (opts.commit); a changed log is a new situation, planned afresh
-- (a quest taken next to its giver may be the thing to do first now).
local function sameLog(char)
  local was = ns.planLog
  if not was then return false end
  local n = 0
  for qid, entry in pairs(char and char.active or {}) do
    if was[qid] ~= (entry.complete and "complete" or true) then return false end
    n = n + 1
  end
  for _ in pairs(was) do n = n - 1 end
  return n == 0
end

-- Plan again. With steps to show meanwhile, the route is planned as a job, a slice
-- per frame (ns.PLAN_SLICE_MS; Core/Util U.Job), and the old steps stay until it is
-- done: a plan takes from a tenth of a second to more, the game must not stop for
-- it. The first plan (nothing to show yet) is made at once.
--   forced   asked for (a guide, a setting, a skip): a plan already running is
--            dropped and made again with what changed; otherwise it is left to finish.
-- Returns "busy" when a plan is already running, "started", or nil (planned).
ns.PLAN_SLICE_MS = 8
local function plan(ds, forced)
  if ns.planJob then
    if forced then ns.planJob.again = true end
    return "busy"
  end
  -- what the old plan finished up to now (the change that replans may have finished a step)
  if ns.steps and ns.char then
    ns.stepIndex = ns.Steps.Refresh(ds, ns.char, ns.steps, ns.Game.geo)
  end
  local ctx = ns.travelCtx
  local g = guideSet(ds)
  local dm = ns.DifficultyModel()
  local elite = dm.elite.n >= ns.Difficulty.MIN_FIGHTS and dm.elite.strain >= ns.Difficulty.HARD
  if g and g.follow then
    -- following a member: their step, as they send it
    ns.route = {}
    ns.steps = { ns.followStep or { kind = "follow", title = "Waiting for " .. ns.sync.with,
      lines = { { kind = "follow", text = "their next step comes when they move on" } } } }
    ns.Viewer.view = nil
    return
  end
  local char = ns.char
  local opts = {
    commit = not offRoute() and sameLog(ns.char) and ns.Steps.Commit(ns.steps and ns.stepIndex and ns.steps[ns.stepIndex]) or nil,
    speed = ctx and ctx.speed or 7,
    logSize = ns.Game.LogSize(), -- nil: the route's default
    travel = ctx and function(a, b, usable) return ns.Travel.Time(a, b, ctx, usable) end,
    way = ns.TravelData and ns.TravelData.Way, -- "in passing" along the way on foot
    ports = ctx and ctx.ports, -- hearthstone, teleports: used once, on cooldown after (Engine/Route)
    zoneFirst = ns.db.settings.zoneFirst,
    skip = skipSet(char),
    focus = g and not g.zone and (g.focus or g.set) or nil,
    within = g and g.zone and g.set or nil,
    dungeon = g and g.area,
    -- what the fights say: how far above your level, how long a kill takes, grind steps
    maxAbove = dm.above,
    killSeconds = dm.killSecs,
    style = ns.Difficulty.Style(char.class),
    -- per mob and level difference: your fights, else the hit table and the mob's level
    killTime = function(ml, lvl, name, health)
      return ns.Difficulty.KillTime(dm, ml, lvl, name, ns.Difficulty.Style(char.class), health)
    end,
    grind = ns.db.settings.suggestGrind,
    classQuests = ns.db.settings.classQuests,
    groupMargin = elite and 3 or 0,
    training = ns.db.settings.trainSteps and char.training and {
      afford = char.training.afford, trainers = ns.Training.Trainers(ds, char.class, char.faction,
        ns.cdb and ns.cdb.taught, char.training) } or nil,
  }
  if ns.steps and ns.planAsync ~= false then
    ns.planJob = { job = ns.Util.Job(ns.Route.Plan, ds, char, ns.Game.geo, opts), ds = ds, g = g, char = char,
      started = ns.Util.nowMs() }
    return "started"
  end
  local ok, route = pcall(ns.Route.Plan, ds, char, ns.Game.geo, opts)
  if not ok then ns.Log("debug", "route: " .. tostring(route)); route = {} end
  finishPlan(ds, g, char, route)
end

-- One slice of the running plan (every frame, Core/Init's ticker). When it is done:
-- its steps in place and everything shown again; dropped and made again when asked
-- to (forced) while it ran. Returns the job's status.
function ns.PlanStep()
  local pj = ns.planJob
  if not pj then return nil end
  local status, route = pj.job.Step(ns.PLAN_SLICE_MS)
  if status == "running" then return status end
  ns.planJob = nil
  if pj.again then ns.Refresh(true); return "again" end
  if status == "error" then
    ns.Log("debug", "route: " .. tostring(route)) -- the old steps stay
    return status
  end
  if ns.ActiveDataset() ~= pj.ds then return status end
  finishPlan(pj.ds, pj.g, pj.char, route or {})
  ns.Log("debug", ("plan: %d ms over %d frames"):format(ns.Util.nowMs() - pj.started, pj.job.slices))
  ns.planFresh = true
  ns.Refresh()
  return status
end

-- The trip to the arrow's goal: legs, and where the arrow points now.
function ns.RefreshTravel()
  local goal = ns.Arrow.goal
  ns.trip = nil
  if goal and ns.char and ns.char.pos and ns.travelCtx then
    local ok, trip = pcall(ns.Travel.Plan, ns.char.pos, goal, ns.travelCtx)
    if ok then ns.trip = trip end
  end
  local spot, title = ns.Travel.NextSpot(ns.trip)
  -- the trip starts with a port (the hearthstone, a teleport): its icon on the arrow
  local first = ns.trip and ns.trip.legs[1]
  ns.Arrow.SetPort(first and first.mode == "hearth" and first.port or nil, first and first.title)
  if ns.trip and #ns.trip.legs > 1 then ns.Arrow.SetLeg(spot, title) else ns.Arrow.SetLeg(nil) end
  -- the way on foot to where the arrow points now (around walls, up the hill)
  if ns.Ground then
    local ok, err = pcall(ns.Ground.Want, goal and (ns.Arrow.pickup or spot or goal) or nil)
    if not ok then ns.Log("debug", "ground route: " .. tostring(err)) end
  end
end

local function unplanned(ds)
  local known, handIn = {}, {}
  for _, st in ipairs(ns.steps or {}) do
    for _, l in ipairs(st.lines) do
      if l.quest and not l.also then known[l.quest] = true end
      if l.kind == "turnin" then handIn[l.quest] = true end
    end
  end
  -- a guide quest finished (in the dungeon) that the plan does not hand in yet
  if ns.guide then
    for qid, entry in pairs(ns.char.active or {}) do
      if ns.guide.set[qid] and entry.complete and not handIn[qid] then return true end
    end
  end
  for qid, entry in pairs(ns.char.active or {}) do
    local q = ds.quests[qid]
    -- finished since the plan was made, and the plan does not hand it in
    if q and entry.complete and not handIn[qid] and ns.planLog and ns.planLog[qid] == true
      and not (ns.cdb and ns.cdb.skip[qid]) then return true end
    local wanted = ns.guide and ns.guide.set[qid] or (not ns.guide and q and not q.inst)
    if q and not known[qid] and (q.sn or q.so or ns.Quests.StartItem(ds, q)) and wanted and not (ns.planLog and ns.planLog[qid])
      and not (ns.cdb and ns.cdb.skip[qid]) then return true end
  end
  return false
end
ns.Unplanned = unplanned -- tests

-- What the pins and the nearby list depend on, as a few numbers (no tables, no
-- strings: this runs every few seconds): level, completed quests, the quest log
-- (ids, complete, objective texts and states; an order-free sum), known flight
-- points. Settings changes mark it dirty (ns.Invalidate).
local function strHash(s, h)
  for i = 1, #s do h = (h * 31 + s:byte(i)) % 2147483647 end
  return h
end
local function stateOf(char)
  local done = 0
  for _ in pairs(char.completed or {}) do done = done + 1 end
  local active, sum = 0, 0
  for qid, e in pairs(char.active or {}) do
    active = active + 1
    local x = qid * 7 + (e.complete and 3 or 0)
    for _, o in ipairs(e.objectives or {}) do x = strHash(o.text or "", x) + (o.finished and 1 or 0) end
    sum = (sum + x) % 2147483647
  end
  local fly = 0
  for _ in pairs(char.flyKnown or {}) do fly = fly + 1 end
  return char.level or 0, done, active, sum, fly
end
local last = {}       -- the state the pins and the nearby list were made for
local nearbyAt = {}   -- where the nearby list was made
ns.NEARBY_MOVE = 0.5  -- map percent: moving this far makes a new nearby list

function ns.Invalidate() ns.dirty = true end

-- A side part of the refresh that fails (travel, dungeon tracking, the nearby list)
-- must not stop the steps from following the quest log: logged once, skipped.
local failed = {}
local function try(what, fn, ...)
  local ok, a, b, c = pcall(fn, ...)
  if ok then return a, b, c end
  local msg = what .. ": " .. tostring(a)
  if not failed[msg] then failed[msg] = true; ns.Log("debug", msg) end
  return nil
end

-- In a dungeon, what you can do in there comes first, guide or not: a step made
-- again on every refresh (Dungeons.Inside), put in before the first open step.
local function insideStep(ds)
  local area, areas = ns.DungeonInfo.InsideAreas()
  if not area then return nil end
  return ns.Dungeons.Inside(ds, ns.char, area, areas, ns.DungeonInfo.Name(area),
    { bosses = ns.DungeonInfo.Bosses(area) })
end

-- The steps' state from the quest log (Steps.Refresh), the step inside a dungeon in
-- place: the current step's index.
local function refreshSteps(ds)
  local steps = ns.steps
  for k = #steps, 1, -1 do if steps[k].inside or steps[k].near then table.remove(steps, k) end end
  local st = try("dungeon step", insideStep, ds)
  local at = ns.Steps.Refresh(ds, ns.char, steps, ns.Game.geo)
  -- a flight point you lack close by: get it now, wherever the route goes next
  -- (not while following a member's steps)
  local follow = steps[1] and steps[1].kind == "follow"
  local fp, node
  if not follow then fp, node = ns.Steps.NearFlightPath(steps, ns.flyUnknown, ns.char.pos, ns.Game.geo, ns.nearFlight) end
  ns.nearFlight = node
  if fp and not ns.Steps.LineState(ds, ns.char, fp.lines[1]) then
    table.insert(steps, at or (#steps + 1), fp)
    at = ns.Steps.Refresh(ds, ns.char, steps, ns.Game.geo)
  end
  local open = false
  for _, l in ipairs(st and st.lines or {}) do
    if not ns.Steps.LineState(ds, ns.char, l) then open = true break end
  end
  if not open then return at end
  table.insert(steps, at or (#steps + 1), st)
  return ns.Steps.Refresh(ds, ns.char, steps, ns.Game.geo)
end

function ns.Refresh(replan)
  local ds = ns.ActiveDataset()
  if not ds then return end
  ns.char = ns.Game.Character()
  ns.Availability.Calibrate(ns.char.level, ns.char.trivialRange)
  -- what waits at your class trainer (Engine/Training), and when you last had one open
  ns.char.training = try("training", ns.TrainingData.Summary, ns.char.level)
  ns.char.trainedAt = ns.cdb and ns.cdb.trainer and ns.cdb.trainer.time or nil
  -- leveling buffs on you and their items' cooldowns (Adapters/Buffs), what Lvls!
  -- wants of them (Engine/Buffs: a line on the step, the item bar)
  local buffs, cds, names = try("buffs", ns.BuffState.State, ns.char.bag)
  ns.char.buffs, ns.char.cooldowns, ns.char.itemNames = buffs or {}, cds or {}, names or {}
  ns.wantBuffs = try("buff wants", ns.Buffs.Wanted, ds, ns.char, ns.cdb and ns.cdb.buffIgnore) or {}
  try("dungeon tracking", ns.DungeonInfo.Track, ns.char.pos)
  ns.travelCtx = try("travel", ns.TravelData.Context, ds, ns.char) or ns.travelCtx
  local known, unknown, unsure
  if ns.char.pos then known, unknown, unsure = try("flight points", ns.TravelData.FlyNodes, ds, ns.char.pos.map, ns.char.faction) end
  known, unknown = known or {}, unknown or {}
  ns.char.flyKnown = {}
  for _, f in ipairs(known) do ns.char.flyKnown[f.id] = true end
  -- to pick up: the points you lack, and the ones no flight master's map confirmed
  -- yet (the client's isUndiscovered calls points you never got discovered, so before
  -- your first flight map on a continent every point you lack is one of these). Its
  -- flight master's map settles it either way.
  ns.flyUnknown = {}
  for _, f in ipairs(unknown) do ns.flyUnknown[#ns.flyUnknown + 1] = f end
  for _, f in ipairs(unsure or {}) do ns.flyUnknown[#ns.flyUnknown + 1] = f end
  local s = ns.db.settings
  local lv, done, active, sum, fly = stateOf(ns.char)
  -- an item in your bags that starts a quest is a line of the current step (Steps:
  -- "Use Odd Tome"), not a reason to plan again: once used, the quest is in the log
  -- and unplanned() plans it
  local pos = ns.char.pos
  local map = pos and pos.map
  local changed = replan or ns.dirty or lv ~= last.lv or done ~= last.done or active ~= last.active
    or sum ~= last.sum or fly ~= last.fly
  local newMap = map ~= last.map
  ns.dirty = false
  last.lv, last.done, last.active, last.sum, last.fly, last.map = lv, done, active, sum, fly, map
  local moved = pos and (nearbyAt.map ~= pos.map or math.abs(pos.x - nearbyAt.x) > ns.NEARBY_MOVE
    or math.abs(pos.y - nearbyAt.y) > ns.NEARBY_MOVE)
  if changed or moved or not ns.nearby then
    ns.nearby = try("nearby", ns.Quests.Nearby, ds, ns.char, ns.Game.geo, { limit = 10, maxDist = 3000,
      showLow = false, showTrivial = s.showTrivial, showDungeon = s.showDungeon,
      showRepeatable = s.showRepeatable }) or ns.nearby or {}
    if pos then nearbyAt.map, nearbyAt.x, nearbyAt.y = pos.map, pos.x, pos.y end
  end
  if ns.replanSoon then replan, ns.replanSoon = true, nil end
  if replan or not ns.steps then plan(ds, replan) end
  ns.stepIndex = refreshSteps(ds)
  -- you walked off from a talk step without its quests: planned without them
  if not replan and leftBehind(ds) then
    plan(ds, true)
    ns.stepIndex = refreshSteps(ds)
  end
  -- a guide is short on purpose: it is re-planned when it runs out, not when it is short
  local short = (not ns.guide or ns.guide.zone) and ns.Steps.Remaining(ns.steps, ns.stepIndex or 1) < ns.REPLAN_BELOW
  -- a plan just finished (PlanStep) is taken as it is, as when it was made here
  local fresh = ns.planFresh
  ns.planFresh = nil
  if not replan and not fresh and not ns.planJob and (not ns.stepIndex or short
      or not ns.Steps.Valid(ds, ns.char, ns.steps, ns.stepIndex) or unplanned(ds) or offRoute()) then
    plan(ds)
    ns.stepIndex = refreshSteps(ds)
  end
  -- the arrow follows the current step unless you pointed it somewhere yourself
  -- (a manual target stays until the step changes; browsing steps keeps its own)
  local st = ns.stepIndex and ns.steps[ns.stepIndex]
  -- the route moved on: browsing ends, the viewer and arrow show the new step (a step
  -- browsed to would otherwise stay on screen once it, or the steps before it, are done)
  if st ~= ns.arrowStep then ns.Viewer.view = nil end
  -- the step browsed to got done while the current one did not (you browsed past a
  -- step you will not do, a pre-quest whose follow-up you did): browsing moves on to
  -- the next open step after it, the arrow with it (none left: the current step)
  local V = ns.Viewer
  local seen = V.view and ns.steps[V.view]
  if seen and V.viewOpen and seen.done then
    local j = V.view + 1
    while ns.steps[j] and ns.steps[j].done do j = j + 1 end
    local nxt = ns.steps[j]
    if nxt then
      V.view = j
      local spot, title = ns.Steps.Goal(nxt)
      ns.Arrow.SetTarget(spot, title, true, nxt.kind == "work" and nxt.lines or nil)
    else
      V.view, ns.arrowStep = nil, nil
    end
  end
  if st and st.kind == "dungeon" and ns.DungeonInfo.Inside(st.area) then
    ns.Arrow.SetTarget(nil) -- in there: nothing to point at
  elseif not st then
    ns.Arrow.SetTarget(nil)
  elseif not ns.Viewer.view and (st ~= ns.arrowStep or not ns.Arrow.goal or ns.Steps.Goal(st) ~= ns.arrowSpot) then
    -- a new step, or the step moved (its first objective done: Steps.Place; its
    -- flight path learned: on from the flight master to the step)
    local spot, title = ns.Steps.Goal(st)
    ns.Arrow.SetTarget(spot, title, false, st.kind == "work" and st.lines or nil)
  elseif changed or moved then
    ns.RefreshTravel() -- the way there only changes when you move or something changed
  end
  -- the same step, its title moved on ("Kill 12 Kobold Laborer (3/12)")
  local goal, goalTitle = ns.Steps.Goal(st)
  if st and st == ns.arrowStep then ns.Arrow.SetTitle(goalTitle) end
  ns.arrowStep, ns.arrowSpot = st, goal
  if ns.sync and ns.sync.mode == "catchup" then ns.GroupSync.SendStep(st) end
  ns.Events.Fire("LVLS_UPDATED")
  -- the pins only when what they show can have changed (they are the costly part)
  if changed or newMap then ns.Events.Fire("LVLS_PINS") end
end

ns.Events.On("LVLS_STATE", function()
  if ns.db then ns.Refresh() end
end)

local function onAddonLoaded()
  LvlsDB = ns.InitDB(LvlsDB)
  LvlsCharDB = ns.InitCharDB(LvlsCharDB)
  ns.db, ns.cdb = LvlsDB, LvlsCharDB
  ns.Gather.Init(LvlsDB)
  if LvlsDB.settings.debug then ns.logLevel = LEVELS.debug end
end

local function onLogin()
  local ok, why = ns.QuestieDB.Connect()
  ns.questiedb = ok
  if not ok then
    ns.Log("warn", why .. ": prerequisites fall back to quest chains only. Install QuestieDB for exact quest availability.")
  end
  local ds = ns.ActiveDataset()
  if not ds then
    ns.Log("warn", "no quest data for this client (" .. tostring(ns.Game.Flavor()) .. ")")
  elseif ok then
    local n, moved = ns.QuestieDB.Patch(ds)
    if n > 0 then ns.Log("debug", ("QuestieDB: Forever's levels and givers for %d quests"):format(n)) end
    if (moved or 0) > 0 then ns.Log("debug", ("QuestieDB: where %d quest npcs stand"):format(moved)) end
  end
  ns.Events.Fire("LVLS_LOADED")
  ns.Refresh(true)
end

local commands = ns.commands

commands.show = function() ns.Viewer.Show() end

commands.nearby = function()
  local ds = ns.ActiveDataset()
  if not ds or not ns.nearby or #ns.nearby == 0 then ns.Log("info", "no available quests nearby"); return end
  for i = 1, math.min(8, #ns.nearby) do
    local n = ns.nearby[i]
    local q = ds.quests[n.quest]
    ns.Log("info", ("[%s] %s  %s"):format(q.l or "?", q.n, ns.Util.yards(n.dist)))
  end
end

-- Why the arrow does or does not count you as in the step's quest area.
commands.area = function()
  local g = ns.Arrow.goal
  local pos = ns.Game.Position()
  if not g or not g.lines then ns.Log("info", "the arrow's goal is not a work step"); return end
  if not pos then ns.Log("info", "no position"); return end
  local lines = ns.Arrow.Primary(g.lines, g.spot)
  local any, near, inside = ns.Arrow.CheckArea(pos, lines)
  local d = ns.Arrow.areaNearest
  ns.Log("info", ("quests %s on map %d at %.1f, %.1f"):format(table.concat(ns.Arrow.AreaQuests(lines), ","),
    pos.map, pos.x, pos.y))
  ns.Log("info", ("nearest objective spawn: %s (%s)"):format(d < math.huge and ns.Util.yards(d) or "none",
    near and "near" or "not near"))
  ns.Log("info", ("game's area: %s (%s)"):format(inside and "inside" or "not inside", tostring(ns.Arrow.areaWhy)))
  ns.Log("info", any and "=> in the quest area" or "=> not in the quest area")
end

commands.status = function()
  local ds, flavor = ns.ActiveDataset()
  ns.Log("info", ("flavor %s, dataset %s"):format(flavor,
    ds and ("%d quests (%s)"):format(ns.Util.count(ds.quests), tostring(ds.meta.generated)) or "MISSING"))
  ns.Log("info", "QuestieDB: " .. (ns.QuestieDB.Connected() and "connected" or "not available"))
  if ns.char and ns.char.pos then
    ns.Log("info", ("you are on %s at %.1f, %.1f"):format(ns.Game.MapName(ns.char.pos.map), ns.char.pos.x, ns.char.pos.y))
  end
end

commands.route = function()
  ns.Refresh(true)
  local ds = ns.ActiveDataset()
  if not ds or not ns.route or #ns.route == 0 then ns.Log("info", "no route from here"); return end
  for i = 1, math.min(10, #ns.route) do
    ns.Log("info", ("%d. %s"):format(i, ns.Route.Describe(ds, ns.route[i])))
  end
end

commands.next = function()
  local st = ns.stepIndex and ns.steps[ns.stepIndex]
  if st then
    local spot, title = ns.Steps.Goal(st)
    ns.Arrow.SetTarget(spot, title, false, st.kind == "work" and st.lines or nil)
  end
end

-- Skip a quest (the route leaves it out) or take it back.
function ns.SetSkip(qid, on)
  local ds = ns.ActiveDataset()
  local q = ds and ds.quests[qid]
  if not q or not ns.cdb then return end
  ns.cdb.skip[qid] = on and true or nil
  if on and ns.GatherLog then ns.GatherLog.Skipped(qid) end
  ns.Log("info", (on and "skipping %s (/lvls unskip to take it back)" or "no longer skipping %s"):format(q.n))
  ns.Refresh(true)
end

-- Leave what waits at your class trainer now (right-click the train line); a higher
-- rank brings a spell back. on = false: take every one back.
function ns.IgnoreTraining(on)
  if not ns.cdb then return end
  if on == false then
    local n = 0
    for _ in pairs(ns.cdb.trainIgnore) do n = n + 1 end
    ns.cdb.trainIgnore = {}
    ns.Log("info", ("no longer ignoring %d spell%s at your trainer"):format(n, n == 1 and "" or "s"))
  else
    local t = ns.char and ns.char.training
    if not t or t.count == 0 then return end
    ns.Training.Ignore(t, ns.cdb.trainIgnore)
    ns.Log("info", ("ignoring %s at your trainer until a higher rank (/lvls unskip training takes it back)")
      :format(ns.Training.Names(t, 99)))
  end
  ns.TrainingData.Invalidate()
  ns.Refresh(true)
end

-- Stop wanting a leveling buff (right-click its line, Engine/Buffs): "get" leaves its
-- quest chain, "use" stops the reminder to use it. on = false: want them all again.
function ns.IgnoreBuff(item, what)
  if not ns.cdb then return end
  if what == false then
    local n = 0
    for _ in pairs(ns.cdb.buffIgnore) do n = n + 1 end
    ns.cdb.buffIgnore = {}
    ns.Log("info", ("wanting %d leveling buff%s again"):format(n, n == 1 and "" or "s"))
  else
    local b = item == ns.Buffs.FOOD and { name = "food for Well Fed" } or ns.Buffs.Find(item)
    if not b then return end
    ns.cdb.buffIgnore[item] = what
    if item == ns.Buffs.FOOD then
      ns.Log("info", "no more reminders to eat for Well Fed (/lvls unskip buffs takes it back)")
    elseif what == "use" then
      ns.Log("info", ("no more reminders to use your %s (/lvls unskip buffs takes it back)"):format(b.name))
    else
      ns.Log("info", ("not getting the %s (the Guides menu still has it; /lvls unskip buffs takes it back)"):format(b.name))
    end
  end
  ns.Refresh(true)
end

-- Leveling buffs you can get now (Engine/Buffs.Chain of each, open ones in reach).
function ns.BuffChains()
  local ds = ns.ActiveDataset()
  if not ds or not ns.char then return {} end
  local out = {}
  for _, b in ipairs(ns.Buffs.List()) do
    local c = not (ns.char.completed[b.quest] or (ns.char.bag and ns.char.bag[b.item])) and ns.Buffs.Chain(ds, ns.char, b)
    if c and c.open > 0 then out[#out + 1] = c end
  end
  return out
end

-- Start the guide to a leveling buff (its item id) or stop it (nil).
function ns.SetBuffGuide(item)
  local ds = ns.ActiveDataset()
  if not ds or not ns.cdb then return end
  ns.cdb.guide, ns.cdb.classGuide, ns.cdb.zoneGuide, ns.cdb.buffGuide = nil, nil, nil, item
  ns.Viewer.view = nil
  local b = item and ns.Buffs.Find(item)
  local chain = b and ns.Buffs.Chain(ds, ns.char, b)
  if chain and #chain.reach == 0 then
    ns.cdb.buffGuide = nil
    ns.Log("info", ("%s: not before level %d"):format(chain.name, chain.minLevel))
    return
  end
  if chain then
    ns.Log("info", ("%s guide: %d quest%s, %s"):format(chain.name, chain.open, chain.open == 1 and "" or "s",
      ns.Buffs.Gain(b)))
  elseif not item then
    ns.Log("info", "guide stopped: back to the leveling route")
  end
  ns.Refresh(true)
end

-- quests whose name contains `text` (or with that id) among `ids`
local function matching(ds, ids, text)
  local out, id, low = {}, tonumber(text), text:lower()
  for qid in pairs(ids) do
    local q = ds.quests[qid]
    if q and (qid == id or (not id and q.n:lower():find(low, 1, true))) then out[#out + 1] = qid end
  end
  table.sort(out)
  return out
end

commands.skip = function(arg)
  local ds = ns.ActiveDataset()
  if not ds then return end
  if arg == "" then
    local n = 0
    for qid in pairs(ns.cdb.skip) do
      local q = ds.quests[qid]
      ns.Log("info", ("skipped: %s (%d)"):format(q and q.n or "?", qid)); n = n + 1
    end
    for qid in pairs(ns.missed) do
      local q = ds.quests[qid]
      ns.Log("info", ("missed this session: %s (%d)"):format(q and q.n or "?", qid)); n = n + 1
    end
    if n == 0 then ns.Log("info", "nothing skipped. Right-click a line in the viewer, or /lvls skip <quest name>") end
    return
  end
  -- the quests of the current plan and the log first, then the whole dataset
  local ids = {}
  for _, st in ipairs(ns.steps or {}) do for _, l in ipairs(st.lines) do if l.quest then ids[l.quest] = true end end end
  for qid in pairs(ns.char and ns.char.active or {}) do ids[qid] = true end
  local found = matching(ds, ids, arg)
  if #found == 0 then found = matching(ds, ds.quests, arg) end
  if #found == 0 then ns.Log("info", "no quest matches " .. arg); return end
  for _, qid in ipairs(found) do ns.cdb.skip[qid] = true end
  ns.Log("info", ("skipping %d quest%s matching %s"):format(#found, #found == 1 and "" or "s", arg))
  ns.Refresh(true)
end

-- /lvls why <quest>: why the route does or does not plan it
commands.why = function(arg)
  local ds = ns.ActiveDataset()
  if not ds or not ns.char then return end
  local found = matching(ds, ds.quests, arg or "")
  if (arg or "") == "" or #found == 0 then ns.Log("info", "/lvls why <quest name or id>") return end
  for i, qid in ipairs(found) do
    if i > 5 then ns.Log("info", ("... and %d more"):format(#found - 5)) break end
    ns.Log("info", ("%s (%d): %s"):format(ds.quests[qid].n, qid, ns.Route.Why(ds, ns.char, qid)))
  end
end

commands.unskip = function(arg)
  if arg:lower() == "training" or arg:lower() == "all" then
    if next(ns.cdb.trainIgnore) or arg:lower() == "training" then ns.IgnoreTraining(false) end
    if arg:lower() == "training" then return end
  end
  if arg:lower() == "buffs" or arg:lower() == "all" then
    if next(ns.cdb.buffIgnore) or arg:lower() == "buffs" then ns.IgnoreBuff(nil, false) end
    if arg:lower() == "buffs" then return end
  end
  local ds = ns.ActiveDataset()
  if not ds then return end
  local found = arg:lower() == "all" and matching(ds, ns.cdb.skip, "") or matching(ds, ns.cdb.skip, arg)
  for _, qid in ipairs(found) do ns.cdb.skip[qid] = nil end
  local missed = 0
  for qid in pairs(ns.missed) do
    if arg:lower() == "all" or #matching(ds, { [qid] = true }, arg) > 0 then ns.missed[qid] = nil; missed = missed + 1 end
  end
  ns.Log("info", ("no longer skipping %d quest%s"):format(#found + missed, #found + missed == 1 and "" or "s"))
  ns.Refresh(true)
end

-- Dungeon guides ------------------------------------------------------------

-- Dungeons with quests for this character (Engine/Dungeons.List).
function ns.GuideList()
  local ds = ns.ActiveDataset()
  if not ds or not ns.char then return {} end
  return ns.Dungeons.List(ds, ns.char, ns.DungeonInfo.env)
end

-- Start a dungeon guide (area id) or stop it (nil).
function ns.SetGuide(area)
  local ds = ns.ActiveDataset()
  if not ds or not ns.cdb then return end
  ns.cdb.guide, ns.cdb.classGuide, ns.cdb.zoneGuide, ns.cdb.buffGuide = area, nil, nil, nil
  if ns.sync and not area then ns.SetSync(nil) return end
  ns.Viewer.view = nil
  if area then
    local g = ns.Dungeons.Set(ds, ns.char, area)
    local lead = #g.order - #g.roots
    ns.Log("info", ("%s guide: %d quest%s there, %d leading up to them"):format(ns.DungeonInfo.Name(area),
      #g.roots, #g.roots == 1 and "" or "s", lead))
  else
    ns.Log("info", "guide stopped: back to the leveling route")
  end
  ns.Refresh(true)
end

-- Class quest chains of this character (Engine/ClassQuests.Chains).
function ns.ClassChains()
  local ds = ns.ActiveDataset()
  if not ds or not ns.char then return {} end
  return ns.ClassQuests.Chains(ds, ns.char)
end

-- Start a class quest guide (chain id) or stop it (nil).
function ns.SetClassGuide(id)
  local ds = ns.ActiveDataset()
  if not ds or not ns.cdb then return end
  ns.cdb.guide, ns.cdb.classGuide, ns.cdb.zoneGuide, ns.cdb.buffGuide = nil, id, nil, nil
  ns.Viewer.view = nil
  local chain = id and ns.ClassQuests.Find(ds, ns.char, id)
  if chain and #chain.reach == 0 then
    ns.cdb.classGuide = nil
    ns.Log("info", ("%s: not before level %d"):format(chain.name, chain.minLevel))
    return
  end
  if chain then
    local g = ns.ClassQuests.Set(ds, ns.char, chain)
    ns.Log("info", ("%s guide: %d class quest%s, %d leading up to them"):format(chain.name, #g.roots,
      #g.roots == 1 and "" or "s", #g.order - #g.roots))
  elseif not id then
    ns.Log("info", "guide stopped: back to the leveling route")
  end
  ns.Refresh(true)
end

-- Zones with quests for this character, the best for you first (Engine/Zones.List).
function ns.ZoneList()
  local ds = ns.ActiveDataset()
  if not ds or not ns.char then return {} end
  return ns.Zones.List(ds, ns.char, ns.DifficultyModel().above)
end

-- Start a zone guide (map id) or stop it (nil).
function ns.SetZoneGuide(map)
  local ds = ns.ActiveDataset()
  if not ds or not ns.cdb then return end
  ns.cdb.guide, ns.cdb.classGuide, ns.cdb.zoneGuide, ns.cdb.buffGuide = nil, nil, map, nil
  ns.Viewer.view = nil
  if map then
    local l = ns.Zones.Left(ds, ns.char, map, ns.DifficultyModel().above)
    ns.Log("info", ("%s guide: %d quest%s to take now, %d in your log"):format(ds.maps[map] or ("map " .. map),
      #l.ready, #l.ready == 1 and "" or "s", #l.active))
  else
    ns.Log("info", "guide stopped: back to the leveling route")
  end
  ns.Refresh(true)
end

-- /lvls guide [<dungeon or class quest> | class [<name>] | zone [<name>] | off]: without a name, the list
commands.guide = function(arg)
  arg = (arg or ""):lower()
  if arg == "off" or arg == "stop" then ns.SetGuide(nil) return end
  local buffArg = arg:match("^buffs?%s*(.*)$")
  if buffArg then
    local chains = ns.BuffChains()
    for _, c in ipairs(chains) do
      if c.name:lower():find(buffArg, 1, true) then ns.SetBuffGuide(c.buff.item) return end
    end
    ns.Log("info", #chains == 0 and "no leveling buff left to get" or ("no leveling buff matches " .. buffArg))
    return
  end
  local zoneArg = arg:match("^zone%s*(.*)$")
  if zoneArg then
    local zones = ns.ZoneList()
    if zoneArg == "" then
      if #zones == 0 then ns.Log("info", "no zone has quests for you") return end
      for i, z in ipairs(zones) do
        if i > 10 then break end
        ns.Log("info", ("%s%s (%s-%s): %d quest%s now, %d in your log"):format(ns.cdb.zoneGuide == z.map and "> " or "",
          z.name, z.minLevel or "?", z.maxLevel or "?", z.ready, z.ready == 1 and "" or "s", z.active))
      end
      ns.Log("info", "/lvls guide zone <name> quests there")
      return
    end
    for _, z in ipairs(zones) do
      if z.name:lower() == zoneArg then ns.SetZoneGuide(z.map) return end
    end
    for _, z in ipairs(zones) do
      if z.name:lower():find(zoneArg, 1, true) then ns.SetZoneGuide(z.map) return end
    end
    ns.Log("info", "no zone with quests for you matches " .. zoneArg)
    return
  end
  local classArg = arg:match("^class%s*(.*)$")
  if classArg then
    local chains = ns.ClassChains()
    if classArg == "" then
      if #chains == 0 then ns.Log("info", "no class quests left for you") return end
      for _, c in ipairs(chains) do
        local when = c.minLevel > (ns.char.level or 1) and (" (from level %d)"):format(c.minLevel) or ""
        ns.Log("info", ("%s%s: %d quest%s%s"):format(ns.cdb.classGuide == c.id and "> " or "", c.name, c.open,
          c.open == 1 and "" or "s", when))
      end
      ns.Log("info", "/lvls guide class <name> starts one")
      return
    end
    for _, c in ipairs(chains) do
      if c.name:lower():find(classArg, 1, true) then ns.SetClassGuide(c.id) return end
    end
    ns.Log("info", "no class quest chain matches " .. classArg)
    return
  end
  local list = ns.GuideList()
  if arg == "" then
    if #list == 0 then ns.Log("info", "no dungeon has quests for you") return end
    for _, d in ipairs(list) do
      if d.open > 0 then
        ns.Log("info", ("%s%s (%s-%s): %d quest%s"):format(ns.cdb.guide == d.area and "> " or "", d.name,
          d.minLevel or "?", d.maxLevel or "?", d.open, d.open == 1 and "" or "s"))
      end
    end
    ns.Log("info", "/lvls guide <dungeon> starts a guide, /lvls guide class lists class quests, /lvls guide zone lists zones, /lvls guide off stops it")
    return
  end
  for _, d in ipairs(list) do
    if d.name:lower():find(arg, 1, true) then ns.SetGuide(d.area) return end
  end
  for _, c in ipairs(ns.ClassChains()) do
    if c.name:lower():find(arg, 1, true) then ns.SetClassGuide(c.id) return end
  end
  ns.Log("info", "no dungeon or class quest matches " .. arg)
end

-- /lvls fights [reset]: what Lvls! learned from your fights
commands.fights = function(arg)
  if arg == "reset" then
    ns.cdb.fights = {}
    ns.Events.Fire("LVLS_FIGHT", nil)
    ns.Log("info", "fight history cleared")
    return
  end
  local m = ns.DifficultyModel()
  local n = #ns.cdb.fights
  ns.Log("info", ("%d fights recorded (the last %d count)"):format(n, ns.Difficulty.RECENT))
  for d = -5, 5 do
    local b = m.diffs[d]
    if b then
      ns.Log("info", ("  mobs %+d levels: %d fights, strain %.2f, %d death%s%s"):format(d, b.n, b.strain, b.deaths,
        b.deaths == 1 and "" or "s", m.hard[d] and "  HARD" or ""))
    end
  end
  if m.elite.n > 0 then ns.Log("info", ("  elites and rares: %d fights, strain %.2f"):format(m.elite.n, m.elite.strain)) end
  ns.Log("info", ("quests up to %+d levels%s; a kill takes %s"):format(m.above,
    m.above < ns.Difficulty.DEFAULT_ABOVE and " (lowered by hard fights)" or "",
    m.killSecs and (math.floor(m.killSecs + 0.5) .. " s") or
      ("about %d s (not enough fights yet)"):format(ns.Difficulty.FIGHT_SECS + ns.Difficulty.WALK_SECS)))
  local D, lvl, style = ns.Difficulty, ns.char and ns.char.level or 1, ns.Difficulty.Style(ns.char and ns.char.class)
  local parts = {}
  for d = -2, 4 do parts[#parts + 1] = ("%+d: %d s"):format(d, math.floor(D.KillTime(m, lvl + d, lvl, nil, style) + 0.5)) end
  ns.Log("info", "a kill by mob level (walk and rest included): " .. table.concat(parts, ", "))
end

-- Group sync -------------------------------------------------------------------

-- Members with Lvls! and what you could catch up on with each: { name, count, level, version }.
function ns.SyncPeers()
  local ds = ns.ActiveDataset()
  local out = {}
  if not ds or not ns.char then return out end
  for name, p in pairs(ns.GroupSync.peers) do
    local count = p.state and #ns.Sync.Missing(ds, ns.char, p.state) or 0
    out[#out + 1] = { name = name, count = count, level = p.state and p.state.level, version = p.version }
  end
  table.sort(out, function(a, b) return a.name < b.name end)
  return out
end

-- Catch up with a member (mode "catchup"), follow one ("follow"), or stop (nil).
function ns.SetSync(name, mode)
  local was = ns.sync
  if was and was.mode == "catchup" and (not name or was.with ~= name) then ns.GroupSync.Send("X") end
  if was and was.mode == "follow" and (not name or was.with ~= name or mode ~= "follow") then
    ns.GroupSync.Send(("F|%s|off"):format(was.with))
  end
  ns.followStep = nil
  if not name then
    ns.sync = nil
    if was then ns.Log("info", "sync stopped") end
  else
    ns.sync = { mode = mode or "catchup", with = name }
    if ns.sync.mode == "catchup" then
      local ds = ns.ActiveDataset()
      local peer = ns.GroupSync.peers[name]
      local count = (ds and peer and peer.state) and #ns.Sync.Missing(ds, ns.char, peer.state) or 0
      ns.GroupSync.Send(("Q|%s|%d"):format(name, count))
      ns.Log("info", ("catching up with %s: %d quest%s and what they need"):format(name, count, count == 1 and "" or "s"))
    else
      ns.GroupSync.Send(("F|%s|on"):format(name))
      ns.GroupSync.requests[name] = nil
      ns.Log("info", ("following %s's route"):format(name))
    end
  end
  ns.asking = nil
  ns.Refresh(true)
end

-- A member has done quests you have not: ask once (again when it grew by 3).
local syncAsked = {}
ns.Events.On("LVLS_PEERS", function(name)
  if not ns.db or not ns.db.settings.askSync or ns.sync or ns.asking then return end
  if type(InCombatLockdown) == "function" and InCombatLockdown() then return end
  local ds = ns.ActiveDataset()
  local peer = ns.GroupSync.peers[name]
  if not ds or not ns.char or not (peer and peer.state) then return end
  local count = #ns.Sync.Missing(ds, ns.char, peer.state)
  if count < ns.SYNC_MIN or (syncAsked[name] and count < syncAsked[name] + 3) then return end
  syncAsked[name] = count
  ns.asking = "sync"
  if ns.SyncPrompt and ns.SyncPrompt.AskCatchUp(name, count) then return end
  ns.asking = nil
  ns.Log("info", ("%s has done %d quests you have not: /lvls sync %s to catch up"):format(name, count, name:lower()))
end)
ns.SYNC_MIN = 2

-- A member asks to catch up with you: follow their route?
function ns.AskFollow(name, count)
  if not ns.db or not ns.db.settings.askSync then return end
  if ns.SyncPrompt and ns.SyncPrompt.AskFollow(name, count) then return end
  ns.Log("info", ("%s wants to catch up with you (%d quests): /lvls sync follow %s to help"):format(name, count, name:lower()))
end

-- /lvls sync [<name> | follow <name> | off]
commands.sync = function(arg)
  arg = arg or ""
  local low = arg:lower()
  if low == "off" or low == "stop" then ns.SetSync(nil) return end
  local function find(n)
    for name in pairs(ns.GroupSync.peers) do if name:lower():find(n, 1, true) == 1 then return name end end
  end
  local who = low:match("^follow%s+(.+)$")
  if who then
    local name = find(who)
    if name then ns.SetSync(name, "follow") else ns.Log("info", "no group member with Lvls! called " .. who) end
    return
  end
  if low ~= "" then
    local name = find(low)
    if name then ns.SetSync(name, "catchup") else ns.Log("info", "no group member with Lvls! called " .. low) end
    return
  end
  local peers = ns.SyncPeers()
  if #peers == 0 then ns.Log("info", "nobody in your group runs Lvls! (or they have not answered yet)") return end
  for _, p in ipairs(peers) do
    if p.version ~= "ok" then
      ns.Log("info", ("%s: another version of Lvls!, update both to sync"):format(p.name))
    else
      ns.Log("info", ("%s (level %s): %d quest%s you could catch up on"):format(p.name, p.level or "?", p.count,
        p.count == 1 and "" or "s"))
    end
  end
  if ns.sync then ns.Log("info", (ns.sync.mode == "catchup" and "catching up with %s" or "following %s"):format(ns.sync.with)) end
  ns.Log("info", "/lvls sync <name> catches up, /lvls sync follow <name> helps, /lvls sync off stops")
end

commands.settings = function()
  if not ns.Settings.Open() then ns.Log("info", "the settings page is not available: use /lvls help") end
end
commands.options, commands.config = commands.settings, commands.settings

-- /lvls spec [auto | <name> | 1-3]: the spec gear is judged for
commands.spec = function(arg)
  local token = ns.GearData.Class()
  local specs = ns.Gear.SPECS[token] or {}
  arg = (arg or ""):lower()
  if arg ~= "" then
    local pick
    if arg == "auto" or arg == "0" then pick = 0 end
    for i, sp in ipairs(specs) do
      if arg == tostring(i) or sp.name:lower():find(arg, 1, true) == 1 then pick = i end
    end
    if not pick then ns.Log("info", "no such spec: " .. arg); return end
    ns.cdb.spec = pick
  end
  local _, _, name, source = ns.GearData.Spec()
  local points = table.concat(ns.GearData.Points(), "/")
  ns.Log("info", ("spec: %s (%s; talent points %s)"):format(name or "?", source, points))
end

-- /lvls talents [off | next]: the spec and build window; off: leave the talents
-- alone; next (or learn): say which points the build wants now
commands.talents = function(arg)
  arg = (arg or ""):lower()
  if arg == "off" then
    ns.TalentsData.TurnOff()
    ns.Log("info", "talents: off. /lvls talents to choose a build again")
  elseif arg == "next" or arg == "learn" then
    local plan, stop = ns.TalentsData.Due(true)
    if #plan > 0 then
      ns.Log("info", ("talents to learn: %s. Open your talents (N): Lvls! marks them"):format(ns.TalentsData.PlanText(plan)))
    elseif not ns.TalentsData.ActiveBuild() then
      ns.Log("info", "talents: no build chosen (/lvls talents)")
    else
      ns.Log("info", "talents: " .. (stop and ("the build stops at " .. stop) or "no points to spend"))
    end
  else
    ns.TalentsUI.Pick()
  end
end
commands.talent = commands.talents

commands.gear = function()
  local _, label = ns.GearData.Scorer()
  ns.Log("info", "judging gear with " .. label)
end

local QUALITY = { white = 1, common = 1, green = 2, uncommon = 2, blue = 3, rare = 3, purple = 4, epic = 4 }
commands.quality = function(arg)
  local q = tonumber(arg) or QUALITY[(arg or ""):lower()]
  if q and q >= 0 and q <= 4 then ns.db.settings.equipMaxQuality = q end
  ns.Log("info", ("items that bind when equipped are put on up to quality %d"):format(ns.db.settings.equipMaxQuality))
end

-- /lvls weights: list; lvls: Lvls' own; else the Pawn scale whose name contains it
commands.weights = function(arg)
  arg = (arg or ""):lower()
  local scales = ns.GearData.PawnScales()
  if arg == "lvls" then
    ns.cdb.pawnScale = ""
  elseif arg ~= "" then
    local hit
    for _, o in ipairs(scales) do
      if o[1]:lower() == arg or o[2]:lower() == arg then hit = o break end
      if not hit and (o[1]:lower():find(arg, 1, true) or o[2]:lower():find(arg, 1, true)) then hit = o end
    end
    if hit then ns.cdb.pawnScale = hit[1] else ns.Log("warn", "no Pawn scale matches " .. arg) end
  end
  local pick = ns.cdb.pawnScale
  ns.Log("info", "stat weights: " .. (pick ~= "" and ("Pawn scale " .. pick) or "Lvls' own"))
  if arg == "" then
    for _, o in ipairs(scales) do ns.Log("info", "  Pawn: " .. o[2]) end
    if #scales == 0 then ns.Log("info", "  no Pawn scales (Pawn not installed?)") end
  end
end

local TOGGLES = { accept = "autoAccept", deliver = "autoDeliver", reward = "autoReward", gold = "rewardGold", flight = "skipFlightGossip",
  equip = "autoEquip", bind = "autoEquipBind", junk = "autoSellJunk", repair = "autoRepair", zone = "zoneFirst", classquests = "classQuests", trainsteps = "trainSteps",
  grind = "suggestGrind", learn = "learnFights", groupsync = "groupSync", asksync = "askSync", map = "worldMap", mapline = "mapRoute", minimap = "minimap", miniroute = "minimapRoute", button = "minimapButton", objectives = "objectives", arrow = "arrow", low = "showLow",
  trivial = "showTrivial", dungeon = "showDungeon", repeatable = "showRepeatable", growup = "viewerGrowUp",
  giver = "detectGiver" }
for cmd, key in pairs(TOGGLES) do
  commands[cmd] = function()
    ns.db.settings[key] = not ns.db.settings[key]
    ns.Invalidate()
    ns.Log("info", ("%s %s"):format(cmd, ns.db.settings[key] and "on" or "off"))
    if key == "viewerGrowUp" and ns.Viewer then ns.Viewer.Anchor() end
    ns.Refresh(key == "zoneFirst")
  end
end

-- /lvls train: what waits at your class trainer
commands.train = function()
  local t = ns.char and ns.char.training
  if not t then ns.Log("info", "nothing known about your trainer yet: open a class trainer's window once"); return end
  local line = ns.Training.Line(t, ns.TrainingData.Money())
  ns.Log("info", line or ("nothing to train now" .. (t.nextLevel and (", next at level %d"):format(t.nextLevel) or "")))
  for _, e in ipairs(t.spells) do
    ns.Log("info", ("  %s%s (level %d, %s)%s"):format(e.n, e.rank and (" " .. e.rank) or "", e.l or 0,
      e.kind == "new" and "new" or e.kind == "used" and "on your bars" or "not on your bars",
      e.c > 0 and (", " .. ns.Util.money(e.c)) or ""))
  end
  if t.source == "spellbook" then ns.Log("info", "  (from the spellbook: open a class trainer's window once for ranks and costs)") end
  if t.nextLevel then ns.Log("info", ("  next at level %d"):format(t.nextLevel)) end
end

-- /lvls walk [0-4]: how much the arrow leads the way on foot out in the world;
-- /lvls walk in [0-4]: inside buildings and caves
commands.walk = function(arg)
  arg = arg or ""
  local inside = arg:match("^%s*in%a*")
  local key = inside and "groundHelpIndoors" or "groundHelp"
  local v = tonumber(inside and arg:sub(#inside + 1) or arg)
  if v and v >= 0 and v <= ns.Nav.HELP_MAX then ns.Settings.Set(key, math.floor(v)) end
  local S = ns.Settings
  ns.Log("info", "turn-by-turn: outdoors " .. S.HelpLabel(ns.db.settings.groundHelp)
    .. ", buildings and caves " .. S.HelpLabel(ns.db.settings.groundHelpIndoors))
end

commands.record = function(arg) ns.TravelData.Record(arg) end

-- /lvls note <text>: a note on where your target stands ("At the top of the tower"),
-- else on the current step's npc / object; shown on its steps and under the arrow.
-- /lvls note: show it (and what the players' comments say); /lvls note clear: remove yours (the shipped one shows again).
commands.note = function(arg)
  local ds = ns.ActiveDataset and ns.ActiveDataset()
  local kind, id = ns.Auto.Npc("target")
  local name = kind and UnitName and ns.Util.plain(UnitName("target"))
  if not kind then
    local st = ns.steps and ns.stepIndex and ns.steps[ns.stepIndex]
    local sp = st and st.spot
    if sp and (sp.kind == "n" or sp.kind == "o") and sp.id then
      kind, id = sp.kind, sp.id
      local rec = ds and (kind == "o" and ds.objects or ds.npcs)[id]
      name = rec and rec.n
    end
  end
  if not kind then ns.Log("info", "target the npc (or stand at the step) the note is about"); return end
  name = name or ((kind == "o" and "object " or "npc ") .. id)
  if arg == "" then
    local note = ns.Notes.Get(kind, id)
    ns.Log("info", note and ("%s: %s"):format(name, note) or ("no note on %s; /lvls note <text> writes one"):format(name))
    for _, c in ipairs(ns.Notes.Comments(kind, id)) do
      ns.Log("info", ("  comments (%+d): %s"):format(c.v, c.text))
    end
    return
  end
  local note = ns.Notes.Set(ns.db, kind, id, arg:lower() ~= "clear" and arg or nil)
  local shipped = ns.Notes.Get(kind, id)
  ns.Log("info", note and ("note on %s: %s"):format(name, note)
    or ("your note on %s removed%s"):format(name, shipped and (" (shipped: " .. shipped .. ")") or ""))
  if ns.Viewer and ns.Viewer.Render then ns.Viewer.Render() end
  if ns.Arrow and ns.Arrow.Redraw then ns.Arrow.Redraw() end
end

commands.travel = function()
  local trip = ns.trip
  if not trip or #trip.legs == 0 then
    ns.Log("info", "no trip planned")
  else
    for i, l in ipairs(trip.legs) do
      ns.Log("info", ("%d. %s %s (%ds)"):format(i, l.mode, l.title or "", math.floor(l.secs or 0)))
    end
    if trip.walk < math.huge then
      ns.Log("info", ("%ds, walking would take %ds"):format(math.floor(trip.secs), math.floor(trip.walk)))
    else
      ns.Log("info", ("%ds, no way there on foot"):format(math.floor(trip.secs)))
    end
  end
  for _, p in ipairs(ns.travelCtx and ns.travelCtx.ports or {}) do
    local ready = (p.ready or 0) > 0 and ("ready in %d min"):format(math.ceil(p.ready / 60)) or "ready"
    ns.Log("info", ("%s: %s, cooldown %d min, used when it wins %ds%s"):format(p.title, ready, math.floor((p.cd or 0) / 60 + 0.5),
      math.floor(ns.Travel.PortCost(p) + 0.5), p.guess and " (where it lands is a guess until used once)" or ""))
  end
end

commands.debug = function()
  ns.db.settings.debug = not ns.db.settings.debug
  ns.logLevel = ns.db.settings.debug and LEVELS.debug or LEVELS.info
  ns.Log("info", "debug " .. (ns.db.settings.debug and "on" or "off"))
end

-- /lvls abandon: abandon the grey quests in your log (the viewer's trash can);
-- /lvls abandon far [minutes|off]: offer to abandon the ones further away than that
commands.abandon = function(arg)
  local what, n = (arg or ""):lower():match("^(%S*)%s*(%S*)")
  if what ~= "far" then ns.Abandon.Trash(); return end
  local s = ns.db.settings
  if n == "off" then s.farGrey = false
  elseif tonumber(n) and tonumber(n) >= 1 then s.farGrey, s.farGreyMinutes = true, math.floor(tonumber(n))
  elseif n == "" or n == "on" then s.farGrey = true end
  ns.Abandon.Reset()
  ns.Log("info", s.farGrey and ("grey quests more than %d minutes away: Lvls! offers to abandon them"):format(s.farGreyMinutes)
    or "far grey quests: not asked about")
  if s.farGrey then ns.Abandon.Check() end
end

-- /lvls share: what Lvls! gathered while you played, as a string to paste at the
-- upload page (Engine/Gather.lua, UI/Share.lua)
commands.share = function()
  local s, size = ns.GatherLog.Share()
  if not s then ns.Log("info", "nothing to share (LibDeflate missing)"); return end
  if ns.Share and ns.Share.Show(s) then return end
  ns.Log("info", ("%d characters; paste them at %s"):format(#s, ns.Gather.URL))
end

-- the tour of the viewer and the rest, every tip again (UI/Tour.lua)
commands.tour = function() ns.Tour.Start(true) end

commands.help = function()
  ns.Log("info", "/lvls [show|settings|guide [dungeon|class [name]|zone [name]|buff|off]|sync [name|follow name|off]|groupsync|asksync|classquests|train|trainsteps|fights [reset]|grind|learn|route|next|skip [quest]|unskip <quest|training|buffs|all>|abandon [far [minutes|off]]|why <quest>|zone|accept|deliver|reward|gold|equip|bind|junk|repair|quality <1-4>|weights [lvls|scale]|spec [auto|name]|talents [off|next]|gear|nearby|travel|record|note [text|clear]|status|items [lock|unlock|reset]|arrow|walk [0-4]|map|minimap|miniroute|button|objectives|low|trivial|dungeon|repeatable|growup|giver|share|tour|debug|help]")
end

local function slash(input)
  local cmd, rest = (input or ""):match("^%s*(%S*)%s*(.-)%s*$")
  cmd = cmd:lower()
  local fn = commands[cmd ~= "" and cmd or "show"] or commands.help
  fn(rest)
end
ns.Slash = slash

if CreateFrame then
  local f = CreateFrame("Frame")
  f:RegisterEvent("ADDON_LOADED")
  f:RegisterEvent("PLAYER_LOGIN")
  f:SetScript("OnEvent", function(_, event, arg1)
    if event == "ADDON_LOADED" and arg1 == ns.name then
      onAddonLoaded()
    elseif event == "PLAYER_LOGIN" then
      onLogin()
    end
  end)
  -- the nearest quests change as you walk
  local acc = 0
  f:SetScript("OnUpdate", function(_, elapsed)
    acc = acc + (elapsed or 0)
    if ns.planJob then ns.PlanStep() end -- a plan in the making: a slice per frame
    if acc >= 5 and ns.db and ns.char then acc = 0; ns.Refresh() end
  end)
  SLASH_LVLS1 = "/lvls"
  SlashCmdList.LVLS = slash
end

-- Minimap addon compartment (## AddonCompartmentFunc in Lvls.toc)
function Lvls_OnAddonCompartmentClick(_, button)
  if button == "RightButton" then commands.route() else commands.show() end
end

function Lvls_OnAddonCompartmentEnter(_, owner)
  if not GameTooltip then return end
  GameTooltip:SetOwner(owner, "ANCHOR_LEFT")
  GameTooltip:SetText(ns.displayName)
  GameTooltip:AddLine("Left-click: show / hide the step viewer", 1, 1, 1)
  GameTooltip:AddLine("Right-click: plan the route from here", 1, 1, 1)
  GameTooltip:Show()
end

function Lvls_OnAddonCompartmentLeave()
  if GameTooltip then GameTooltip:Hide() end
end

ns.OnAddonLoaded, ns.OnLogin = onAddonLoaded, onLogin
