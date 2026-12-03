local _, ns = ...

-- Trade log (account wide, shared by all characters).
--  * Purchases: logged automatically, ONLY when bought through our buy window.
--  * Sales: logged automatically from "Auction successful" mails (the mail
--    invoice is the only place the game gives the exact sale price). Read
--    when you open the mailbox; each sale is logged once.
--  * Trades: you group log entries by hand (partial amounts allowed) and add
--    vendor items; the trade shows spent / received / profit.
--
-- AHTradeChartsDB.ledger = {
--   nextId = n,
--   entries = { { id, t, kind = "buy"|"sell", name, qty, total, unit, char,
--                 gross, cut, deposit, expires, deleted }, ... },
--   trades  = { { id, name, created, parts = { { entry = id, qty = n } },
--                 vendor = { { name, qty, unit } } }, ... },
-- }
-- total: copper paid (buy) or received after the AH cut (sell).

local Ledger = {}
ns.Ledger = Ledger

local SALE_MATCH_SECONDS = 600 -- same sale seen again in the mailbox
local KEEP_DELETED = 30 * 86400 -- deleted entries can be restored this long

function Ledger:DB()
  local d = ns.db.ledger
  if not d then
    d = { nextId = 1, entries = {}, trades = {} }
    ns.db.ledger = d
  end
  return d
end

local function NewId()
  local d = Ledger:DB()
  local id = d.nextId
  d.nextId = id + 1
  return id
end

local function Changed() ns:Fire("LEDGER_CHANGED") end

---------------------------------------------------------------------------
-- Entries
---------------------------------------------------------------------------
function Ledger:AddBuy(name, qty, total, itemID)
  if not (name and qty and qty > 0 and total) then return end
  table.insert(self:DB().entries, {
    id = NewId(), t = time(), kind = "buy", name = name, qty = qty,
    total = total, unit = total / qty, itemID = itemID,
    char = UnitName("player"), ah = ns.Capture.currentKey,
  })
  Changed()
end

function Ledger:AddSale(name, qty, gross, cut, deposit, expires)
  local received = gross - (cut or 0)
  table.insert(self:DB().entries, {
    id = NewId(), t = time(), kind = "sell", name = name, qty = qty, origQty = qty,
    gross = gross, cut = cut or 0, deposit = deposit or 0,
    total = received, unit = received / qty, expires = expires,
    char = UnitName("player"),
  })
  Changed()
end

function Ledger:Get(id)
  for _, e in ipairs(self:DB().entries) do
    if e.id == id then return e end
  end
end

-- Newest first, without deleted ones. filter: optional name substring.
function Ledger:Entries(filter)
  filter = filter and filter ~= "" and filter:lower() or nil
  local out = {}
  for _, e in ipairs(self:DB().entries) do
    if not e.deleted and (not filter or e.name:lower():find(filter, 1, true)) then
      table.insert(out, e)
    end
  end
  table.sort(out, function(a, b) return a.t > b.t end)
  return out
end

-- How much of an entry is already used in trades.
function Ledger:Used(id)
  local used = 0
  for _, tr in ipairs(self:DB().trades) do
    for _, p in ipairs(tr.parts) do
      if p.entry == id then used = used + p.qty end
    end
  end
  return used
end

function Ledger:Remaining(e)
  return math.max(0, e.qty - self:Used(e.id))
end

-- Entries (or parts of them) not in any trade yet - what the general log shows.
function Ledger:Unassigned(filter)
  local out = {}
  for _, e in ipairs(self:Entries(filter)) do
    if self:Remaining(e) > 0 then out[#out + 1] = e end
  end
  return out
end

-- Delete what's not in a trade: the whole entry if unused, otherwise just
-- the unused rest (the part inside trades stays as it is).
function Ledger:DeleteUnassigned(id)
  local e = self:Get(id)
  if not e then return end
  local used = self:Used(id)
  if used <= 0 then return self:Delete(id) end
  e.origQty = e.origQty or e.qty
  e.qty = used
  e.total = e.unit * used
  e.deletedAt = time()
  Changed()
end

function Ledger:TradesUsing(id)
  local names = {}
  for _, tr in ipairs(self:DB().trades) do
    for _, p in ipairs(tr.parts) do
      if p.entry == id then table.insert(names, tr.name) break end
    end
  end
  return names
end

-- Deleted entries are kept as hidden markers, so a deleted sale isn't
-- logged again the next time the mailbox is opened.
function Ledger:Delete(id)
  local e = self:Get(id)
  if not e then return end
  e.deleted = true
  e.deletedAt = time()
  for _, tr in ipairs(self:DB().trades) do
    for i = #tr.parts, 1, -1 do
      if tr.parts[i].entry == id then table.remove(tr.parts, i) end
    end
  end
  Changed()
end

-- How much of an entry was deleted: all of it, or the unused rest that
-- DeleteUnassigned cut off (origQty keeps the original amount).
function Ledger:DeletedQty(e)
  local orig = e.origQty or e.qty
  if e.deleted then return orig end
  return math.max(0, orig - e.qty)
end

-- Deleted entries (whole or partly), newest first.
function Ledger:Deleted(filter)
  filter = filter and filter ~= "" and filter:lower() or nil
  local out = {}
  for _, e in ipairs(self:DB().entries) do
    if self:DeletedQty(e) > 0 and (not filter or e.name:lower():find(filter, 1, true)) then
      out[#out + 1] = e
    end
  end
  table.sort(out, function(a, b) return a.t > b.t end)
  return out
end

-- Bring a deleted entry back with its full original amount. What it had
-- in trades when it was deleted isn't put back (add it again by hand).
function Ledger:Restore(id)
  local e = self:Get(id)
  if not e then return end
  e.deleted = nil
  e.deletedAt = nil
  if e.origQty and e.origQty > e.qty then
    e.qty = e.origQty
    e.total = e.unit * e.qty
  end
  Changed()
end

-- Forget deleted entries for good after KEEP_DELETED. A deleted sale is
-- kept at least until its mail has expired, or it would be logged again.
function Ledger:PurgeDeleted(now)
  now = now or time()
  local entries = self:DB().entries
  for i = #entries, 1, -1 do
    local e = entries[i]
    if self:DeletedQty(e) > 0 then
      e.deletedAt = e.deletedAt or now -- deleted before this was tracked
      if now - e.deletedAt >= KEEP_DELETED and not (e.expires and e.expires > now) then
        if e.deleted then
          table.remove(entries, i)
        else -- partly deleted: keep the part in trades, forget the rest
          e.origQty = e.kind == "sell" and e.qty or nil
          e.deletedAt = nil
        end
      end
    end
  end
end

---------------------------------------------------------------------------
-- Trades
---------------------------------------------------------------------------
function Ledger:Trades()
  return self:DB().trades
end

function Ledger:CreateTrade(name)
  local tr = { id = NewId(), name = name, created = time(), parts = {}, vendor = {} }
  table.insert(self:DB().trades, tr)
  Changed()
  return tr
end

function Ledger:RenameTrade(tr, name)
  tr.name = name
  Changed()
end

function Ledger:DeleteTrade(tr)
  local trades = self:DB().trades
  for i, other in ipairs(trades) do
    if other == tr then table.remove(trades, i) break end
  end
  Changed()
end

-- Add qty of an entry (capped at what's left). Returns the amount added.
function Ledger:AddPart(tr, id, qty)
  local e = self:Get(id)
  if not e or e.deleted then return 0 end
  qty = math.min(qty or e.qty, self:Remaining(e))
  if qty <= 0 then return 0 end
  for _, p in ipairs(tr.parts) do
    if p.entry == id then
      p.qty = p.qty + qty
      Changed()
      return qty
    end
  end
  table.insert(tr.parts, { entry = id, qty = qty })
  Changed()
  return qty
end

function Ledger:RemovePart(tr, index)
  table.remove(tr.parts, index)
  Changed()
end

function Ledger:AddVendor(tr, name, qty, unit)
  table.insert(tr.vendor, { name = name, qty = qty, unit = unit })
  Changed()
end

function Ledger:RemoveVendor(tr, index)
  table.remove(tr.vendor, index)
  Changed()
end

-- Spent (AH purchases + vendor), received (sales after AH cut), profit.
function Ledger:Summary(tr)
  local spentAH, spentVendor, received, deposits = 0, 0, 0, 0
  for _, p in ipairs(tr.parts) do
    local e = self:Get(p.entry)
    if e then
      local amount = e.unit * p.qty
      if e.kind == "buy" then
        spentAH = spentAH + amount
      else
        received = received + amount
      end
    end
  end
  for _, v in ipairs(tr.vendor) do spentVendor = spentVendor + v.qty * v.unit end
  local spent = spentAH + spentVendor
  return {
    spent = spent, spentAH = spentAH, spentVendor = spentVendor,
    received = received, profit = received - spent,
    margin = spent > 0 and (received - spent) / spent * 100 or nil,
  }
end

---------------------------------------------------------------------------
-- Sales from the mailbox
---------------------------------------------------------------------------
local function KnownSale(name, gross, qty, expires)
  for _, e in ipairs(Ledger:DB().entries) do
    if e.kind == "sell" and e.name == name and e.gross == gross and (e.origQty or e.qty) == qty
      and e.expires and math.abs(e.expires - expires) < SALE_MATCH_SECONDS then
      return true
    end
  end
  return false
end

function Ledger:ScanMail()
  if not (GetInboxNumItems and GetInboxInvoiceInfo and GetInboxHeaderInfo) then return end
  local now = time()
  local added = 0
  for i = 1, GetInboxNumItems() do
    local invoiceType, itemName, _, bid, _, deposit, consignment = GetInboxInvoiceInfo(i)
    if invoiceType == "seller" and itemName and bid and bid > 0 then
      local _, _, _, subject, _, _, daysLeft = GetInboxHeaderInfo(i)
      -- "Auction successful: Gromsblood (5)"
      local qty = tonumber(subject and subject:match("%((%d+)%)%s*$")) or 1
      -- when the mail expires is fixed, so it identifies this sale
      local expires = math.floor(now + (daysLeft or 0) * 86400)
      if not KnownSale(itemName, bid, qty, expires) then
        self:AddSale(itemName, qty, bid, consignment, deposit, expires)
        added = added + 1
      end
    end
  end
  if added > 0 then
    ns.Print(("logged %d sale%s from your mailbox (see the Log tab)."):format(added, added == 1 and "" or "s"))
  end
end

ns:On("MAIL_INBOX_UPDATE", function()
  if ns.db then Ledger:ScanMail() end
end)
