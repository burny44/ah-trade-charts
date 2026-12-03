-- Sales from the mailbox: logged once, and not logged again after the
-- unused part was deleted. Run from the repo root: lua tests/mail_test.lua
local handlers = {}
local ns = { Print = function() end, Capture = {} }
function ns:On(e, fn) handlers[e] = fn end
function ns:Fire() end
local now = 1765000000
time = function() return now end
UnitName = function() return "Tester" end
assert(loadfile("AHTradeCharts/Ledger.lua"))("x", ns)
ns.db = {}
local L = ns.Ledger
local mail = { "seller", "Major Frenzy Potion", "Buyer", 5 * 20000, 0, 300, 5000 }
GetInboxNumItems = function() return 1 end
GetInboxInvoiceInfo = function() return table.unpack(mail) end
local days = 29.9
GetInboxHeaderInfo = function() return nil, nil, "Auction House", "Auction successful: Major Frenzy Potion (5)", 0, 0, days end
handlers.MAIL_INBOX_UPDATE()
assert(#L:Entries() == 1 and L:Entries()[1].qty == 5)
local tr = L:CreateTrade("t")
L:AddPart(tr, L:Entries()[1].id, 3)
L:DeleteUnassigned(L:Entries()[1].id)           -- drop the 2 unused potions
assert(L:Entries()[1].qty == 3, "kept the 3 in the trade")
now = now + 600; days = days - 600 / 86400
handlers.MAIL_INBOX_UPDATE()                    -- same mail still in the mailbox
assert(#L:Entries() == 1, "not logged again")
print("mail test passed")
