-- Drag & drop and move up/down in the Favorites tab.
-- Run from the repo root: lua tests/drag_test.lua
local S = dofile("tests/wow_stub.lua")
local ns = S.load({ "Data.lua", "Chart.lua", "MainFrame.lua", "Ledger.lua", "LogView.lua" })
ns.db = { settings = { minimap = {} }, favorites = { Linen = true, Silk = true, Wool = true }, houses = {}, groups = {} }
local h = ns.Data:GetHouse("PvE - Horde", true)
for _, n in ipairs({ "Elixir", "Gromsblood", "Blindweed", "Potion", "Linen", "Silk", "Wool" }) do
  ns.Data:AddPoint(h, n, 1764590000, 100, 100, 1, 0, 1)
end
ns.db.lastView = "PvE - Horde"
local gE = ns.Data:CreateGroup("Elixir", { "Elixir", "Gromsblood", "Blindweed" })
local gP = ns.Data:CreateGroup("Potion", { "Potion" })
ns.UI:Show()
S.click("Favorites")

local function order()
  local out = {}
  for _, r in ipairs(S.rows()) do
    local e = rawget(r, "entry")
    out[#out + 1] = e.kind == "group" and ("[" .. e.group.name .. "]") or e.kind == "label" and "--" or e.name
  end
  return table.concat(out, " ")
end
-- rows are stacked top to bottom: give each a y so "before/after" works
local function layout()
  for i, r in ipairs(S.rows()) do rawset(r, "_cy", -i * 30) end
end
-- drag row A and drop it on row B, in the upper ("before") or lower half
local function drag(a, b, half)
  layout()
  rawget(a, "_OnDragStart")(a)
  for _, r in ipairs(S.rows()) do rawset(r, "_over", r == b) end
  S.cursorY = rawget(b, "_cy") + (half == "after" and -5 or 5)
  rawget(a, "_OnDragStop")(a)
  for _, r in ipairs(S.rows()) do rawset(r, "_over", false) end
end
local function row(kind, name)
  return S.rowFor(function(e)
    return e.kind == kind and ((e.group and e.kind == "group" and e.group.name == name) or e.name == name)
  end)
end

print("start:          " .. order())
drag(row("group", "Potion"), row("group", "Elixir"), "before")
print("Potion up:      " .. order())
assert(ns.Data:Groups()[1] == gP, "group moved to the top")

drag(row("item", "Blindweed"), row("item", "Gromsblood"), "before")
print("Blindweed up:   " .. order())
assert(table.concat(gE.items, ",") == "Elixir,Blindweed,Gromsblood")

drag(row("item", "Wool"), row("item", "Linen"), "before")
print("Wool first:     " .. order())
assert(ns.Data:FavoriteOrder()[1] == "Wool")

drag(row("item", "Silk"), row("group", "Potion"), "after")
print("Silk -> Potion: " .. order())
assert(ns.Data:GroupContains(gP, "Silk"), "favorite dropped on a group is added to it")

print("drag test passed")
