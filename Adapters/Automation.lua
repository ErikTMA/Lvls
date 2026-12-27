-- Automation: accept and hand in quests, pick the reward, put on upgrades, sell
-- grey items and repair at a vendor. Every
-- part has its own setting; holding Shift while talking to an npc pauses it.
-- Client calls (forever 1.60.1; wow-ui-source branch forever, QuestFrame.lua,
-- GossipFrameShared.lua, GameDialogDefs.lua):
--   QUEST_DETAIL: AcceptQuest() (QuestGetAutoAccept(): AcknowledgeAutoAcceptQuest())
--   QUEST_ACCEPT_CONFIRM(name, questTitle, questID): ConfirmAcceptQuest()
--   GOSSIP_SHOW: C_GossipInfo.GetActiveQuests / GetAvailableQuests -> { questID,
--     isComplete, isTrivial, isIgnored }, SelectActiveQuest(questID) / SelectAvailableQuest(questID)
--   GOSSIP_SHOW: C_GossipInfo.GetOptions() -> { gossipOptionID, name, icon, status,
--     selectOptionWhenOnlyOption, orderIndex, overrideIconID }, SelectOption(optionID),
--     SelectOptionByIndex(orderIndex); the flight option's icon is fileID 132057
--     (interface/gossipframe/taxigossipicon.blp, wowdev community listfile)
--   QUEST_GREETING: GetNumActiveQuests, GetActiveTitle(i) -> title, isComplete,
--     SelectActiveQuest(i); GetNumAvailableQuests, GetAvailableQuestInfo(i) ->
--     isTrivial, frequency, isRepeatable, isLegendary, questID; SelectAvailableQuest(i)
--   QUEST_PROGRESS: IsQuestCompletable(), CompleteQuest()
--   QUEST_COMPLETE: GetNumQuestChoices(), GetQuestItemLink("choice", i),
--     GetQuestItemInfo("choice", i) -> name, texture, count, quality, isUsable, itemID,
--     GetQuestMoneyToGet(), GetQuestReward(choice)
--   EQUIP_BIND_CONFIRM(slot, itemLocation): EquipPendingItem(slot)
local _, ns = ...
local A = ns:NewModule("Auto")
local GA, Gear = ns.GearData, ns.Gear

local function has(t, k) return type(t) == "table" and type(t[k]) == "function" end
local function set(k) return ns.db and ns.db.settings[k] end
local function paused() return type(IsShiftKeyDown) == "function" and IsShiftKeyDown() end
local function skipped(qid) return qid and ns.cdb and ns.cdb.skip and ns.cdb.skip[qid] end

-- quests --------------------------------------------------------------------

-- Is the quest one the plan tells you to pick up now or later (an open "Accept" /
-- "Pick up" line: the leveling route, a dungeon or class guide, a catch-up)? Only
-- those are accepted automatically; anything else is yours to decide.
function A.Planned(qid)
  if not qid then return false end
  for _, st in ipairs(ns.steps or {}) do
    for _, l in ipairs(st.lines or {}) do
      if l.kind == "accept" and l.quest == qid and not l.done then return true end
    end
  end
  return false
end

function A.OnDetail()
  if not set("autoAccept") or paused() then return end
  local qid = type(GetQuestID) == "function" and GetQuestID() or nil
  if skipped(qid) or not A.Planned(qid) then return end
  -- a quest that flags you for PvP keeps its confirmation: yours to accept
  if type(QuestFlagsPVP) == "function" and QuestFlagsPVP() then return end
  if type(QuestGetAutoAccept) == "function" and QuestGetAutoAccept() then
    if type(AcknowledgeAutoAcceptQuest) == "function" then AcknowledgeAutoAcceptQuest() end
    return
  end
  AcceptQuest()
end

-- Close the game's own popup once its question is answered here. Only when it is the
-- one popup up: hiding runs StaticPopup's cleanup in our (tainted) code, which leaves
-- taint in its list of shown dialogs while others stay; with none left the client
-- rebuilds that list securely. Otherwise the popup stays (its Yes is then a no-op).
function A.HidePopup(which)
  local only
  for i = 1, 4 do
    local d = _G["StaticPopup" .. i]
    if type(d) == "table" and d.IsShown and d:IsShown() then
      if only then return false end
      only = d
    end
  end
  if not only or only.which ~= which then return false end
  only:Hide()
  return true
end

-- a group member shares an escort quest: QUEST_ACCEPT_CONFIRM(name, questTitle, questID)
function A.OnAcceptConfirm(_, _, qid)
  if not set("autoAccept") or paused() or not A.Planned(qid) then return end
  ConfirmAcceptQuest()
  A.HidePopup("QUEST_ACCEPT")
end

local function wanted(qid, trivial, ignored)
  if skipped(qid) or ignored or not A.Planned(qid) then return false end
  return not trivial or set("showTrivial")
end

function A.OnGossip()
  if paused() or not C_GossipInfo then return end
  if set("autoDeliver") and has(C_GossipInfo, "GetActiveQuests") then
    for _, q in ipairs(C_GossipInfo.GetActiveQuests() or {}) do
      if q.isComplete then C_GossipInfo.SelectActiveQuest(q.questID) return end
    end
  end
  if set("autoAccept") and has(C_GossipInfo, "GetAvailableQuests") then
    for _, q in ipairs(C_GossipInfo.GetAvailableQuests() or {}) do
      if wanted(q.questID, q.isTrivial, q.isIgnored) then C_GossipInfo.SelectAvailableQuest(q.questID) return end
    end
  end
  A.SkipFlightGossip()
end

-- A flight master that only offers the flight: open the flight map straight away.
-- Any quest or other option keeps the gossip, so does one the game skips itself.
A.TAXI_ICON = 132057
function A.SkipFlightGossip()
  if not set("skipFlightGossip") or not has(C_GossipInfo, "GetOptions") then return end
  if has(C_GossipInfo, "GetActiveQuests") and #(C_GossipInfo.GetActiveQuests() or {}) > 0 then return end
  if has(C_GossipInfo, "GetAvailableQuests") and #(C_GossipInfo.GetAvailableQuests() or {}) > 0 then return end
  local opts = C_GossipInfo.GetOptions() or {}
  local o = opts[1]
  if #opts ~= 1 or o.selectOptionWhenOnlyOption then return end
  if (o.overrideIconID or o.icon) ~= A.TAXI_ICON then return end
  if o.status and o.status ~= 0 then return end -- 0: Enum.GossipOptionStatus.Available
  if o.gossipOptionID and has(C_GossipInfo, "SelectOption") then
    C_GossipInfo.SelectOption(o.gossipOptionID)
  elseif o.orderIndex and has(C_GossipInfo, "SelectOptionByIndex") then
    C_GossipInfo.SelectOptionByIndex(o.orderIndex)
  end
end

function A.OnGreeting()
  if paused() then return end
  if set("autoDeliver") then
    for i = 1, GetNumActiveQuests() or 0 do
      local _, complete = GetActiveTitle(i)
      if complete then SelectActiveQuest(i) return end
    end
  end
  if set("autoAccept") then
    for i = 1, GetNumAvailableQuests() or 0 do
      local trivial, _, _, _, qid = GetAvailableQuestInfo(i)
      if wanted(qid, trivial, false) then SelectAvailableQuest(i) return end
    end
  end
end

function A.OnProgress()
  if set("autoDeliver") and not paused() and IsQuestCompletable() then CompleteQuest() end
end

local function money(c)
  c = math.floor(c or 0)
  local g, s = math.floor(c / 10000), math.floor(c / 100) % 100
  if g > 0 then return ("%dg %ds"):format(g, s) end
  if s > 0 then return ("%ds %dc"):format(s, c % 100) end
  return c .. "c"
end

-- The reward choices as Gear.ChooseReward wants them; nil while an item is not
-- loaded yet.
function A.RewardChoices(n)
  local score = GA.Scorer()
  local equipped = GA.Equipped(score)
  local out = {}
  for i = 1, n do
    local link = GetQuestItemLink("choice", i)
    local _, _, count, _, isUsable = GetQuestItemInfo("choice", i)
    local info = GA.Info(link)
    if not info then return nil end
    local delta = GA.Delta(info.link, score, equipped)
    out[i] = { link = info.link, usable = isUsable ~= false and GA.Usable(info), delta = delta,
      sell = (info.sell or 0) * math.max(1, count or 1) }
  end
  return out
end

A.RETRIES = 10
function A.OnComplete(try)
  if not set("autoDeliver") or paused() then return end
  if type(GetQuestMoneyToGet) == "function" and (GetQuestMoneyToGet() or 0) > 0 then return end
  local n = GetNumQuestChoices() or 0
  if n <= 1 then GetQuestReward(n) return end
  if not set("autoReward") and not set("rewardGold") then return end
  local choices = A.RewardChoices(n)
  if not choices then
    try = (try or 0) + 1
    if try <= A.RETRIES and C_Timer then C_Timer.After(0.2, function() A.OnComplete(try) end) end
    return
  end
  local i, why = Gear.ChooseReward(choices, { upgrades = set("autoReward"), gold = set("rewardGold") })
  if not i then
    ns.Log("info", "no reward is an upgrade: choose one yourself")
    return
  end
  local c = choices[i]
  ns.Log("info", why == "upgrade" and ("took %s, an upgrade"):format(c.link)
    or ("took %s (sells for %s): no usable upgrade among the rewards"):format(c.link, money(c.sell)))
  GetQuestReward(i)
end

-- equipping ------------------------------------------------------------------

A.seen = {}        -- bag item GUIDs already judged
A.pending = nil    -- { link, at } an equip we started that may ask to bind
A.waitCombat = false

function A.Baseline()
  A.seen = {}
  for _, it in ipairs(GA.BagItems()) do A.seen[it.guid] = true end
end

-- Judge new bag items once each; put on the first upgrade allowed. Items you
-- cannot use yet (level) stay unjudged until you can.
function A.ScanBags()
  if not set("autoEquip") then return end
  if type(InCombatLockdown) == "function" and InCombatLockdown() then A.waitCombat = true return end
  A.waitCombat = false
  local score = GA.Scorer()
  local equipped
  for _, it in ipairs(GA.BagItems()) do
    if not A.seen[it.guid] then
      local info = GA.Info(it.link)
      if info then
        if not Gear.SLOTS[info.equipLoc] then
          A.seen[it.guid] = true
        elseif (info.minLevel or 0) > (UnitLevel("player") or 1) then
          -- later
        elseif not GA.Usable(info) or GA.LighterArmor(info) then
          A.seen[it.guid] = true
        else
          equipped = equipped or GA.Equipped(score)
          local delta, slot = GA.Delta(it.link, score, equipped)
          if delta ~= nil then
            A.seen[it.guid] = true
            if delta > 0 then
              local binds = info.bindType == 2 and not it.bound
              local ok, why = Gear.MayEquip({ quality = info.quality, bindsOnEquip = binds },
                { equip = true, bind = set("autoEquipBind"), maxQuality = set("equipMaxQuality") })
              if ok then
                if binds then A.pending = { link = it.link, at = GetTime() } end
                GA.Equip(it.link, slot)
                ns.Log("info", ("equipped %s, an upgrade"):format(it.link))
                return
              elseif why == "binds" or why == "quality" then
                ns.Log("info", ("%s is an upgrade but binds when equipped: put it on yourself"):format(it.link))
              end
            end
          end
        end
      end
    end
  end
end

function A.OnBindConfirm(slot)
  local p = A.pending
  A.pending = nil
  if not p or not set("autoEquipBind") or GetTime() - p.at > 5 then return end
  EquipPendingItem(slot)
  A.HidePopup("EQUIP_BIND")
end

-- at a vendor ----------------------------------------------------------------
-- MERCHANT_SHOW / MERCHANT_CLOSED (MerchantFrameDocumentation). With the window
-- open, C_Container.UseContainerItem(bag, slot) sells; GetContainerItemInfo ->
-- { quality, hasNoValue, isLocked, stackCount, hyperlink }. Repairs (Vanilla
-- MerchantFrame.xml): CanMerchantRepair(), GetRepairAllCost() -> cost, canRepair,
-- RepairAllItems() (own money), GetMoney().

A.atMerchant = false
A.repairWait = false -- not enough money yet: try again when the sales come in (PLAYER_MONEY)
A.SELL_GAP = 0.15    -- seconds between sales: the server drops a burst

-- The grey (poor) items in your bags that sell for something.
function A.Junk()
  local out = {}
  if not (has(C_Container, "GetContainerNumSlots") and has(C_Container, "GetContainerItemInfo")) then return out end
  for bag = 0, (NUM_BAG_SLOTS or 4) do
    for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
      local it = C_Container.GetContainerItemInfo(bag, slot)
      if type(it) == "table" and it.quality == 0 and not it.hasNoValue and not it.isLocked and it.hyperlink then
        local info = GA.Info(it.hyperlink)
        out[#out + 1] = { bag = bag, slot = slot, link = it.hyperlink,
          value = (info and info.sell or 0) * math.max(1, it.stackCount or 1) }
      end
    end
  end
  return out
end

function A.Repair()
  A.repairWait = false
  if not set("autoRepair") or not A.atMerchant then return end
  if type(CanMerchantRepair) ~= "function" or not CanMerchantRepair() or type(GetRepairAllCost) ~= "function" then return end
  local cost, can = GetRepairAllCost()
  if not can or (cost or 0) <= 0 then return end
  if type(GetMoney) == "function" and (GetMoney() or 0) < cost then
    if not A.repairShort then ns.Log("info", ("repairs cost %s, more than you have"):format(money(cost))) end
    A.repairShort, A.repairWait = true, true
    return
  end
  RepairAllItems()
  A.repairShort = nil
  ns.Log("info", ("repaired everything for %s"):format(money(cost)))
end

function A.SellNext(junk, i, sold, total)
  if not A.atMerchant then return end
  local j = junk[i]
  if not j then
    if sold > 0 then
      ns.Log("info", ("sold %d grey item%s for %s"):format(sold, sold == 1 and "" or "s", money(total)))
    end
    A.Repair()
    return
  end
  -- still in that slot (you may have moved or sold it yourself meanwhile)
  if C_Container.GetContainerItemLink(j.bag, j.slot) == j.link then
    C_Container.UseContainerItem(j.bag, j.slot)
    sold, total = sold + 1, total + j.value
  end
  if C_Timer and C_Timer.After then
    C_Timer.After(A.SELL_GAP, function() A.SellNext(junk, i + 1, sold, total) end)
  else
    A.SellNext(junk, i + 1, sold, total)
  end
end

function A.OnMerchant()
  A.atMerchant, A.repairShort = true, nil
  if paused() then return end
  local junk = set("autoSellJunk") and has(C_Container, "UseContainerItem") and A.Junk() or {}
  A.SellNext(junk, 1, 0, 0)
end

function A.OnMerchantClosed() A.atMerchant, A.repairWait = false, false end

-- talking to an npc ----------------------------------------------------------

-- The npc or object whose dialog is open (or `unit`: "target"): "n" | "o", id; nil
-- otherwise (an item, a player sharing a quest).
-- UnitGUID("npc"): "Creature-0-server-instance-zone-id-spawn".
local KINDS = { Creature = "n", Vehicle = "n", GameObject = "o" }
function A.Npc(unit)
  if type(UnitGUID) ~= "function" then return nil end
  local ok, guid = pcall(UnitGUID, unit or "npc")
  guid = ok and ns.Util.plain(guid) or nil
  if type(guid) ~= "string" then return nil end
  local what, id = guid:match("^(%a+)%-%d+%-%d+%-%d+%-%d+%-(%d+)")
  if not KINDS[what] then return nil end
  return KINDS[what], tonumber(id)
end

-- What the npc's quest list offers, { [questId] = true }; nil when it is not a list
-- (a single quest's dialog) or an id is not known.
local function offers(event)
  local out = {}
  if event == "GOSSIP_SHOW" then
    if not (C_GossipInfo and has(C_GossipInfo, "GetAvailableQuests")) then return nil end
    for _, q in ipairs(C_GossipInfo.GetAvailableQuests() or {}) do
      if not q.questID then return nil end
      out[q.questID] = true
    end
    return out
  elseif event == "QUEST_GREETING" then
    if type(GetNumAvailableQuests) ~= "function" or type(GetAvailableQuestInfo) ~= "function" then return nil end
    for i = 1, GetNumAvailableQuests() or 0 do
      local qid = select(5, GetAvailableQuestInfo(i))
      if not qid then return nil end
      out[qid] = true
    end
    return out
  end
  return nil
end

-- Tell the plan who you talk to (Core/Init ns.TalkedTo): a quest the step has you
-- pick up there that the npc does not offer, or that you walk off without, is missed.
local TALK = { GOSSIP_SHOW = true, QUEST_GREETING = true, QUEST_DETAIL = true, QUEST_PROGRESS = true,
  QUEST_COMPLETE = true }
-- A quest whose own dialog was just open is offered: once accepted, the npc's list can
-- come back without it before the quest log has it. (Declined, it is missed when you
-- walk off.)
A.SHOWN_SECS = 10
A.shown = {} -- [questId] = when its dialog was last open
function A.Talked(event)
  if not TALK[event] or not ns.TalkedTo then return end
  local kind, id = A.Npc()
  if not kind then return end
  if event == "QUEST_DETAIL" and type(GetQuestID) == "function" then
    local qid = GetQuestID()
    if qid then A.shown[qid] = GetTime() end
  end
  local offered = offers(event)
  if offered then
    for qid, at in pairs(A.shown) do
      if GetTime() - at <= A.SHOWN_SECS then offered[qid] = true else A.shown[qid] = nil end
    end
  end
  ns.TalkedTo(kind, id, offered)
end

local HANDLERS = {
  QUEST_DETAIL = function() A.OnDetail() end,
  QUEST_ACCEPT_CONFIRM = function(...) A.OnAcceptConfirm(...) end,
  GOSSIP_SHOW = function() A.OnGossip() end,
  QUEST_GREETING = function() A.OnGreeting() end,
  QUEST_PROGRESS = function() A.OnProgress() end,
  QUEST_COMPLETE = function() A.OnComplete() end,
  EQUIP_BIND_CONFIRM = function(slot) A.OnBindConfirm(slot) end,
  BAG_UPDATE_DELAYED = function() A.ScanBags() end,
  PLAYER_LEVEL_UP = function() A.ScanBags() end,
  PLAYER_REGEN_ENABLED = function() if A.waitCombat then A.ScanBags() end end,
  PLAYER_LOGIN = function() A.Baseline() end,
  MERCHANT_SHOW = function() A.OnMerchant() end,
  MERCHANT_CLOSED = function() A.OnMerchantClosed() end,
  PLAYER_MONEY = function() if A.repairWait then A.Repair() end end,
}

if CreateFrame then
  local f = CreateFrame("Frame")
  for e in pairs(HANDLERS) do f:RegisterEvent(e) end
  f:SetScript("OnEvent", function(_, event, ...)
    local seen, why = pcall(A.Talked, event)
    if not seen then ns.Log("debug", event .. ": " .. tostring(why)) end
    local ok, err = pcall(HANDLERS[event], ...)
    if not ok then ns.Log("error", event .. ": " .. tostring(err)) end
  end)
end
