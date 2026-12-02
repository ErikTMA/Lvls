-- The Lvls! pages in the game's Settings (Options -> AddOns -> Lvls!, with a
-- subpage per topic under it), and the matching /lvls commands. Values live in LvlsDB.settings (account) and
-- LvlsCharDB.spec (this character's spec override) and LvlsCharDB.pawnScale (its weights).
-- API (wow-ui-source branch forever, Blizzard_Settings_Shared):
--   Settings.RegisterVerticalLayoutCategory(name) -> category, layout
--   Settings.RegisterVerticalLayoutSubcategory(parent, name) -> category, layout
--   Settings.RegisterProxySetting(category, variable, varType, name, default, get, set)
--   Settings.CreateCheckbox(category, setting, tooltip)
--   Settings.CreateDropdown(category, setting, optionsFn, tooltip), optionsFn ->
--     Settings.CreateControlTextContainer():Add(value, label) ... :GetData()
--   Settings.CreateSlider(category, setting, options, tooltip), options =
--     Settings.CreateSliderOptions(min, max, step) with
--     :SetLabelFormatter(MinimalSliderWithSteppersMixin.Label.Right, fn)
--   CreateSettingsListSectionHeaderInitializer(name), layout:AddInitializer(init)
--   Settings.RegisterAddOnCategory(category), Settings.OpenToCategory(category:GetID())
local _, ns = ...
local S = ns:NewModule("Settings")

S.QUALITIES = { { 1, "Common (white)" }, { 2, "Uncommon (green)" }, { 3, "Rare (blue)" }, { 4, "Epic (purple)" } }
S.HELP = { [0] = "Straight line", "Only big detours", "Around walls", "Small detours too", "Every turn" }
function S.HelpLabel(v) return S.HELP[v] or tostring(v) end
function S.MinutesLabel(v) return ("%d min"):format(v) end

-- Everything on the pages, in order. { page = name } starts a subpage under Lvls!
-- (items before the first one are on Lvls! itself); { header = name } a section.
-- key: LvlsDB.settings key; refresh: re-plan.
S.ITEMS = {
  { header = "Route" },
  { guide = true, name = "Guide", tip = "A dungeon: every quest for it and the chains leading to them, ending at its entrance. A class quest chain: its quests in reach. Also in the viewer's Guides menu and /lvls guide." },
  { key = "trainSteps", name = "Train in the route", tip = "When spells, forms or new ranks wait at your class trainer, the route goes there: on the way when you pass one, a trip of its own once enough waits. Lvls! learns what your trainer teaches the first time you open its window.", refresh = true },
  { key = "classQuests", name = "Class quests in the route", tip = "The leveling route takes your class quests (spells, forms, pets, weapons) as they become possible, in their order, marked with your class. The Guides menu does a whole chain at once.", refresh = true },
  { key = "zoneFirst", name = "Finish the zone first", tip = "Zone by zone: everything left in this zone (quests to pick up, work, hand-ins) comes first. Then the next zone is chosen by everything there, deliveries in your log included, so they are made when the route goes there anyway. Off: the route goes wherever the next quest is worth the most.", refresh = true },
  { page = "Quests" },
  { header = "At the npc" },
  { key = "autoAccept", name = "Accept the quests the guide picks", tip = "Accept a quest when an npc offers it and the plan (route, guide, catch-up) tells you to pick it up. Other quests are left to you. Hold Shift to pause." },
  { key = "autoDeliver", name = "Hand in quests", tip = "Hand in finished quests when you talk to the npc." },
  { key = "detectGiver", name = "Notice an npc that is not there", tip = "At an npc the route sends you to for quests, Lvls! looks at the npcs around you (it shows friendly npc nameplates while you stand close, then puts them back). When the npc does not show up (another phase, the wrong zone, an event), its quests are left out and the route goes on. When it turns up later, they come back. /lvls giver" },
  { key = "skipFlightGossip", name = "Skip a flight master's talk", tip = "When a flight master has nothing for you but the flight, open the flight map at once. Quests or other options keep the talk. Hold Shift to pause. /lvls flight" },
  { key = "autoReward", name = "Choose the best reward", tip = "Take the reward that is the biggest upgrade you can use, judged for your class and spec." },
  { key = "rewardGold", name = "Otherwise the most gold", tip = "When no reward is a usable upgrade, take the one that sells for most." },
  { header = "Grey quests" },
  { key = "farGrey", name = "Offer to abandon far grey quests", grey = true, tip = "When grey quests in your log (no experience left in them) are further away than the time below, ask whether to abandon them. One you are close to is left alone; ones you keep are not asked about again until you log in. The trash can next to the viewer's gear abandons every grey quest. /lvls abandon" },
  { key = "farGreyMinutes", name = "Further than", grey = true, slider = { 1, 30, 1 }, label = S.MinutesLabel, tip = "Travel time to where you would go next for the quest: its hand-in when it is finished, else its objectives. Flights, boats and your hearthstone count." },
  { page = "Gear" },
  { key = "autoEquip", name = "Put on upgrades (out of combat)", tip = "Equip new items in your bags that are upgrades for your spec." },
  { key = "autoEquipBind", name = "Also items that bind when equipped", tip = "Equip upgrades that bind when you put them on, up to the quality below. Better ones stay in your bags to sell or decide." },
  { key = "equipMaxQuality", name = "Highest quality to bind", choices = S.QUALITIES, number = true },
  { weights = true, name = "Stat weights", tip = "Which weights judge gear: Lvls' own for your spec (below), or one of your Pawn scales. /lvls weights" },
  { spec = true, name = "Spec", tip = "Detected: the spec picked for your talent build, else the talent tree with most points; below level 10 the class's leveling weights." },
  { header = "At a vendor" },
  { key = "autoSellJunk", name = "Sell grey items", tip = "When you open a vendor, sell the grey (poor quality) items in your bags. Hold Shift to pause. You can buy them back from the vendor's Buyback tab. /lvls junk" },
  { key = "autoRepair", name = "Repair", tip = "When you open a vendor who repairs, repair everything with your own money (after the grey items are sold). Hold Shift to pause. /lvls repair" },
  { page = "Talents" },
  { button = "Spec and build...", name = "Talents from a build", click = function() ns.TalentsUI.Pick() end,
    tip = "Pick your spec and a talent build: as you level, Lvls! marks its next points in your talent window (N) for you to click, in its order. Make your own builds there: click the talents in the order you want them. Turn off: Lvls! leaves your talents alone. When your talents are reset, it asks again. /lvls talents" },
  { page = "Arrow" },
  { key = "arrow", name = "Arrow" },
  { key = "groundHelp", name = "Turn-by-turn: outdoors", travel = true, slider = { 0, 4, 1 }, label = S.HelpLabel, tip = "Out in the world: how much the arrow leads you turn by turn on foot, with the way drawn on the world map and the minimap. Straight line: it always points at the goal. Only big detours: walled cities and long caves. Around walls: also mountain paths and buildings. Small detours too: also round smaller things in the way. Every turn: it follows the whole way. Worked out from the game's own map data. /lvls walk 0-4" },
  { key = "groundHelpIndoors", name = "Turn-by-turn: buildings and caves", travel = true, slider = { 0, 4, 1 }, label = S.HelpLabel, tip = "The same inside buildings and caves (where you cannot mount). It switches as you go in and out. /lvls walk in 0-4" },
  { key = "nativeArrow", name = "Also the game's waypoint marker", travel = true, tip = "Also set the game's own map waypoint: its marker shows in the world with the distance. It stays on the goal, also while the arrow leads the way on foot." },
  { page = "Map and minimap" },
  { header = "World map" },
  { key = "worldMap", name = "Quest pins on the world map" },
  { key = "mapRoute", name = "Route on the world map", tip = "The next steps as numbered waypoints joined by a line, starting where you stand; at a flight master, the flight point to fly to is ringed and its route drawn. /lvls mapline" },
  { key = "objectives", name = "Objective areas" },
  { header = "Minimap" },
  { key = "minimap", name = "Quest pins on the minimap", tip = "Givers, turn-ins and objective areas of the quests the guide's steps ahead name. /lvls minimap" },
  { key = "minimapRoute", name = "Route on the minimap", tip = "The next steps as numbered waypoints on the minimap, joined by a dotted line from where you stand; on foot around walls it follows the way the arrow leads. Hover a waypoint for its steps. /lvls miniroute" },
  { key = "minimapButton", name = "Minimap button", tip = "Left-click: settings. Right-click: hide or show the guide (the step viewer, the arrow and the route lines). Drag it round the minimap. /lvls button" },
  { header = "Which quests get pins" },
  { key = "showLow", name = "Show quests you are too low for" },
  { key = "showTrivial", name = "Show grey quests" },
  { key = "showDungeon", name = "Show dungeon quests" },
  { key = "showRepeatable", name = "Show repeatable quests" },
  { page = "Viewer and buttons" },
  { key = "viewerGrowUp", name = "Step viewer grows upwards", viewer = true, tip = "The step viewer keeps its bottom edge where you put it and grows upwards as a step gets more lines. Off: it keeps its top edge and grows downwards. /lvls growup" },
  { key = "itemBar", name = "Buttons for quest items", tip = "A movable row of buttons for the items to use now: items that start a quest, and the items quests give you to use on someone or somewhere. Key bindings: Key Bindings -> AddOns -> Lvls!. Drag a button to move them." },
  { key = "lockItemBar", name = "Lock the item buttons", tip = "They cannot be dragged. /lvls items reset puts them back in their place." },
  { page = "Fights and group" },
  { header = "Learning" },
  { key = "learnFights", name = "Learn from my fights", tip = "Record how long fights take, how much health they cost and the rest after them (solo only). Lvls! plans quests you can handle from it. /lvls fights shows what it learned." },
  { key = "suggestGrind", name = "Suggest grinding a level", tip = "When the only quests left close by are ones your fights say are too hard, kill easy mobs nearby until the next level instead of leaving." },
  { key = "gather", name = "Gather what I see, to share", tip = "Keep where you meet npcs and objects, who starts and ends quests, what counts for objectives and the quests you skip. It stays in your SavedVariables until you share it: /lvls share gives a string to paste at the upload page, and the guide gets better for everyone." },
  { header = "Group" },
  { key = "groupSync", name = "Share quest progress with my group", tip = "Group members who run Lvls! exchange which quests they have done, to catch up with each other." },
  { key = "askSync", name = "Ask to catch up / to help", tip = "When a member has done quests you have not, ask whether to catch up; when one wants to catch up with you, ask whether to follow their route." },
}

function S.Get(key) return ns.db.settings[key] end
function S.Set(key, value)
  ns.db.settings[key] = value
  if ns.Invalidate then ns.Invalidate() end
  for _, it in ipairs(S.ITEMS) do
    if it.key == key and it.refresh and ns.Refresh then ns.Refresh(true) return end
    if it.key == key and it.travel and ns.RefreshTravel then
      if ns.Ground then ns.Ground.Clear() end -- the way is decided again
      ns.RefreshTravel()
    end
    if it.key == key and it.viewer and ns.Viewer and ns.Viewer.Anchor then ns.Viewer.Anchor() end
    if it.key == key and it.grey and ns.Abandon then ns.Abandon.Reset() end
  end
  if ns.Refresh and ns.char then ns.Refresh() end
end

-- this character's weights: Lvls' own (""), then Pawn's scales; a picked scale
-- Pawn no longer has stays listed so the dropdown shows it
function S.WeightChoices()
  local out = { { "", "Lvls' own weights" } }
  local pick, seen = ns.cdb and ns.cdb.pawnScale, false
  for _, o in ipairs(ns.GearData.PawnScales()) do
    out[#out + 1] = { o[1], "Pawn: " .. o[2] }
    if o[1] == pick then seen = true end
  end
  if type(pick) == "string" and pick ~= "" and not seen then out[#out + 1] = { pick, "Pawn: " .. pick .. " (not in Pawn)" } end
  return out
end

-- this character's spec choices: 0 = detect, then the class's trees
function S.SpecChoices()
  local token = ns.GearData.Class()
  local out = { { 0, "Detect from talents" } }
  for i, sp in ipairs(ns.Gear.SPECS[token] or {}) do out[#out + 1] = { i, sp.name } end
  return out
end

function S.Register()
  if S.category or not (Settings and Settings.RegisterVerticalLayoutCategory) then return end
  local main, mainLayout = Settings.RegisterVerticalLayoutCategory("Lvls!")
  local category, layout = main, mainLayout
  local Var = Settings.VarType or {}
  local function header(name)
    if layout and CreateSettingsListSectionHeaderInitializer then
      layout:AddInitializer(CreateSettingsListSectionHeaderInitializer(name))
    end
  end
  S.pages = {}
  for _, it in ipairs(S.ITEMS) do
    if it.page then
      if Settings.RegisterVerticalLayoutSubcategory then
        category, layout = Settings.RegisterVerticalLayoutSubcategory(main, it.page)
        S.pages[it.page] = category
      else
        -- no subpages on this client: everything on one page, a section per page
        header(it.page)
      end
    elseif it.header then
      header(it.header)
    elseif it.button then
      if layout and CreateSettingsButtonInitializer then
        layout:AddInitializer(CreateSettingsButtonInitializer(it.name, it.button, it.click, it.tip, true))
      end
    else
      local get, setv, default, kind, choices
      if it.guide then
        -- one number: a dungeon's area, a class quest chain's id negated, 0 none
        get = function()
          if not ns.cdb then return 0 end
          return ns.cdb.guide or (ns.cdb.classGuide and -ns.cdb.classGuide) or 0
        end
        setv = function(v)
          if v and v < 0 then ns.SetClassGuide(-v) else ns.SetGuide(v ~= 0 and v or nil) end
        end
        default, kind = 0, Var.Number
        choices = function()
          local out = { { 0, "None: the leveling route" } }
          for _, it2 in ipairs(ns.Viewer.GuideItems()) do out[#out + 1] = { it2.area, it2.text } end
          for _, it2 in ipairs(ns.Viewer.ClassItems()) do
            if it2.ready then out[#out + 1] = { -it2.chain, "Class: " .. it2.text } end
          end
          return out
        end
      elseif it.weights then
        get = function() return ns.cdb and ns.cdb.pawnScale or "" end
        setv = function(v) if ns.cdb then ns.cdb.pawnScale = v end; if ns.Refresh and ns.char then ns.Refresh() end end
        default, kind, choices = "", Var.String, S.WeightChoices
      elseif it.spec then
        get = function() return ns.cdb and ns.cdb.spec or 0 end
        setv = function(v) if ns.cdb then ns.cdb.spec = v end end
        default, kind, choices = 0, Var.Number, S.SpecChoices
      else
        get = function() return S.Get(it.key) end
        setv = function(v) S.Set(it.key, v) end
        default = ns.DEFAULT_SETTINGS[it.key]
        if it.slider then
          kind = Var.Number
        elseif it.choices then
          kind = it.number and Var.Number or Var.String
          choices = function() return it.choices end
        else
          kind = Var.Boolean
        end
      end
      local setting = Settings.RegisterProxySetting(category, "LVLS_" .. (it.key or (it.guide and "guide") or (it.weights and "weights") or "spec"):upper(), kind,
        it.name, default, get, setv)
      if it.slider and Settings.CreateSlider and Settings.CreateSliderOptions then
        local o = Settings.CreateSliderOptions(it.slider[1], it.slider[2], it.slider[3])
        if o.SetLabelFormatter and MinimalSliderWithSteppersMixin and MinimalSliderWithSteppersMixin.Label then
          o:SetLabelFormatter(MinimalSliderWithSteppersMixin.Label.Right, function(v) return it.label(math.floor(v + 0.5)) end)
        end
        Settings.CreateSlider(category, setting, o, it.tip)
      elseif it.slider then
        -- no slider on this client: the same steps as a dropdown
        Settings.CreateDropdown(category, setting, function()
          local c = Settings.CreateControlTextContainer()
          for v = it.slider[1], it.slider[2], it.slider[3] do c:Add(v, it.label(v)) end
          return c:GetData()
        end, it.tip)
      elseif choices then
        Settings.CreateDropdown(category, setting, function()
          local c = Settings.CreateControlTextContainer()
          for _, o in ipairs(choices()) do c:Add(o[1], o[2]) end
          return c:GetData()
        end, it.tip)
      else
        Settings.CreateCheckbox(category, setting, it.tip)
      end
    end
  end
  Settings.RegisterAddOnCategory(main)
  S.category = main
end

-- The game will not let an addon open the settings panel in combat (ADDON_ACTION_BLOCKED
-- on OpenSettingsPanel), so in combat it opens when the fight is over.
function S.Open()
  if not (S.category and Settings and Settings.OpenToCategory) then return false end
  if type(InCombatLockdown) == "function" and InCombatLockdown() then
    if not S.afterCombat then ns.Log("info", "the settings page opens when combat ends") end
    S.afterCombat = true
    return true
  end
  S.afterCombat = nil
  Settings.OpenToCategory(S.category:GetID())
  return true
end

local combatFrame = CreateFrame and CreateFrame("Frame")
if combatFrame then
  combatFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
  combatFrame:SetScript("OnEvent", function() if S.afterCombat then S.Open() end end)
end

ns.Events.On("LVLS_LOADED", function() S.Register() end)
