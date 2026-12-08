-- The step viewer: a dark panel with the current step, one line per goal (icon,
-- check box, text, progress), the objectives you can do at the same time, a preview
-- of the next step and the experience bar. Prev / next browse the plan; clicking a
-- line points the arrow at it, right-clicking skips its quest (hover: a tooltip
-- says so, and that WoW Forever's quests may still lack prerequisites). The gear opens the
-- settings page; the tree opens the talent picker (UI/Talents), and when Lvls! wants
-- a build chosen (points to spend, none chosen) a small hint says so under it.
local _, ns = ...
local V = ns:NewModule("Viewer")

V.WIDTH = 330
V.LINE = 18
V.MAX_LINES = 12
V.COLORS = {
  bg = { 0.067, 0.067, 0.067, 0.92 },     -- panel
  step = { 0.125, 0.125, 0.125, 0.95 },   -- step box
  bar = { 0.23, 0.23, 0.23, 1 },          -- title / progress bar background
  accent = { 1, 0.48, 0.1, 1 },           -- orange
  text = { 0.92, 0.92, 0.92 }, done = { 0.45, 0.45, 0.45 }, also = { 0.7, 0.75, 0.85 },
  title = { 1, 0.82, 0.25 }, travel = { 1, 0.6, 0.3 }, note = { 0.55, 0.85, 1 },
}
local ICONS = "Interface\\AddOns\\Lvls\\Media\\Icons"
local ICON_SLOT = { checkoff = 0, checkon = 1, accept = 2, turnin = 3, kill = 4, collect = 5, talk = 6, ["goto"] = 7,
  fly = 8, transit = 9, hearth = 10, enter = 11, path = 12, settings = 13, trash = 14, replan = 15,
  talents = 16, teleport = 17, landing = 18 }
local ICON_SLOTS = 32

V.view = nil -- index of the step being shown (nil: follow the current step)
local frame, rows = nil, {}
V.rows = rows -- line buttons (tests click them)

-- Texture coordinates of an icon in Media/Icons.tga (32 px icons in 512 x 32).
function V.IconCoords(name)
  local i = ICON_SLOT[name] or ICON_SLOT["goto"]
  return i / ICON_SLOTS, (i + 1) / ICON_SLOTS, 0, 1
end

-- What the viewer shows, as plain data. Pure: { header, sub, note, lines = { { icon,
-- check, text, progress, color, line } }, next, offset }. offset: how far the step
-- browsed to is from the current one (nil on the current step).
function V.Model(ds, char, steps, current, view)
  local m = { lines = {} }
  local i = view or current
  local st = steps and i and steps[i]
  if not st then
    m.header = "No route from here"
    m.sub = "Accept a quest or move closer to quest givers"
    return m
  end
  if view and current and view ~= current then m.offset = view - current end
  m.header = st.title
  if st.spot then
    m.sub = ("%s  %.1f, %.1f"):format(ds.maps[st.spot.map] or "", st.spot.x, st.spot.y)
  elseif st.inside then
    m.sub = "In here: in the order of the bosses (no map position inside)"
  elseif st.kind == "dungeon" then
    m.sub = "Entrance not known yet: Lvls! learns it when you walk in"
  elseif st.kind == "use" then
    m.sub = (ns.db and ns.db.settings.itemBar) and "Click its item button, or right-click it in your bags" or "In your bags: right-click it"
  end
  if ns.guideName then
    m.sub = (m.sub and (m.sub .. "  ·  ") or "") .. (ns.sync and "Sync: " or "Guide: ") .. ns.guideName
  end
  m.spot = st.spot
  -- how to get there (current step only): "Talk to Thor, fly to Lakeshire", "Enter ..."
  if not view or view == current then
    for _, t in ipairs(ns.trip and ns.Travel.Lines(ns.trip) or {}) do
      -- a teleporter: the portal; a tunnel or a swim: the walking path, not a boat
      local icon = (t.kind == "transit" and (t.foot and "path" or t.oneway and "teleport")) or t.kind
      m.lines[#m.lines + 1] = { icon = icon, check = "checkoff", text = t.text, color = V.COLORS.travel,
        line = { kind = t.kind, spot = t.spot, text = t.text }, travel = true }
    end
  end
  -- a word on where it stands that the map cannot show ("At the top of the tower"):
  -- the written note, then what the players' comments say (Engine/Notes.lua). A note
  -- on the step's spot stands at the top; one on a quest or an objective stands right
  -- above the line (or the quest's name) it belongs to.
  local placed = ns.Notes and ns.Notes.ForStepPlaced(ds, st) or {}
  m.note = placed[1] and placed[1].text
  -- a note that gives a position ("the entrance is at about 76,75"): click it and
  -- the arrow points there, on the step's map
  local function addNote(e)
    local x, y = ns.Notes.Coord(e.text)
    local at = x and st.spot and { map = st.spot.map, x = x, y = y } or nil
    m.lines[#m.lines + 1] = { note = true, text = e.text, color = V.COLORS.note,
      line = { kind = "note", spot = at or st.spot, at = at, text = st.title } }
  end
  local noteLine, noteQuest = {}, {}
  for _, e in ipairs(placed) do
    if e.quest then
      noteQuest[e.quest] = noteQuest[e.quest] or {}
      table.insert(noteQuest[e.quest], e)
    elseif e.line then
      noteLine[e.line] = noteLine[e.line] or {}
      table.insert(noteLine[e.line], e)
    else
      addNote(e)
    end
  end
  local function notesFor(list)
    for _, e in ipairs(list or {}) do
      if not e.shown then e.shown = true; addNote(e) end
    end
  end
  -- a part that is done leaves the list: only what is still to do shows. A step that
  -- is all done (browsed to) shows its lines ticked off, not an empty box.
  local shown = {}
  for _, l in ipairs(st.lines) do
    if not l.done or (st.done and not l.also) then shown[#shown + 1] = l end
  end
  -- objectives stand under their quest's name ("[29] Razormaw Needling (Elite)"):
  -- right-click it to skip the quest; a quest only worked "also here" says so there
  local byQuest, order = {}, {}
  for _, l in ipairs(shown) do
    if l.index and l.quest and ds.quests[l.quest] then
      if not byQuest[l.quest] then byQuest[l.quest] = {}; order[#order + 1] = l.quest end
      table.insert(byQuest[l.quest], l)
    end
  end
  local function add(l, indent)
    if #m.lines >= V.MAX_LINES then return end
    if not indent and l.quest then notesFor(noteQuest[l.quest]) end
    notesFor(noteLine[l])
    local progress
    if l.need and l.need > 1 then progress = ("%d/%d"):format(l.have or 0, l.need) end
    m.lines[#m.lines + 1] = { icon = ns.Steps.ICON[l.kind] or "goto", check = l.done and "checkon" or "checkoff",
      text = (l.also and not indent and "Also: " or "") .. l.text, progress = progress, indent = indent,
      color = l.done and V.COLORS.done or l.also and V.COLORS.also or V.COLORS.text, line = l }
  end
  local headed = {}
  for _, l in ipairs(shown) do
    local group = l.index and byQuest[l.quest]
    if not group then add(l)
    elseif not headed[l.quest] and #m.lines < V.MAX_LINES then
      headed[l.quest] = true
      notesFor(noteQuest[l.quest])
      local also = true
      for _, g in ipairs(group) do also = also and g.also and true or false end
      m.lines[#m.lines + 1] = { quest = true, text = (also and "Also: " or "") .. V.QuestLabel(ds.quests[l.quest], char),
        color = also and V.COLORS.also or V.COLORS.title, line = { quest = l.quest, kind = "quest" } }
      for _, g in ipairs(group) do add(g, true) end
    end
  end
  -- a note whose line did not make the list (cut short) still says it, under it
  for _, e in ipairs(placed) do
    if (e.line or e.quest) and not e.shown then e.shown = true; addNote(e) end
  end
  -- what Lvls! wants of your leveling buffs (Engine/Buffs), under the current step:
  -- get one (click: its guide), use one (its item is on the item bar)
  if not view or view == current then
    for _, w in ipairs(ns.wantBuffs or {}) do
      local guiding = w.kind == "get" and ns.cdb and ns.cdb.buffGuide == w.buff.item
      if not guiding and #m.lines < V.MAX_LINES then
        local l = ns.Buffs.Line(w)
        m.lines[#m.lines + 1] = { icon = w.kind == "get" and "accept" or "collect", check = "checkoff",
          text = l.text, color = V.COLORS.also, line = l, buff = true }
      end
    end
  end
  local nxt = steps[i + 1]
  if nxt then m.next = nxt.title .. ": " .. (nxt.lines[1] and nxt.lines[1].text or "") end
  m.backlog = V.Backlog(ds, ns.backlog)
  m.train = V.Train(char and char.training)
  return m
end

-- "[29] Razormaw Needling (Elite)": a quest's name, its level and the quest log's tag.
function V.QuestLabel(q, char)
  return (q.l and ("[%d] "):format(q.l) or "") .. q.n .. ns.Steps.QuestTag(q) .. ns.ClassQuests.Tag(q, char)
end

-- "In your log for later: 3 (Westfall, Elwynn Forest), 1 grey": quests in the log
-- this plan does not hand in, so none of them is out of sight. nil when none.
function V.Backlog(ds, list)
  if not list or #list == 0 then return nil end
  local maps, seen, grey = {}, {}, 0
  for _, b in ipairs(list) do
    local name = b.map and ds.maps and ds.maps[b.map]
    if name and not seen[name] then seen[name] = true; maps[#maps + 1] = name end
    if b.grey then grey = grey + 1 end
  end
  local t = ("In your log for later: %d"):format(#list)
  if #maps > 0 then t = t .. " (" .. table.concat(maps, ", ", 1, math.min(#maps, 3)) .. (#maps > 3 and ", ..." or "") .. ")" end
  if grey > 0 then t = t .. (", %d grey: the trash can abandons them"):format(grey) end
  return t
end

-- On the experience bar: "3 to train" ("worth a trip" when it is), nil with nothing
-- you can pay for waiting at your trainer. /lvls train lists them.
function V.Train(t)
  if not t or t.count == 0 or (t.afford or 0) < ns.Training.PASS then return nil end
  return ("%d to train%s"):format(t.count, t.worth == "trip" and ", worth a trip" or "")
end

-- The trash can's tooltip: { { text, r, g, b }, ... }
function V.TrashTip()
  local ids = ns.Abandon.Grey()
  if #ids == 0 then return { { "Abandon grey quests" }, { "No grey quests in your log", 0.7, 0.7, 0.7 } } end
  local ds = ns.ActiveDataset()
  local out = { { ("Abandon %d grey quest%s"):format(#ids, #ids == 1 and "" or "s") } }
  for _, qid in ipairs(ids) do
    local q = ds and ds.quests[qid]
    local entry = ns.char and ns.char.active and ns.char.active[qid]
    out[#out + 1] = { (q and q.n) or (entry and entry.title) or ("quest " .. qid), 0.6, 0.6, 0.6 }
  end
  out[#out + 1] = { "Asks first, naming any items it destroys. Shift-click: at once when none", 0.7, 0.7, 0.7 }
  return out
end

local function bg(f, c)
  local t = f:CreateTexture(nil, "BACKGROUND")
  t:SetAllPoints(f)
  t:SetColorTexture(c[1], c[2], c[3], c[4] or 1)
  return t
end

local function button(parent, label, w, onClick)
  local b = CreateFrame("Button", nil, parent)
  b:SetSize(w, 18)
  b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  b.text:SetPoint("CENTER", b, "CENTER", 0, 0)
  b.text:SetText(label)
  local h = b:CreateTexture(nil, "HIGHLIGHT")
  h:SetAllPoints(b)
  h:SetColorTexture(1, 1, 1, 0.12)
  b:SetScript("OnClick", onClick)
  return b
end

local function row(i)
  if rows[i] then return rows[i] end
  local r = CreateFrame("Button", nil, frame.step)
  r:SetHeight(V.LINE)
  r.check = r:CreateTexture(nil, "ARTWORK")
  r.check:SetSize(14, 14)
  r.check:SetPoint("LEFT", r, "LEFT", 0, 0)
  r.check:SetTexture(ICONS)
  r.icon = r:CreateTexture(nil, "ARTWORK")
  r.icon:SetSize(16, 16)
  r.icon:SetPoint("LEFT", r.check, "RIGHT", 4, 0)
  r.icon:SetTexture(ICONS)
  r.progress = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  r.progress:SetPoint("RIGHT", r, "RIGHT", 0, 0)
  r.text = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  r.text:SetPoint("LEFT", r.icon, "RIGHT", 5, 0)
  r.text:SetPoint("RIGHT", r.progress, "LEFT", -4, 0)
  if r.text.SetJustifyH then r.text:SetJustifyH("LEFT") end
  if r.text.SetWordWrap then r.text:SetWordWrap(false) end
  local h = r:CreateTexture(nil, "HIGHLIGHT")
  h:SetAllPoints(r)
  h:SetColorTexture(1, 1, 1, 0.06)
  if r.RegisterForClicks then r:RegisterForClicks("LeftButtonUp", "RightButtonUp") end
  -- left: point the arrow there; right: skip the line's quest (a train line: ignore
  -- the spells it lists)
  r:SetScript("OnClick", function(self, button)
    if button == "RightButton" then
      if self.line and self.line.quest then ns.SetSkip(self.line.quest, true)
      elseif self.line and self.line.kind == "train" then ns.IgnoreTraining(true)
      elseif self.line and self.line.kind == "buff" then ns.IgnoreBuff(self.line.item, self.line.want) end
    elseif self.line and self.line.kind == "buff" then
      if self.line.want == "get" then ns.SetBuffGuide(self.line.item) end
    else
      V.PointAt(self.line)
    end
  end)
  r:SetScript("OnEnter", function(self)
    local tip = GameTooltip and V.LineTip(self.line)
    if not tip then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(tip[1][1], tip[1][2], tip[1][3], tip[1][4], 1, true)
    for k = 2, #tip do GameTooltip:AddLine(tip[k][1], tip[k][2], tip[k][3], tip[k][4], true) end
    GameTooltip:Show()
  end)
  r:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
  rows[i] = r
  return r
end

-- "76" / "79.2": a map coordinate as the guides write it.
function V.Num(v) return (("%.1f"):format(v):gsub("%.0$", "")) end

-- A quest line's tooltip: { {text, r, g, b}, ... } (nil: not a quest line). WoW
-- Forever's own quests (Prereqs.FOREVER_FROM and up) come without prerequisites
-- (Wowhead has none yet): the guide can send you to one the giver does not offer.
function V.LineTip(line)
  if line and line.at then
    return { { ("Click: point the arrow at %s, %s"):format(V.Num(line.at.x), V.Num(line.at.y)), 0.6, 0.8, 1 } }
  end
  if line and line.kind == "train" then
    return { { line.text or "Learn your new spells", 1, 0.82, 0.25 },
      { "Right-click: ignore these spells and go on with the guide (a higher rank brings one back;"
        .. " /lvls unskip training takes them all back)", 0.6, 0.8, 1 } }
  end
  if line and line.kind == "buff" then
    local b = ns.Buffs.Find(line.item)
    local tip = { { b and b.name or line.text, 1, 0.82, 0.25 } }
    if line.item == ns.Buffs.FOOD then
      tip[#tip + 1] = { ("Ten seconds of eating it makes you Well Fed: %s, besides the food's own stat."):format(
        ns.Buffs.FoodGain()), 0.9, 0.9, 0.9 }
    elseif b then
      tip[#tip + 1] = { ("%s: +%d%% experience from kills%s a stack, %d stack%s, for %s. Ready again after %d minutes."):format(
        b.auraName, b.xp, b.questXp > 0 and " and quests" or "", b.stacks, b.stacks == 1 and "" or "s",
        ns.Buffs.Gain(b):match("for (.*)$"), math.floor(b.cooldown / 60)), 0.9, 0.9, 0.9 }
    end
    if line.want == "get" then
      tip[#tip + 1] = { "Click: a guide through its quests", 0.25, 0.75, 0.25 }
      tip[#tip + 1] = { "Right-click: not wanted (the Guides menu still has it; /lvls unskip buffs takes it back)", 0.6, 0.8, 1 }
    else
      tip[#tip + 1] = { "Its button is on the item bar, or right-click it in your bags", 0.9, 0.9, 0.9 }
      tip[#tip + 1] = { "Right-click: no more reminders (/lvls unskip buffs takes it back)", 0.6, 0.8, 1 }
    end
    return tip
  end
  if not (line and line.quest) then return nil end
  local ds = ns.ActiveDataset()
  local q = ds and ds.quests[line.quest]
  local tip = { { q and q.n or line.text or ("Quest " .. line.quest), 1, 0.82, 0.25 } }
  if line.quest >= ns.Prereqs.FOREVER_FROM then
    tip[#tip + 1] = { "A WoW Forever quest: its data (prerequisites, chains) is still being gathered,"
      .. " so the guide may send you to it before it is offered.", 0.9, 0.9, 0.9 }
  end
  local o = q and line.index and q.obj and q.obj[line.index]
  if o and o.t == "item" and not o.from then
    local verb, names = ns.Steps.ItemSources(ds, o, line.quest, line.index)
    if names and #names > ns.Steps.SOURCE_NAMES then
      tip[#tip + 1] = { (verb == "Buy" and "Sold by: " or "From: ") .. table.concat(names, ", "), 0.9, 0.9, 0.9 }
    end
  end
  if q and q.kind == "group" then
    tip[#tip + 1] = { "An elite quest: made for a group.", 1, 0.5, 0.25 }
  end
  tip[#tip + 1] = { "Right-click: skip this quest (/lvls unskip takes it back)", 0.6, 0.8, 1 }
  return tip
end

-- Grow upwards: the viewer keeps its bottom edge, else its top edge.
function V.GrowUp() return ns.db and ns.db.settings.viewerGrowUp and true or false end

-- Pin the viewer by the edge the setting keeps, where it stands now (the setting
-- changed, or a position saved by the other edge).
function V.Anchor()
  if not frame then return end
  local up = V.GrowUp()
  local p = ns.db and ns.db.positions and ns.db.positions.viewer
  if type(p) ~= "table" or not p[1] then
    if not up then return end -- never moved: the default spot, growing downwards is fine
  elseif p[1] == (up and "BOTTOMLEFT" or "TOPLEFT") then
    return
  end
  ns.Style.SavePosition(frame, "viewer", up)
  ns.Style.Place(frame, "viewer", "RIGHT", "RIGHT", -40, 80)
end

local function create()
  local C = V.COLORS
  frame = CreateFrame("Frame", "LvlsViewerFrame", UIParent)
  V.frame = frame -- its parts: the tour (UI/Tour.lua) points at them
  frame:SetSize(V.WIDTH, 120)
  -- LOW, not UIParent's MEDIUM: the friend-online toast (BNToastFrame, LOW and
  -- toplevel) then shows in front of the guide instead of behind it
  frame:SetFrameStrata("LOW")
  ns.Style.Place(frame, "viewer", "RIGHT", "RIGHT", -40, 80)
  frame:SetMovable(true)
  frame:EnableMouse(true)
  frame:SetClampedToScreen(true)
  bg(frame, C.bg)
  -- title bar
  frame.bar = CreateFrame("Frame", nil, frame)
  frame.bar:SetHeight(22)
  frame.bar:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
  frame.bar:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
  bg(frame.bar, C.bar)
  ns.Style.Draggable(frame, "viewer", frame.bar, V.GrowUp)
  frame.logo = frame.bar:CreateTexture(nil, "ARTWORK")
  frame.logo:SetTexture("Interface\\AddOns\\Lvls\\Media\\LvlsIcon")
  frame.logo:SetSize(18, 18)
  frame.logo:SetPoint("LEFT", frame.bar, "LEFT", 3, 0)
  frame.name = frame.bar:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  frame.name:SetPoint("LEFT", frame.logo, "RIGHT", 4, 0)
  frame.name:SetText(ns.displayName)
  frame.name:SetTextColor(C.accent[1], C.accent[2], C.accent[3])
  frame.close = button(frame.bar, "x", 20, function() V.Show(false) end)
  frame.close:SetPoint("RIGHT", frame.bar, "RIGHT", -2, 0)
  -- the settings page (/lvls settings): a gear
  frame.settings = button(frame.bar, "", 20, function() V.OpenSettings() end)
  frame.settings:SetPoint("RIGHT", frame.close, "LEFT", -2, 0)
  frame.settings.icon = frame.settings:CreateTexture(nil, "ARTWORK")
  frame.settings.icon:SetSize(14, 14)
  frame.settings.icon:SetPoint("CENTER", frame.settings, "CENTER", 0, 0)
  frame.settings.icon:SetTexture(ICONS)
  frame.settings.icon:SetTexCoord(V.IconCoords("settings"))
  frame.settings:SetScript("OnEnter", function(self)
    if not GameTooltip then return end
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("Settings")
    GameTooltip:Show()
  end)
  frame.settings:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
  -- abandon the grey quests in your log (UI/Abandon.lua): a trash can, dim with none
  frame.trash = button(frame.bar, "", 20, function() ns.Abandon.Trash() end)
  frame.trash:SetPoint("RIGHT", frame.settings, "LEFT", -2, 0)
  frame.trash.icon = frame.trash:CreateTexture(nil, "ARTWORK")
  frame.trash.icon:SetSize(14, 14)
  frame.trash.icon:SetPoint("CENTER", frame.trash, "CENTER", 0, 0)
  frame.trash.icon:SetTexture(ICONS)
  frame.trash.icon:SetTexCoord(V.IconCoords("trash"))
  frame.trash:SetScript("OnEnter", function(self)
    if not GameTooltip then return end
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    for _, l in ipairs(V.TrashTip()) do GameTooltip:AddLine(l[1], l[2], l[3], l[4], true) end
    GameTooltip:Show()
  end)
  frame.trash:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
  -- plan the route again from here (/lvls route without the list): nothing changed,
  -- the same route
  frame.replan = button(frame.bar, "", 20, function() V.Replan() end)
  frame.replan:SetPoint("RIGHT", frame.trash, "LEFT", -2, 0)
  frame.replan.icon = frame.replan:CreateTexture(nil, "ARTWORK")
  frame.replan.icon:SetSize(14, 14)
  frame.replan.icon:SetPoint("CENTER", frame.replan, "CENTER", 0, 0)
  frame.replan.icon:SetTexture(ICONS)
  frame.replan.icon:SetTexCoord(V.IconCoords("replan"))
  frame.replan:SetScript("OnEnter", function(self)
    if not GameTooltip then return end
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("Plan again")
    GameTooltip:AddLine("The route from where you are now", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  frame.replan:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
  -- the talent picker (/lvls talents): a small tree
  frame.talents = button(frame.bar, "", 20, function() V.OpenTalents() end)
  frame.talents:SetPoint("RIGHT", frame.replan, "LEFT", -2, 0)
  frame.talents.icon = frame.talents:CreateTexture(nil, "ARTWORK")
  frame.talents.icon:SetSize(14, 14)
  frame.talents.icon:SetPoint("CENTER", frame.talents, "CENTER", 0, 0)
  frame.talents.icon:SetTexture(ICONS)
  frame.talents.icon:SetTexCoord(V.IconCoords("talents"))
  frame.talents:SetScript("OnEnter", function(self)
    if not GameTooltip then return end
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("Talents")
    GameTooltip:AddLine("Choose the spec and build Lvls! follows", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  frame.talents:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
  -- the hint under it: a small box with a notch up to the button; a click opens the
  -- picker, its x lets it go (the button still opens the picker)
  local hint = CreateFrame("Button", nil, frame)
  frame.hint = hint
  hint:SetFrameLevel((frame:GetFrameLevel() or 1) + 10)
  hint:SetSize(V.HINT_WIDTH, 34)
  hint:SetPoint("TOPRIGHT", frame.talents, "BOTTOMRIGHT", 40, -6)
  bg(hint, { 0.03, 0.03, 0.03, 0.97 })
  hint.edge = hint:CreateTexture(nil, "BORDER")
  hint.edge:SetColorTexture(C.accent[1], C.accent[2], C.accent[3], 1)
  hint.edge:SetPoint("TOPLEFT", hint, "TOPLEFT", 0, 0)
  hint.edge:SetPoint("TOPRIGHT", hint, "TOPRIGHT", 0, 0)
  hint.edge:SetHeight(2)
  hint.notch = hint:CreateTexture(nil, "BORDER")
  hint.notch:SetColorTexture(C.accent[1], C.accent[2], C.accent[3], 1)
  hint.notch:SetSize(6, 6)
  hint.notch:SetPoint("BOTTOM", frame.talents, "BOTTOM", 0, -6)
  hint.text = hint:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  hint.text:SetPoint("TOPLEFT", hint, "TOPLEFT", 8, -7)
  hint.text:SetPoint("RIGHT", hint, "RIGHT", -20, 0)
  if hint.text.SetJustifyH then hint.text:SetJustifyH("LEFT") end
  if hint.text.SetWordWrap then hint.text:SetWordWrap(true) end
  hint.text:SetText(V.HINT_TEXT)
  local hl = hint:CreateTexture(nil, "HIGHLIGHT")
  hl:SetAllPoints(hint)
  hl:SetColorTexture(1, 1, 1, 0.06)
  hint:SetScript("OnClick", function() V.OpenTalents() end)
  hint.close = button(hint, "x", 16, function() V.DismissHint() end)
  hint.close:SetPoint("TOPRIGHT", hint, "TOPRIGHT", -2, -3)
  hint:Hide()
  frame.nextBtn = button(frame.bar, ">", 20, function() V.Browse(1) end)
  frame.nextBtn:SetPoint("RIGHT", frame.talents, "LEFT", -2, 0)
  frame.stepNo = frame.bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  frame.stepNo:SetPoint("RIGHT", frame.nextBtn, "LEFT", -4, 0)
  frame.prevBtn = button(frame.bar, "<", 20, function() V.Browse(-1) end)
  frame.prevBtn:SetPoint("RIGHT", frame.stepNo, "LEFT", -4, 0)
  frame.guides = button(frame.bar, "Guides", 44, function(b) V.GuideMenu(b) end)
  frame.guides:SetPoint("LEFT", frame.name, "RIGHT", 6, 0)
  -- step box
  frame.step = CreateFrame("Button", nil, frame)
  frame.step:SetPoint("TOPLEFT", frame.bar, "BOTTOMLEFT", 4, -4)
  frame.step:SetPoint("TOPRIGHT", frame.bar, "BOTTOMRIGHT", -4, -4)
  bg(frame.step, C.step)
  frame.accentBar = frame.step:CreateTexture(nil, "ARTWORK")
  frame.accentBar:SetColorTexture(C.accent[1], C.accent[2], C.accent[3], 1)
  frame.accentBar:SetPoint("TOPLEFT", frame.step, "TOPLEFT", 0, 0)
  frame.accentBar:SetPoint("BOTTOMLEFT", frame.step, "BOTTOMLEFT", 0, 0)
  frame.accentBar:SetWidth(3)
  frame.header = frame.step:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  frame.header:SetPoint("TOPLEFT", frame.step, "TOPLEFT", 10, -6)
  frame.header:SetPoint("RIGHT", frame.step, "RIGHT", -8, 0)
  if frame.header.SetJustifyH then frame.header:SetJustifyH("LEFT") end
  frame.header:SetTextColor(C.title[1], C.title[2], C.title[3])
  frame.sub = frame.step:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  frame.sub:SetPoint("TOPLEFT", frame.header, "BOTTOMLEFT", 0, -2)
  frame.sub:SetPoint("RIGHT", frame.step, "RIGHT", -8, 0)
  if frame.sub.SetJustifyH then frame.sub:SetJustifyH("LEFT") end
  if frame.sub.SetWordWrap then frame.sub:SetWordWrap(true) end
  frame.step:SetScript("OnClick", function() V.PointAt(nil) end)
  -- next step preview and experience bar
  frame.next = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  frame.next:SetPoint("TOPLEFT", frame.step, "BOTTOMLEFT", 6, -5)
  frame.next:SetPoint("RIGHT", frame, "RIGHT", -8, 0)
  if frame.next.SetJustifyH then frame.next:SetJustifyH("LEFT") end
  if frame.next.SetWordWrap then frame.next:SetWordWrap(false) end
  frame.xp = CreateFrame("Frame", nil, frame)
  frame.xp:SetHeight(12)
  frame.xp:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 4, 4)
  frame.xp:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -4, 4)
  bg(frame.xp, C.bar)
  frame.xp.fill = frame.xp:CreateTexture(nil, "ARTWORK")
  frame.xp.fill:SetPoint("TOPLEFT", frame.xp, "TOPLEFT", 0, 0)
  frame.xp.fill:SetPoint("BOTTOMLEFT", frame.xp, "BOTTOMLEFT", 0, 0)
  frame.xp.fill:SetColorTexture(C.accent[1], C.accent[2], C.accent[3], 0.85)
  frame.xp.text = frame.xp:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  frame.xp.text:SetPoint("CENTER", frame.xp, "CENTER", 0, 0)
end

-- The circling arrow on the title bar: plan the route again now. The plan is made from
-- the same things as any other (the log, where you are, settings, skips), so with
-- nothing changed it is the same route.
function V.Replan() ns.Refresh(true) end

-- The tree on the title bar, and its hint: the talent picker, as /lvls talents.
function V.OpenTalents()
  if ns.TalentsUI then ns.TalentsUI.Pick() end
end

V.HINT_WIDTH = 180
V.HINT_TEXT = "Talent points to spend: choose a build and Lvls! marks them"

-- The hint at the talents button: only while the viewer is shown and Lvls! asks.
function V.HintWanted()
  return V.Shown() and ns.TalentsUI ~= nil and ns.TalentsUI.Asking() and true or false
end

function V.RenderHint()
  if not (frame and frame.hint) then return end
  if V.HintWanted() and frame:IsShown() then frame.hint:Show() else frame.hint:Hide() end
end

-- Its x: not now. The ask comes again after a talent reset.
function V.DismissHint()
  if ns.TalentsUI then ns.TalentsUI.Ask(false) end
end

-- The gear on the title bar: the settings page, as /lvls settings.
function V.OpenSettings() ns.Slash("settings") end

-- The dungeon guide menu (Blizzard_Menu): one radio per dungeon with quests for
-- you, and a way back to the leveling route.
function V.GuideItems()
  local items = {}
  for _, d in ipairs(ns.GuideList()) do
    if d.open > 0 then
      local levels = d.minLevel and (" (%d-%d)"):format(d.minLevel, d.maxLevel or d.minLevel) or ""
      items[#items + 1] = { area = d.area, text = ("%s%s: %d quest%s"):format(d.name, levels, d.open, d.open == 1 and "" or "s") }
    end
  end
  return items
end

-- Class quest chains for the menu: { chain, text } ("Heirloom Weapon: 5 quests",
-- "Whirlwind Weapon: 6 quests (from level 30)").
function V.ClassItems()
  local items = {}
  local level = ns.char and ns.char.level or 1
  for _, c in ipairs(ns.ClassChains()) do
    local when = c.minLevel > level and (" (from level %d)"):format(c.minLevel) or ""
    items[#items + 1] = { chain = c.id, ready = #c.reach > 0, text = ("%s: %d quest%s%s"):format(c.name, c.open, c.open == 1 and "" or "s", when) }
  end
  return items
end

-- The Guides menu: Engine/Picker's tree, shown with Blizzard_Menu (submenus,
-- tooltips with each guide's quests).
function V.MenuTree()
  local ds = ns.ActiveDataset()
  if not ds or not ns.char then return {} end
  local tree = {}
  local function add(it) tree[#tree + 1] = it end
  local name = ns.guide and ns.guideName
  add({ kind = "title", text = name and ("Guide: " .. name) or "Following the leveling route" })
  add({ kind = "sub", text = "Zones", children = ns.Picker.Zones(ds, ns.char, ns.ZoneList(), {
    here = ns.char.pos and (ns.Game.geo.zone and ns.Game.geo.zone(ns.char.pos) or ns.char.pos).map,
    above = ns.DifficultyModel().above,
    current = function() return ns.cdb and ns.cdb.zoneGuide end,
    select = function(map) ns.SetZoneGuide(map) end,
  }) })
  add({ kind = "sub", text = "Dungeons", children = ns.Picker.Dungeons(ds, ns.char, ns.GuideList(), {
    info = function(area)
      local d = ns.DungeonInfo.Data(area)
      local e = ns.DungeonInfo.Entrance(area)
      return { raid = d and d.raid, size = d and d.size, map = e and e.map }
    end,
    current = function() return ns.cdb and ns.cdb.guide end,
    select = function(area) ns.SetGuide(area) end,
  }) })
  add({ kind = "sub", text = "Class quests", children = ns.Picker.Classes(ds, ns.char, ns.ClassChains(), {
    current = function() return ns.cdb and ns.cdb.classGuide end,
    select = function(id) ns.SetClassGuide(id) end,
  }) })
  local buffs = ns.Picker.Buffs(ds, ns.char, ns.BuffChains(), {
    current = function() return ns.cdb and ns.cdb.buffGuide end,
    select = function(item) ns.SetBuffGuide(item) end,
  })
  if #buffs > 0 then add({ kind = "sub", text = "Leveling buffs", children = buffs }) end
  local group = {}
  for _, p in ipairs(ns.SyncPeers()) do
    if p.version == "ok" and p.count > 0 then
      group[#group + 1] = { kind = "radio", key = "c" .. p.name,
        text = ("Catch up with %s: %s"):format(p.name, p.count == 1 and "1 quest" or (p.count .. " quests")),
        selected = function() return ns.sync and ns.sync.mode == "catchup" and ns.sync.with == p.name end,
        select = function() ns.SetSync(p.name, "catchup") end }
    end
    if ns.GroupSync.requests[p.name] or (ns.sync and ns.sync.mode == "follow" and ns.sync.with == p.name) then
      group[#group + 1] = { kind = "radio", key = "f" .. p.name, text = ("Follow %s (helping them catch up)"):format(p.name),
        selected = function() return ns.sync and ns.sync.mode == "follow" and ns.sync.with == p.name end,
        select = function() ns.SetSync(p.name, "follow") end }
    end
  end
  if #group > 0 then add({ kind = "sub", text = "Group", children = group }) end
  add({ kind = "divider" })
  add({ kind = "radio", key = 0, text = "Leveling route (no guide)",
    selected = function() return not (ns.sync or (ns.cdb and (ns.cdb.guide or ns.cdb.classGuide or ns.cdb.zoneGuide or ns.cdb.buffGuide))) end,
    select = function() ns.SetGuide(nil) end })
  return tree
end

local function tooltip(el, it)
  if not (it.tip and el.SetTooltip) then return end
  el:SetTooltip(function(tt)
    local t = it.tip()
    if GameTooltip_SetTitle then GameTooltip_SetTitle(tt, t.title) else tt:SetText(t.title) end
    for _, l in ipairs(t.lines) do
      local c = l.color or { 1, 1, 1 }
      tt:AddLine(l.text, c[1], c[2], c[3], true)
    end
  end)
end

function V.RenderMenu(parent, items)
  for _, it in ipairs(items) do
    if it.kind == "title" then
      parent:CreateTitle(it.text)
    elseif it.kind == "divider" then
      parent:CreateDivider()
    elseif it.kind == "sub" then
      local sub = parent:CreateButton(it.text)
      V.RenderMenu(sub, it.children)
    elseif it.kind == "radio" then
      local r = parent:CreateRadio(it.text, it.selected, it.select, it.key)
      tooltip(r, it)
      if it.disabled and r.SetEnabled then r:SetEnabled(false) end
    end
  end
end

function V.GuideMenu(owner)
  if not (MenuUtil and MenuUtil.CreateContextMenu) then
    ns.commands.guide("")
    return
  end
  local tree = V.MenuTree()
  MenuUtil.CreateContextMenu(owner, function(_, root) V.RenderMenu(root, tree) end)
end

-- Point the arrow at a line's place (nil: the step itself).
function V.PointAt(line)
  local m = V.model
  if not m or not m.spot then return end
  local ds, char = ns.ActiveDataset(), ns.char
  local spot, title = m.spot, m.header
  if line and line.spot then
    spot, title = line.spot, line.text
  elseif line and line.index and ds and char then
    local q = ds.quests[line.quest]
    local spots = q and ns.Quests.ObjectiveSpots(ds, q, line.index)
    local near = spots and char.pos and ns.Geo.Nearest(ns.Game.geo, char.pos, spots)
    if near then spot, title = near, line.text end
  elseif line then
    title = line.text
  end
  ns.Arrow.SetTarget(spot, title, true)
end

function V.Browse(delta)
  local n = ns.steps and #ns.steps or 0
  if n == 0 then return end
  local i = (V.view or ns.stepIndex or 1) + delta
  if i < 1 then i = 1 end
  if i > n then i = n end
  V.view = (i ~= ns.stepIndex) and i or nil
  -- a step browsed to while still open: browsing ends once it is done (Core/Init)
  V.viewOpen = V.view ~= nil and not (ns.steps[i] and ns.steps[i].done)
  V.Render()
  local st = ns.steps[i]
  if V.model and V.model.spot then
    local spot, title = V.model.spot, V.model.header
    if st then spot, title = ns.Steps.Goal(st) end
    ns.Arrow.SetTarget(spot or V.model.spot, title or V.model.header, V.view ~= nil,
      st and st.kind == "work" and st.lines or nil)
  end
end

function V.Render()
  if not frame then return end
  local ds, char = ns.ActiveDataset(), ns.char
  if not ds or not char then return end
  local m = V.Model(ds, char, ns.steps, ns.stepIndex, V.view)
  V.model = m
  local C = V.COLORS
  frame.header:SetText(m.header or "")
  frame.sub:SetText(m.sub or "")
  frame.stepNo:SetText(m.offset and ("%+d"):format(m.offset) or "")
  frame.stepNo:SetTextColor(C.accent[1], C.accent[2], C.accent[3])
  -- the lines start under the title, which wraps when long, and its sub-line
  local function h(fs, min)
    local v = fs.GetStringHeight and fs:GetStringHeight() or 0
    return math.max(min, v or 0)
  end
  local top = math.max(40, 6 + h(frame.header, 14) + 2 + ((m.sub or "") ~= "" and h(frame.sub, 12) or 0) + 6)
  local y = top
  for i, l in ipairs(m.lines) do
    local r = row(i)
    r:ClearAllPoints()
    r:SetPoint("TOPLEFT", frame.step, "TOPLEFT", 6, -y)
    r:SetPoint("RIGHT", frame.step, "RIGHT", -6, 0)
    r.line = l.line
    -- a quest's name and a note: no box, no icon; a quest's objectives under it, indented
    local bare = l.quest or l.note
    r.check:ClearAllPoints()
    r.check:SetPoint("LEFT", r, "LEFT", l.indent and 12 or 0, 0)
    r.text:ClearAllPoints()
    r.text:SetPoint("LEFT", bare and r or r.icon, bare and "LEFT" or "RIGHT", bare and 0 or 5, 0)
    r.text:SetPoint("RIGHT", r.progress, "LEFT", -4, 0)
    if bare then r.check:Hide(); r.icon:Hide() else r.check:Show(); r.icon:Show() end
    if l.check then r.check:SetTexCoord(V.IconCoords(l.check)) end
    if l.icon then r.icon:SetTexCoord(V.IconCoords(l.icon)) end
    -- a note wraps (a sentence from the comments); every other line is one line
    if r.text.SetWordWrap then r.text:SetWordWrap(l.note and true or false) end
    r.text:SetText(l.text)
    r.text:SetTextColor(l.color[1], l.color[2], l.color[3])
    r.progress:SetText(l.progress or "")
    local rh = V.LINE
    if l.note then rh = math.max(V.LINE, h(r.text, 0) + 4) end
    r:SetHeight(rh)
    y = y + rh
    r:Show()
  end
  for i = #m.lines + 1, #rows do rows[i]:Hide() end
  local stepH = y + 4 + (#m.lines == 0 and V.LINE or 0)
  frame.step:SetHeight(stepH)
  local preview = m.next and ("Next: " .. m.next) or ""
  if m.backlog then preview = preview ~= "" and (preview .. "  ·  " .. m.backlog) or m.backlog end
  frame.next:SetText(preview)
  frame.trash:SetAlpha(#ns.Abandon.Grey() > 0 and 1 or 0.35)
  local xpMax = char.xpMax or 0
  local p = xpMax > 0 and math.min(1, (char.xp or 0) / xpMax) or 0
  frame.xp.fill:SetWidth(math.max(1, (V.WIDTH - 8) * p))
  frame.xp.text:SetText(("Level %d  %d / %d xp"):format(char.level or 0, char.xp or 0, xpMax)
    .. (m.train and ("  ·  " .. m.train) or ""))
  frame:SetHeight(22 + 4 + stepH + 20 + 18)
  V.Anchor()
  V.RenderHint()
end

function V.Show(on)
  if not CreateFrame then return end
  if not frame then create() end
  if on == nil then on = not frame:IsShown() end
  if on then frame:Show() else frame:Hide() end
  local was = V.Shown()
  if ns.cdb then ns.cdb.viewer = on end
  V.Render()
  V.RenderHint()
  if was ~= on then ns.Events.Fire("LVLS_GUIDE", on) end
end

-- The guide is shown: the viewer, and with it Lvls!'s arrow and route lines. Hidden
-- (the minimap button's right-click, the viewer's x), Lvls! lets go of the shared
-- arrow: it shows Profs!'s target if it has one, else it hides.
function V.Shown() return not ns.cdb or ns.cdb.viewer ~= false end

ns.Events.On("LVLS_LOADED", function()
  if ns.cdb and ns.cdb.viewer ~= false then V.Show(true) end
end)
ns.Events.On("LVLS_UPDATED", function() V.Render() end)
ns.Events.On("LVLS_TALENTS_ASK", function() V.RenderHint() end)
