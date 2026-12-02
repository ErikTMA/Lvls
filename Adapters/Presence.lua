-- Feeds Engine/Presence from the game: which npcs stand around you.
--
-- Client calls (forever 1.60.1; wow-ui-source branch forever, NamePlateDocumentation,
-- NamePlateManagerDocumentation, Blizzard_NamePlateConstants, Bindings_Mists.xml):
--   C_NamePlate.GetNamePlates() -> frames, each frame.namePlateUnitToken ("nameplate1")
--   NAME_PLATE_UNIT_ADDED(unitToken)
--   UnitGUID(unit): "Creature-0-server-instance-zone-npcId-spawn"; secret where unit
--     identity is restricted (ns.Util.plain makes that nil: then nothing is decided)
--   CVars nameplateShowFriendlyNpcs (friendly npcs get a nameplate) and nameplateShowAll
--     (nameplates out of combat too): switched on near the step's npc, while you are
--     out of combat, and put back as they were once you walk on
-- Off with the detectGiver setting.
local _, ns = ...
local PA = ns:NewModule("PresenceLog")
local P = ns.Presence

PA.TICK = 1
PA.CVARS = { "nameplateShowFriendlyNpcs", "nameplateShowAll" }

local function getCVar(k)
  if C_CVar and type(C_CVar.GetCVar) == "function" then return C_CVar.GetCVar(k) end
  if type(GetCVar) == "function" then return GetCVar(k) end
end

local function setCVar(k, v)
  local fn = C_CVar and C_CVar.SetCVar or SetCVar
  if type(fn) == "function" then pcall(fn, k, v) end
end

local function on() return ns.db and ns.db.settings.detectGiver end

-- npc id of a unit; nil for players, objects, or a GUID the addon may not read.
-- secret: true when the GUID was secret.
local function npcOf(unit)
  if type(UnitGUID) ~= "function" then return nil end
  local ok, raw = pcall(UnitGUID, unit)
  if not ok or raw == nil then return nil end
  local guid = ns.Util.plain(raw)
  if type(guid) ~= "string" then return nil, true end
  local what, id = guid:match("^(%a+)%-%d+%-%d+%-%d+%-%d+%-(%d+)")
  if what == "Creature" or what == "Vehicle" then return tonumber(id) end
end

-- the npcs with a nameplate now, and whether any GUID was secret
function PA.Plates()
  local seen, secret = {}, false
  if not (C_NamePlate and type(C_NamePlate.GetNamePlates) == "function") then return seen, true end
  for _, f in ipairs(C_NamePlate.GetNamePlates() or {}) do
    local unit = f.namePlateUnitToken or (f.UnitFrame and f.UnitFrame.unit)
    if unit then
      local id, sec = npcOf(unit)
      if id then seen[id] = true end
      secret = secret or sec or false
    end
  end
  return seen, secret
end

-- Friendly npc nameplates: on while `want`, else as they were before. What they were
-- is kept in LvlsDB (plateCVars) so a reload or logout near the npc still puts them back.
function PA.Show(want)
  PA.saved = PA.saved or (ns.db and ns.db.plateCVars)
  if want and not PA.saved then
    if type(InCombatLockdown) == "function" and InCombatLockdown() then return end
    PA.saved = {}
    for _, k in ipairs(PA.CVARS) do
      PA.saved[k] = getCVar(k)
      if PA.saved[k] ~= "1" then setCVar(k, "1") end
    end
    if ns.db then ns.db.plateCVars = PA.saved end
  elseif not want and PA.saved then
    if type(InCombatLockdown) == "function" and InCombatLockdown() then return end
    for k, v in pairs(PA.saved) do
      if v ~= nil and getCVar(k) ~= v then setCVar(k, v) end
    end
    PA.saved = nil
    if ns.db then ns.db.plateCVars = nil end
  end
end

local function plates()
  for _, k in ipairs(PA.CVARS) do if getCVar(k) ~= "1" then return false end end
  return true
end

PA.state = {}
PA.recent = {} -- [npcId] = true: target / mouseover / a nameplate since the last tick

function PA.Note(unit)
  local id = npcOf(unit)
  if id then
    PA.recent[id] = true
    if ns.GiverBack then ns.GiverBack(id) end
  end
end

function PA.Tick()
  local ds = ns.ActiveDataset and ns.ActiveDataset()
  local st = ns.stepIndex and ns.steps and ns.steps[ns.stepIndex]
  if not on() or not ds then PA.Show(false); return end
  local pos = ns.Game.Position()
  local geo = ns.Game.geo
  PA.Show(P.Looking(ds, geo, st, pos))
  local seen, secret = PA.Plates()
  for _, u in ipairs({ "target", "mouseover" }) do
    local id = npcOf(u)
    if id then seen[id] = true end
  end
  for id in pairs(PA.recent) do seen[id] = true end
  PA.recent = {}
  for id in pairs(seen) do if ns.GiverBack then ns.GiverBack(id) end end
  local gone = P.Watch(PA.state, ds, geo, st, { pos = pos, now = GetTime(), seen = seen,
    plates = plates() and not secret })
  if gone and ns.GiverGone then ns.GiverGone(st, gone) end
end

if CreateFrame then
  local f = CreateFrame("Frame")
  f:RegisterEvent("NAME_PLATE_UNIT_ADDED")
  f:RegisterEvent("PLAYER_TARGET_CHANGED")
  f:RegisterEvent("UPDATE_MOUSEOVER_UNIT")
  f:SetScript("OnEvent", function(_, event, unit)
    if not on() then return end
    local u = event == "PLAYER_TARGET_CHANGED" and "target" or event == "UPDATE_MOUSEOVER_UNIT" and "mouseover" or unit
    local ok, err = pcall(PA.Note, u)
    if not ok then ns.Log("debug", event .. ": " .. tostring(err)) end
  end)
  local acc = 0
  f:SetScript("OnUpdate", function(_, elapsed)
    acc = acc + (elapsed or 0)
    if acc < PA.TICK or not ns.db or not ns.steps then return end
    acc = 0
    local ok, err = pcall(PA.Tick)
    if not ok then ns.Log("debug", "presence: " .. tostring(err)) end
  end)
end
