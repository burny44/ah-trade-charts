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

-- deleted entries can be restored: the partly deleted Gromsblood (15 of 60)
-- and a fully deleted entry
L:AddBuy("Blindweed", 5, 10000)
local bw = L:DB().entries[#L:DB().entries]
L:Delete(bw.id)
assert(#L:Deleted() == 2, "partly deleted Gromsblood + deleted Blindweed")
assert(L:DeletedQty(L:Get(1)) == 15 and L:DeletedQty(bw) == 5)
ns.LogView:Show(ns.LogView.DELETED)
show("deleted view:")
for _, r in ipairs(logRows()) do rawget(r, "_OnClick")(r) end
S.click("Restore ticked")
assert(#L:Deleted() == 0, "all restored")
assert(L:Get(1).qty == 60 and L:Get(1).total == 60 * 3500, "Gromsblood back to 60")
assert(not bw.deleted and bw.qty == 5)
assert(L:Summary(tr).spentAH == 45 * 3500 + 1500, "trade untouched by restore")
ns.LogView:Show(nil)
show("general log after restore:")
print("restore test passed")

-- deleted entries are forgotten after 30 days (sales only once their mail expired)
local now = time()
L:AddBuy("Sungrass", 4, 4000)
local sg = L:DB().entries[#L:DB().entries]
L:AddSale("Elixir", 2, 10000, 500, 50, now + 40 * 86400)
local sale = L:DB().entries[#L:DB().entries]
L:Delete(sg.id); L:Delete(sale.id)
L:DeleteUnassigned(1) -- the 15 unused Gromsblood again
L:PurgeDeleted(now + 10 * 86400)
assert(#L:Deleted() == 3, "still restorable after 10 days")
L:PurgeDeleted(now + 31 * 86400)
assert(not L:Get(sg.id), "deleted purchase gone after 30 days")
assert(L:Get(sale.id), "sale kept while its mail could still be there")
assert(L:Get(1).qty == 45 and L:DeletedQty(L:Get(1)) == 0, "partial delete forgotten, trade part kept")
L:PurgeDeleted(now + 41 * 86400)
assert(not L:Get(sale.id), "sale gone after its mail expired")
assert(L:Summary(tr).spentAH == 45 * 3500 + 1500, "trade untouched by purge")
print("purge test passed")

-- "AH now" column: main log only, green above break-even, red below;
-- only main-log items are sent to the AH refresh
local queued = {}
ns.Refresh.Queue = function(_, names) for _, n in ipairs(names) do queued[n] = true end return 0 end
local h = ns.Data:GetHouse(ns.UI:GetViewKey(), true)
ns.Data:AddPoint(h, "Gromsblood", time(), 4000, 4000, 100, 5)  -- break-even 3684 -> green
ns.Data:AddPoint(h, "Blindweed", time(), 1500, 1500, 100, 5)   -- paid 2000 each -> red
L:AddBuy("Gromsblood", 10, 35000) -- 3500 each, break-even 3684
ns.LogView:Show(nil)
local now = {}
for _, r in ipairs(logRows()) do local c = rawget(r, "data").cols; now[c[3]] = c[8] end
print("AH now: Gromsblood " .. tostring(now.Gromsblood) .. ", Blindweed " .. tostring(now.Blindweed))
assert(now.Gromsblood:find("44ff44") and now.Gromsblood:find("4000c"), "green, above break-even")
assert(now.Blindweed:find("ff6666") and now.Blindweed:find("1500c"), "red, below break-even")
assert(queued.Gromsblood and queued.Blindweed, "main log items refreshed")
queued = {}
ns.LogView:Show(tr)
assert(next(queued) == nil, "a trade doesn't refresh anything")
for _, r in ipairs(logRows()) do assert(rawget(r, "data").cols[8] == "", "no AH now column in trades") end
print("AH now test passed")
