-- How hard fights are for this character, learned from the fights it had (see
-- Adapters/FightLog.lua), and what the route makes of it. Pure.
--
-- A fight: { lvl = player level, ml = mob level, cls = "normal" | "elite" | "rare" |
--   "rareelite" | "worldboss", n = hostile targets, dur = seconds, hp0 / hp1 = health
--   at the start / end (0..1, nil when unknown), died, rest = seconds to get back
--   above 90% health afterwards (eating, regen; nil while unknown) }
--
-- Strain of a fight, 0 (easy) .. 1 (died): health lost and the rest needed after it.
-- Per level difference (mob level - your level) the recent fights against normal
-- mobs are averaged; a difference is HARD with at least MIN_FIGHTS fights there and
-- an average strain of HARD or more, and stays hard until it drops under EASY
-- (no flapping on one good or bad fight). Several mobs at once count half.
--
-- Comfort: how far above your level quests can be. Default DEFAULT_ABOVE (the
-- route's own); when difference d is hard, quests above your level + d - 1 wait
-- ("level 12 quests are hard at 12: level 13 quests when you are 14").
local _, ns = ...
local D = ns:NewModule("Difficulty")

D.MIN_FIGHTS = 8      -- fights at a level difference before it decides anything
D.HARD = 0.55         -- average strain from which a difference is hard
D.EASY = 0.45         -- ...and under which it is easy again
D.RECENT = 150        -- only the last fights count (gear and talents change)
D.DEFAULT_ABOVE = 3   -- the route's quest level margin without evidence
D.REST_FULL = 60      -- seconds of rest that count as a fully draining fight
D.MULTI_WEIGHT = 0.5  -- weight of a fight against several mobs

local function clamp(x, a, b) return math.max(a, math.min(b, x)) end

-- How long a kill takes ------------------------------------------------------------
-- A mob above your level takes longer for two reasons. The server's hit table, as
-- the classic server rolls it (cmangos mangos-classic, src/game/Entities/Unit.cpp:
-- CalculateEffectiveMissChance, ...DodgeChance, ...ParryChance, ...GlanceChance,
-- CalculateGlanceAmount, CalculateEffectiveCritChance, CalculateSpellMissChance,
-- CalculateEffectiveMagicResistancePercent; skill = 5 x level): from three levels up,
-- melee misses 9%, is parried 14% and glances 40% of the time for 65% damage, spells
-- miss 17%. And the mob: the typical mob of its level (Data/forever/MobStats.lua) has
-- more health and armour and hits harder, so the rest after it is longer. Fight time
-- against a mob your level is 1; at level 30 a mob three up is 2.0 for melee, 1.4 for
-- a hunter, 1.6 for spells, and one three down 0.8. Your own fights set the seconds
-- (and correct the shape where they have enough: D.KillTime).
D.FIGHT_SECS = 25  -- a fight with a mob your level before your fights say (Erik: "a normal mob easily takes 25+ seconds")
D.WALK_SECS = 5    -- to the next mob
D.NAME_FIGHTS = 3  -- fights with one mob (by name) before its own time is used
D.DIFF_FIGHTS = 5  -- fights at one level difference before their own time is used
D.FACTOR_MAX = 10

-- how a class deals its damage: melee, ranged (a hunter's shots) or spell
local STYLE = { [1] = "melee", [2] = "melee", [3] = "ranged", [4] = "melee", [5] = "spell",
  [7] = "melee", [8] = "spell", [9] = "spell", [11] = "melee" }
function D.Style(class) return STYLE[class] or "melee" end

-- the hit table at skill difference k = 5 x (mob level - yours), in percent
local function meleeMiss(k)
  local c = 5
  if k > 10 then
    c = c + 10 * 0.1 + (k - 10) * 0.2 + (k - 10) * 0.4 -- pre-WotLK: 3% more a level from three up
    return math.max(1, c)
  elseif k > 0 then
    c = c + k * 0.1
  else
    c = c + k * 0.04
  end
  return math.max(0, c)
end
local function dodge(k) return math.max(0, 5 + k * (k > 0 and 0.1 or 0.04)) end
local function parry(k) return math.max(0, 5 + k * (k <= 0 and 0.04 or (k > 10 and 0.6 or 0.1))) end
local function glance(k) -- chance, damage share (a warrior's; casters' wands glance more, not modelled)
  local chance = math.max(0, 10 + k * 2)
  if k < 0 then return chance, 1 end
  local hi = clamp(1.2 - 0.03 * k, 0.2, 0.99)
  local lo = clamp(1.3 - 0.05 * k, 0.01, math.min(0.91, hi))
  return chance, (hi + lo) / 2
end
local function critShift(k) return k > 0 and -0.2 * k or -0.04 * k end
local function spellMiss(d)
  local c = 4 + (d > 2 and (2 + (d - 2) * 11) or d)
  return clamp(c, 1, 100)
end
local CRIT = 5 -- a base crit chance: only its shift with the level matters

-- share of your damage that lands, by style, at level difference d (whole levels)
local function landed(d, style)
  local k = 5 * d
  if style == "spell" then
    local resist = 0.4 * math.max(k, 0) -- average mitigation from the level gap (not holy)
    return (1 - spellMiss(d) / 100) * (1 - resist / 100)
  end
  local miss, dg = meleeMiss(k), dodge(k)
  local crit = math.max(0, CRIT + critShift(k))
  if style == "ranged" then
    return math.max(0, 100 - miss - dg - crit) / 100 + crit * 2 / 100
  end
  local p = parry(k)
  local g, gd = glance(k)
  return math.max(0, 100 - miss - dg - p - g - crit) / 100 + g * gd / 100 + crit * 2 / 100
end

local function stats(level)
  local t = ns.MobStats
  if not t then return nil end
  return t[clamp(math.floor(level + 0.5), 1, 63)]
end

-- armour's cut of physical damage from a level's attacker (classic)
local function armorCut(armor, level) return armor / (armor + 400 + 85 * level) end

-- fight, taken: how much longer a fight with a mob of mobLevel takes at your level than
-- with a mob of your level, and how much more damage you take in it (the rest after).
-- A fractional mob level (the middle of its range) is interpolated. `health`: the
-- mob's own (ns.MobHealth, Forever's npc pages) over the typical one of its level.
local function factorWhole(ml, level, style, health)
  local d = ml - level
  local sm, sl = stats(ml), stats(level)
  local hp, dps, arm = 1, 1, 1
  if sm and sl then
    hp, dps = (health or sm[1]) / sl[1], sm[3] / sl[3]
    if style ~= "spell" then arm = (1 - armorCut(sl[2], level)) / (1 - armorCut(sm[2], level)) end
  end
  local land = landed(d, style) / landed(0, style)
  local fight = clamp(hp * arm / math.max(land, 0.01), 0.1, D.FACTOR_MAX)
  return fight, clamp(fight * dps, 0.1, D.FACTOR_MAX * 2)
end
function D.Factor(mobLevel, level, style, health)
  if not mobLevel or not level then return 1, 1 end
  style = style or "melee"
  local lo = math.floor(mobLevel)
  local f1, t1 = factorWhole(lo, level, style, health)
  if mobLevel == lo then return f1, t1 end
  local f2, t2 = factorWhole(lo + 1, level, style, health)
  local w = mobLevel - lo
  return f1 + (f2 - f1) * w, t1 + (t2 - t1) * w
end

function D.Strain(f)
  if f.died then return 1 end
  local lost = 0
  if f.hp0 and f.hp1 then lost = clamp(f.hp0 - f.hp1, 0, 1) elseif f.hp1 then lost = clamp(1 - f.hp1, 0, 1) end
  local rest = f.rest and clamp(f.rest / D.REST_FULL, 0, 1) or lost
  return clamp(0.6 * lost + 0.4 * rest, 0, 1)
end

local function normal(f) return f.cls == nil or f.cls == "normal" or f.cls == "minus" or f.cls == "trivial" end

local function median(list)
  if #list == 0 then return nil end
  table.sort(list)
  local n = #list
  if n % 2 == 1 then return list[(n + 1) / 2] end
  return (list[n / 2] + list[n / 2 + 1]) / 2
end

-- The model from the fights (oldest first). `previous` (the last model) gives the
-- hysteresis: a hard difference stays hard until it is easy. `style` (D.Style of
-- your class) is how the fights are compared across level differences.
-- Kill time: every single, normal fight that you lived through is taken back to a
-- mob of your level (its time over D.Factor): fight0 / rest0 are the medians, so
-- each fight teaches the base whatever the level of its mob; byDiff = the fights at
-- each level difference as they were (dur + rest), byName = per mob, taken back the
-- same way (a mob that runs, casts or hits hard shows in its own fights).
-- Returns { diffs = { [d] = { n, strain, deaths } }, hard = { [d] = true },
--   above = quest level margin, killSecs = typical seconds per normal mob around
--   your level (nil without data), elite = { n, strain } }.
function D.Model(fights, previous, style)
  local m = { diffs = {}, hard = {}, elite = { n = 0, strain = 0 }, byDiff = {}, byName = {} }
  local f0s, r0s, raw, names = {}, {}, {}, {}
  local from = math.max(1, #fights - D.RECENT + 1)
  local durs = {}
  for i = from, #fights do
    local f = fights[i]
    if f.ml and f.lvl then
      local s = D.Strain(f)
      if normal(f) then
        local d = clamp(f.ml - f.lvl, -5, 5)
        local b = m.diffs[d]
        if not b then b = { n = 0, w = 0, sum = 0, deaths = 0 }; m.diffs[d] = b end
        local w = (f.n or 1) > 1 and D.MULTI_WEIGHT or 1
        b.n = b.n + 1
        b.w = b.w + w
        b.sum = b.sum + s * w
        if f.died then b.deaths = b.deaths + 1 end
        if (f.n or 1) <= 1 and f.dur and f.dur > 0 and not f.died then
          if d >= -1 and d <= 1 then durs[#durs + 1] = f.dur end
          local fight, taken = D.Factor(f.ml, f.lvl, style)
          f0s[#f0s + 1] = f.dur / fight
          if f.rest then r0s[#r0s + 1] = f.rest / taken end
          raw[d] = raw[d] or {}
          raw[d][#raw[d] + 1] = f.dur + (f.rest or 0)
          if f.name then
            local nm = names[f.name]
            if not nm then nm = { f = {}, r = {} }; names[f.name] = nm end
            nm.f[#nm.f + 1] = f.dur / fight
            if f.rest then nm.r[#nm.r + 1] = f.rest / taken end
          end
        end
      else
        m.elite.n = m.elite.n + 1
        m.elite.strain = m.elite.strain + s
      end
    end
  end
  if m.elite.n > 0 then m.elite.strain = m.elite.strain / m.elite.n end
  for d, b in pairs(m.diffs) do
    b.strain = b.w > 0 and b.sum / b.w or 0
    local was = previous and previous.hard and previous.hard[d]
    if b.n >= D.MIN_FIGHTS and (b.strain >= D.HARD or (was and b.strain >= D.EASY)) then m.hard[d] = true end
  end
  -- the margin: below the lowest hard difference (0 and up; a hard -1 means even
  -- easier mobs hurt, the margin goes below your level)
  m.above = D.DEFAULT_ABOVE
  for d = -2, D.DEFAULT_ABOVE do
    if m.hard[d] then m.above = d - 1; break end
  end
  if #f0s >= D.MIN_FIGHTS then m.fight0 = clamp(median(f0s), 2, 300) end
  if #r0s >= D.MIN_FIGHTS then m.rest0 = clamp(median(r0s), 0, 300) end
  for d, list in pairs(raw) do
    if #list >= D.DIFF_FIGHTS then m.byDiff[d] = { n = #list, secs = median(list) } end
  end
  for name, nm in pairs(names) do
    if #nm.f >= D.NAME_FIGHTS then
      m.byName[name] = { n = #nm.f, fight = median(nm.f), rest = median(nm.r) or m.rest0 or 0 }
    end
  end
  -- a kill of a mob your level, the walk to the next and the rest included (Route's
  -- killSeconds); nil until the fights say
  if #durs >= D.MIN_FIGHTS and m.fight0 then
    m.killSecs = clamp(m.fight0 + (m.rest0 or 0) + D.WALK_SECS, 4, 300)
  end
  return m
end

-- Seconds a kill of a mob (level, name) takes at your level, the walk to the next
-- and the rest after it included. In order: that mob's own fights (D.NAME_FIGHTS),
-- the fights at that level difference (D.DIFF_FIGHTS), your base taken to the level
-- by the hit table and the mob stats (D.Factor; `health` the mob's own), D.FIGHT_SECS
-- while there is no base.
function D.KillTime(m, mobLevel, level, name, style, health)
  local fight, taken = D.Factor(mobLevel, level, style, health)
  local nm = m and name and m.byName[name]
  if nm then return nm.fight * fight + nm.rest * taken + D.WALK_SECS end
  if m and mobLevel and level then
    local bd = m.byDiff[clamp(math.floor(mobLevel - level + 0.5), -5, 5)]
    if bd then return bd.secs + D.WALK_SECS end
  end
  return ((m and m.fight0) or D.FIGHT_SECS) * fight + ((m and m.rest0) or 0) * taken + D.WALK_SECS
end

-- Experience for killing a mob of a level at a level (classic: 45 + 5 x mob level at
-- the same level, 5% more per level above, less below, nothing when grey).
function D.MobXP(mobLevel, level)
  local base = 45 + 5 * mobLevel
  local d = mobLevel - level
  if d >= 0 then return math.floor(base * (1 + 0.05 * math.min(d, 4)) + 0.5) end
  local grey = ns.Availability.GreyLevel(level)
  if mobLevel <= grey then return 0 end
  local zd = level <= 7 and 5 or level <= 9 and 6 or level <= 11 and 7 or level <= 15 and 8 or level <= 19 and 9
    or level <= 29 and 11 or level <= 39 and 12 or level <= 44 and 13 or level <= 49 and 14 or level <= 54 and 15 or 16
  return math.floor(base * (1 + d / zd) + 0.5)
end
