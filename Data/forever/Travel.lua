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
