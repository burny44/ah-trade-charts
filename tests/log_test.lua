-- Trade log: amounts asked only for entries of more than 1, the general log
-- shows only what isn't in a trade, deleting only removes the unused rest.
-- Run from the repo root: lua tests/log_test.lua
local S = dofile("tests/wow_stub.lua")
local ns = S.load({ "Data.lua", "Chart.lua", "MainFrame.lua", "Ledger.lua", "LogView.lua" })
ns.db = { settings = { minimap = {} }, favorites = {}, houses = {}, groups = {} }
local L = ns.Ledger
L:AddBuy("Gromsblood", 60, 60 * 3500)
L:AddSale("Major Frenzy Potion", 1, 20000, 1000, 300, 1767000000)
L:AddBuy("Imbued Vial", 1, 1500)
ns.UI:Show()
S.click("Log")
local tr = L:CreateTrade("Frenzy week 1")

local prompts = {}
ns.UI.Prompt = function(_, title, default, fn) prompts[#prompts + 1] = title; print("  prompt: " .. title .. "  [" .. default .. "]"); fn("45") end
local menu
ns.UI.ShowMenu = function(_, entries) menu = entries end

local function logRows()
  local out = {}
  for _, f in ipairs(S.created) do
    local d = rawget(f, "data")
    if d and rawget(f, "_shown") ~= false then out[#out + 1] = f end
  end
  return out
end
local function show(label)
  print(label)
  for _, r in ipairs(logRows()) do
    local c = rawget(r, "data").cols
    print(("   %-22s qty %-3s total %-10s %s"):format(c[3], c[4], c[6], c[7]))
  end
end

ns.LogView:Show(nil)
show("general log before:")
for _, r in ipairs(logRows()) do rawget(r, "_OnClick")(r) end -- tick all three
S.click("Add to trade...")
for _, e in ipairs(menu) do if e.text == tr.name then e.func() end end
assert(#prompts == 1 and prompts[1]:find("Gromsblood"), "only the 60x entry asks")
local s = L:Summary(tr)
assert(s.spentAH == 45 * 3500 + 1500 and s.received == 19000, "45 Gromsblood + vial + sale in the trade")

ns.LogView:Show(nil)
show("general log after:")
local rows = logRows()
assert(#rows == 1 and rawget(rows[1], "data").cols[4] == "15", "only the 15 unused Gromsblood are left")

-- delete the unused 15: the 45 in the trade must stay
rawget(rows[1], "_OnClick")(rows[1])
S.click("Delete ticked")
assert(#L:Unassigned() == 0, "nothing unassigned left")
assert(L:Summary(tr).spentAH == 45 * 3500 + 1500, "trade untouched")
local grom = L:Get(1)
assert(grom.qty == 45 and not grom.deleted, "entry shrunk to what the trade uses")
ns.LogView:Show(nil)
show("general log after deleting the rest:")
print("log test passed")

-- break-even column: paid 3500 each -> 3500 / 0.95 = 3684.2 -> 3684c
ns.LogView:Show(tr)
local found
for _, r in ipairs(logRows()) do
  local c = rawget(r, "data").cols
  if c[3] == "Gromsblood" then found = c[7] end
end
print("break-even Gromsblood: " .. tostring(found))
assert(found and found:find("3684c"), "3500 / 0.95")
assert(math.abs(ns.Data:BreakEven(3500, 0.15) - 4117.6) < 0.1, "goblin AH 15%")
assert(ns.Data:CutFor("PvE - Neutral") == 0.15 and ns.Data:CutFor({ house = "Horde" }) == 0.05)
print("break-even test passed")
