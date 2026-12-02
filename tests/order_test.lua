-- Reordering groups, items in a group, and loose favorites.
-- Run from the repo root: lua tests/order_test.lua
local dir = "AHTradeCharts"
local ns = {}
function ns:On() end
function ns:Fire() end
assert(loadfile(dir .. "/Data.lua"))("x", ns)
ns.db = { settings = {}, favorites = { A = true, B = true, C = true }, houses = {}, groups = {} }
local D = ns.Data
local function names(list, f) local o = {} for _, x in ipairs(list) do o[#o + 1] = f and f(x) or x end return table.concat(o, ",") end
local g1, g2, g3 = D:CreateGroup("G1"), D:CreateGroup("G2"), D:CreateGroup("G3")
local gn = function(g) return g.name end
D:MoveGroup(g3, 1);            assert(names(D:Groups(), gn) == "G3,G1,G2", names(D:Groups(), gn))
D:MoveGroup(g3, 4);            assert(names(D:Groups(), gn) == "G1,G2,G3")
D:MoveGroup(g1, 3);            assert(names(D:Groups(), gn) == "G2,G1,G3")
g1.items = { "x", "y", "z" }
D:MoveItemInGroup(g1, "z", 1); assert(names(g1.items) == "z,x,y")
D:MoveItemInGroup(g1, "z", 3); assert(names(g1.items) == "x,z,y")
assert(names(D:FavoriteOrder()) == "A,B,C", "new favorites A-Z")
D:MoveFavorite("C", 1);        assert(names(D:FavoriteOrder()) == "C,A,B")
ns.db.favorites.D = true;      assert(names(D:FavoriteOrder()) == "C,A,B,D", "new one at the end")
ns.db.favorites.A = nil;       assert(names(D:FavoriteOrder()) == "C,B,D", "removed one forgotten")
print("order test passed")
