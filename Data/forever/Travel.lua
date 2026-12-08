-- GENERATED travel hints for Lvls!, recorded by us while playing.
-- A note may be edited by hand: the merge keeps what is here.
-- Lvls! also learns the same kinds of hints for every player as they play; these
-- are the ones it ships with.
--   entrances[caveOrBuildingMapId] = { map, x, y }    the way in, on the zone map
--   transit = { { a = spot, b = spot, secs, title_ab, title_ba, oneway }, ... }  boats, zeppelins;
--     oneway: only from a to b (a rowboat that teleports you)
--   paths = { { title, radius, points = { spot, ... } }, ... }  "Run up the hill"
--   notes = { n = { [npcId] = text }, o = { [objectId] = text } }  "At the top of the tower"
local _, ns = ...
ns.TravelShipped = {
  entrances = {
  },
  transit = {
    { a = {map=1417,x=53.7,y=91.9}, b = {map=1417,x=89.5,y=78.1}, secs = 5, title_ab = "Click the Rowboat under the bridge: it takes you to the eastern shore", title_ba = "Take the boat", oneway = true },
    { a = {map=1417,x=89.5,y=78.1}, b = {map=1417,x=53.7,y=91.9}, secs = 5, title_ab = "Click the Rowboat on Illari's dock: it takes you back under the bridge", title_ba = "Take the boat", oneway = true },
    { a = {map=1417,x=20.0,y=69.3}, b = {map=1417,x=31.6,y=82.6}, secs = 100, title_ab = "Go down to the tunnel south of Stromgarde (21, 75), through it, then swim east to the ships in Faldir's Cove", title_ba = "Swim west to the beach, then go through the tunnel (22, 80) up to Stromgarde" },
  },
  paths = {
  },
  notes = {
    n = {
      [234] = "At the top of the hill, at the foot of the tower",
    },
    o = {
    },
  },
}
