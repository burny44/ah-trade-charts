local _, ns = ...

-- Right-hand side of the window in the "Log" tab:
--  * "All log entries": every purchase (via our buy window) and sale (from the
--    mailbox). Tick entries, then "Add to trade..." or "Delete".
--  * A trade: its summary (spent / received / profit) and its parts, plus
--    vendor items you add by hand.

local LogView = {}
ns.LogView = LogView

local ROW_H = 18
local COLS = { -- x offset, width (nil = up to the right edge), justify
  { 24, 76, "LEFT" },   -- date
  { 102, 32, "LEFT" },  -- type
  { 136, 100, "LEFT" }, -- item
  { 238, 26, "RIGHT" }, -- qty
  { 266, 58, "RIGHT" }, -- each
  { 326, 66, "RIGHT" }, -- total
  { 394, 64, "RIGHT" }, -- break-even sell price (purchases)
  { 462, 64, "RIGHT" }, -- lowest AH price now (main log only)
  { 532, 170, "LEFT" }, -- note
}
local HEADERS = { "Date", "Type", "Item", "Qty", "Each", "Total", "Break-even", "AH now", "" }
local CELLS_X = 22 -- columns start right of the tick box and scroll sideways
local CONTENT_W = 532 + 170 - CELLS_X


local panel
local rowsData = {}
local checked = {}
local offset = 0
local hoffset = 0 -- horizontal scroll, pixels
local current -- nil = all entries, or a trade
local showDeleted -- the "Deleted entries" view
LogView.DELETED = {} -- pass to Show() for the deleted entries view

local function Money(c) return ns.FormatMoney(math.floor((c or 0) + 0.5)) end
local function Signed(c) return ns.SignedMoney(c) end

-- sell at least this much per item to get your money back after the 5% cut
local function BreakEvenCol(e)
  if e.kind ~= "buy" then return "" end
  return "|cffffd100" .. Money(ns.Data:BreakEven(e.unit)) .. "|r"
end

-- Lowest buyout in the viewed AH right now, from the last scan or refresh.
local function NowPrice(name)
  local h = ns.Data:GetHouse(ns.UI:GetViewKey())
  local pt = ns.Data:GetLastPoint(h, name)
  return pt and pt.min, pt and pt.t
end

-- purchases: green if selling at today's price beats break-even, red if not
local function NowCol(e)
  local now = NowPrice(e.name)
  if not now then return "|cff666666-|r" end
  if e.kind ~= "buy" then return Money(now) end
  local be = ns.Data:BreakEven(e.unit, ns.Data:CutFor(ns.UI:GetViewKey()))
  return (now >= be and "|cff44ff44" or "|cffff6666") .. Money(now) .. "|r"
end

local function VisibleRows()
  return math.max(1, math.floor(panel.table:GetHeight() / ROW_H))
end

local function CheckedIDs()
  local out = {}
  for _, r in ipairs(rowsData) do
    if checked[r.key] then table.insert(out, r) end
  end
  return out
end

---------------------------------------------------------------------------
-- Rows
---------------------------------------------------------------------------
-- General log row: only the part of the entry that isn't in a trade yet.
local function EntryRow(e)
  local used = ns.Ledger:Used(e.id)
  local left = e.qty - used
  local note
  if used > 0 then
    note = ("|cff888888%d in %s|r"):format(used, table.concat(ns.Ledger:TradesUsing(e.id), ", "))
  else
    note = e.char and ("|cff888888" .. e.char .. "|r") or ""
  end
  local buy = e.kind == "buy"
  local value = e.unit * left
  return {
    key = "e" .. e.id, entry = e,
    cols = {
      date("%d %b %H:%M", e.t),
      buy and "|cffff6666Buy|r" or "|cff44ff44Sale|r",
      e.name, tostring(left), Money(e.unit),
      buy and ("|cffff6666" .. "-|r" .. Money(value)) or ("|cff44ff44+|r" .. Money(value)),
      BreakEvenCol(e),
      NowCol(e),
      note,
    },
  }
end

-- Deleted entries view: what was deleted and can be restored.
local function DeletedRow(e)
  local buy = e.kind == "buy"
  local n = ns.Ledger:DeletedQty(e)
  return {
    key = "d" .. e.id, entry = e,
    cols = {
      date("%d %b %H:%M", e.t),
      buy and "|cffff6666Buy|r" or "|cff44ff44Sale|r",
      e.name, tostring(n), Money(e.unit),
      "|cff888888" .. Money(e.unit * n) .. "|r",
      BreakEvenCol(e),
      "",
      e.deleted and "|cff888888deleted|r" or ("|cff888888rest deleted (%d kept)|r"):format(e.qty),
    },
  }
end

local function TradeRows(tr)
  local out = {}
  for i, p in ipairs(tr.parts) do
    local e = ns.Ledger:Get(p.entry)
    if e then
      local buy = e.kind == "buy"
      local amount = e.unit * p.qty
      table.insert(out, {
        key = "p" .. i, partIndex = i,
        cols = {
          date("%d %b %H:%M", e.t),
          buy and "|cffff6666Buy|r" or "|cff44ff44Sale|r",
          e.name, p.qty < e.qty and (p.qty .. "/" .. e.qty) or tostring(p.qty), Money(e.unit),
          buy and ("|cffff6666-|r" .. Money(amount)) or ("|cff44ff44+|r" .. Money(amount)),
          BreakEvenCol(e),
          "", "",
        },
      })
    end
  end
  for i, v in ipairs(tr.vendor) do
    table.insert(out, {
      key = "v" .. i, vendorIndex = i,
      cols = { "", "|cff88ccffVendor|r", v.name, tostring(v.qty), Money(v.unit),
        "|cffff6666-|r" .. Money(v.unit * v.qty), "|cffffd100" .. Money(ns.Data:BreakEven(v.unit)) .. "|r", "", "" },
    })
  end
  return out
end

local function RenderRows()
  local visible = VisibleRows()
  local maxOffset = math.max(0, #rowsData - visible)
  offset = math.max(0, math.min(offset, maxOffset))
  local maxH = math.max(0, CONTENT_W - (panel.table:GetWidth() - CELLS_X))
  hoffset = math.max(0, math.min(hoffset, maxH))
  panel.hbar:SetShown(maxH > 0)
  if maxH > 0 then
    panel.hbar:SetMinMaxValues(0, maxH)
    panel.hbar:SetValue(hoffset)
  end
  panel.headers:SetPoint("BOTTOMLEFT", panel.headerClip, "BOTTOMLEFT", -hoffset, 0)
  for i, row in ipairs(panel.rows) do
    local r = rowsData[offset + i]
    row.cells:SetPoint("TOPLEFT", row, "TOPLEFT", CELLS_X - hoffset, 0)
    if r and i <= visible then
      row.data = r
      for c, fs in ipairs(row.cols) do fs:SetText(r.cols[c] or "") end
      row.check:SetChecked(checked[r.key] and true or false)
      row:Show()
      row.cells:Show()
    else
      row.data = nil
      row:Hide()
      row.cells:Hide()
    end
  end
  panel.empty:SetShown(#rowsData == 0)
  if #rowsData == 0 and not current and not showDeleted and ns.UI:SearchText() ~= "" and #ns.Ledger:Unassigned() > 0 then
    panel.empty:SetText(("No log entries match \"%s\".\n\nClear the search box at the top left to see all %d entries."):format(
      ns.UI:SearchText(), #ns.Ledger:Unassigned()))
  end
  panel.scrollInfo:SetText(#rowsData > visible and ("%d-%d of %d (mouse wheel; Shift + wheel scrolls sideways)"):format(
    offset + 1, math.min(offset + visible, #rowsData), #rowsData) or "")
end

---------------------------------------------------------------------------
-- Header + buttons per mode
---------------------------------------------------------------------------
function LogView:Refresh()
  if not panel or not panel:IsShown() then return end
  -- a deleted trade can't stay selected
  if current then
    local found = false
    for _, tr in ipairs(ns.Ledger:Trades()) do if tr == current then found = true end end
    if not found then current = nil end
  end
  if showDeleted then
    local list = ns.Ledger:Deleted(ns.UI:SearchText())
    panel.title:SetText("Deleted entries")
    panel.big:SetText("")
    panel.summary:SetText(("%d deleted. Tick the ones you want back and click \"Restore ticked\"."):format(#list))
    rowsData = {}
    for _, e in ipairs(list) do table.insert(rowsData, DeletedRow(e)) end
    panel.empty:SetText("Nothing deleted.")
    panel.btnA:Hide()
    panel.btnB:SetText("Restore ticked")
  elseif current then
    local s = ns.Ledger:Summary(current)
    panel.title:SetText(current.name)
    panel.big:SetText(Signed(s.profit))
    panel.summary:SetText(("Spent %s  (AH %s + vendor %s)     Received %s  (after AH cut)%s"):format(
      Money(s.spent), Money(s.spentAH), Money(s.spentVendor), Money(s.received),
      s.margin and ("     margin %+.0f%%"):format(s.margin) or ""))
    rowsData = TradeRows(current)
    panel.empty:SetText("Nothing in this trade yet.\n\nGo to \"All log entries\", tick purchases and sales, then \"Add to trade...\".\nVendor items: \"Add vendor item...\" above.")
    panel.btnA:SetText("Add vendor item...")
    panel.btnB:SetText("Remove ticked")
  else
    -- only what isn't in a trade yet; entries in trades are shown inside their trade
    local entries = ns.Ledger:Unassigned(ns.UI:SearchText())
    panel.title:SetText("All log entries")
    panel.big:SetText("")
    local spent, received = 0, 0
    for _, e in ipairs(entries) do
      local value = e.unit * ns.Ledger:Remaining(e)
      if e.kind == "buy" then spent = spent + value else received = received + value end
    end
    local search = ns.UI:SearchText()
    local inTrades = #ns.Ledger:Entries() - #ns.Ledger:Unassigned()
    panel.summary:SetText(("%d not in a trade%s%s     bought %s     sold %s (after AH cut)"):format(
      #entries, inTrades > 0 and (" |cff888888(" .. inTrades .. " fully in trades)|r") or "",
      search ~= "" and (" |cffffd100(filtered by \"" .. search .. "\")|r") or "", Money(spent), Money(received)))
    rowsData = {}
    for _, e in ipairs(entries) do table.insert(rowsData, EntryRow(e)) end
    -- keep "AH now" fresh: re-search these items while the AH is open
    -- (each item at most every few minutes; trades and deleted ones aren't)
    if ns.Refresh:Available() then
      local names, seen = {}, {}
      for _, e in ipairs(entries) do
        if not seen[e.name] then seen[e.name] = true; names[#names + 1] = e.name end
      end
      ns.Refresh:Queue(names)
    end
    if #ns.Ledger:Entries() > 0 then
      panel.empty:SetText("Everything is in trades.\n\nOpen a trade on the left to see its entries.")
    else
      panel.empty:SetText("No log entries yet.\n\nPurchases made with this addon's Buy window are logged automatically.\nSales are logged when you open your mailbox and the \"Auction successful\" mail is there.")
    end
    panel.btnA:SetText("Add to trade...")
    panel.btnB:SetText("Delete ticked")
  end
  RenderRows()
end

function LogView:Show(trade)
  local deleted = trade == LogView.DELETED
  if deleted then trade = nil end
  if current ~= trade or showDeleted ~= deleted then wipe(checked); offset = 0 end
  current, showDeleted = trade, deleted
  panel.btnA:SetShown(not deleted)
  panel:Show()
  self:Refresh()
end

function LogView:Hide()
  if panel then panel:Hide() end
end

function LogView:Current() return showDeleted and LogView.DELETED or current end

---------------------------------------------------------------------------
-- Actions
---------------------------------------------------------------------------
-- Add the ticked entries to a trade, one after another: an entry with just
-- one item is added directly, otherwise you're asked how many.
local function AddTicked(tr)
  local queue = {}
  for _, r in ipairs(CheckedIDs()) do
    if ns.Ledger:Remaining(r.entry) > 0 then queue[#queue + 1] = r.entry end
  end
  wipe(checked)
  if #queue == 0 then return ns.Print("nothing left to add - those are already in trades.") end
  local function NextEntry()
    local e = table.remove(queue, 1)
    if not e then return end
    local left = ns.Ledger:Remaining(e)
    if left <= 1 then
      ns.Ledger:AddPart(tr, e.id, left)
      return NextEntry()
    end
    local verb = e.kind == "buy" and "bought" or "sold"
    ns.UI:Prompt(("How many %s (%s) to add to %s? (%d available)"):format(e.name, verb, tr.name, left),
      tostring(left), function(text)
        local n = tonumber(text)
        if n and n > 0 then
          ns.Ledger:AddPart(tr, e.id, math.min(math.floor(n), left))
        else
          ns.Print("not a number - skipped " .. e.name .. ".")
        end
        NextEntry()
      end)
  end
  NextEntry()
end

local function AddToTradeMenu()
  if #CheckedIDs() == 0 then return ns.Print("tick one or more entries first.") end
  local entries = { { text = "Add ticked entries to:", title = true } }
  table.insert(entries, { text = "New trade...", func = function()
    ns.UI:Prompt("Name of the new trade", "", function(name)
      AddTicked(ns.Ledger:CreateTrade(name))
    end)
  end })
  local trades = ns.Ledger:Trades()
  for i = #trades, math.max(1, #trades - 14), -1 do -- newest 15
    local tr = trades[i]
    table.insert(entries, { text = tr.name, func = function() AddTicked(tr) end })
  end
  table.insert(entries, { text = "|cff888888Cancel|r" })
  ns.UI:ShowMenu(entries)
end

-- vendor price already known from a recipe group, if any
local function KnownVendorPrice(name)
  for _, g in ipairs(ns.Data:Groups()) do
    local f = ns.Data:GetFixed(g, name)
    if f then return f.price end
  end
end

local function StripColors(s) return (s:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")) end

local function AddVendor()
  local tr = current
  ns.UI:Prompt("Vendor item name (or Shift-click the item)", "", function(name)
    local known = KnownVendorPrice(name)
    ns.UI:Prompt("How many, and the price of one? e.g. 20 x 1s 25c",
      known and ("1 x " .. StripColors(ns.FormatMoney(known))) or "", function(text)
        local qty, price = text:match("^%s*(%d+)%s*[xX%*]%s*(.+)$")
        local copper = ns.ParseMoney(price)
        if not (tonumber(qty) and copper) then
          return ns.Print("couldn't read that - use e.g. 20 x 1s 25c.")
        end
        ns.Ledger:AddVendor(tr, name, tonumber(qty), copper)
      end)
  end, true)
end

local function ButtonA()
  if current then AddVendor() else AddToTradeMenu() end
end

local function ButtonB()
  local picked = CheckedIDs()
  if #picked == 0 then return ns.Print("tick one or more entries first.") end
  if showDeleted then
    for _, r in ipairs(picked) do ns.Ledger:Restore(r.entry.id) end
    ns.Print(("restored %d log entr%s."):format(#picked, #picked == 1 and "y" or "ies"))
  elseif current then
    -- remove from the end so indexes stay valid
    local vendors, parts = {}, {}
    for _, r in ipairs(picked) do
      if r.vendorIndex then table.insert(vendors, r.vendorIndex) else table.insert(parts, r.partIndex) end
    end
    table.sort(vendors, function(a, b) return a > b end)
    table.sort(parts, function(a, b) return a > b end)
    for _, i in ipairs(vendors) do ns.Ledger:RemoveVendor(current, i) end
    for _, i in ipairs(parts) do ns.Ledger:RemovePart(current, i) end
  else
    for _, r in ipairs(picked) do ns.Ledger:DeleteUnassigned(r.entry.id) end
    ns.Debug(("deleted %d log entr%s."):format(#picked, #picked == 1 and "y" or "ies"))
  end
  wipe(checked)
end

---------------------------------------------------------------------------
-- Frame
---------------------------------------------------------------------------
function LogView:Create(parent)
  panel = CreateFrame("Frame", nil, parent)
  panel:Hide()

  panel.title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  panel.title:SetPoint("TOPLEFT", 4, -4)
  panel.big = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
  panel.big:SetPoint("LEFT", panel.title, "RIGHT", 12, 0)
  panel.summary = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  panel.summary:SetPoint("TOPLEFT", panel.title, "BOTTOMLEFT", 0, -8)
  panel.summary:SetPoint("RIGHT", panel, "RIGHT", 0, 0)
  panel.summary:SetJustifyH("LEFT")
  panel.summary:SetWordWrap(false)

  local function Btn(text, w)
    local b = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    b:SetSize(w, 20)
    b:SetText(text)
    return b
  end
  panel.btnB = Btn("Delete ticked", 110)
  panel.btnB:SetPoint("TOPRIGHT", 0, -2)
  panel.btnB:SetScript("OnClick", ButtonB)
  panel.btnA = Btn("Add to trade...", 120)
  panel.btnA:SetPoint("RIGHT", panel.btnB, "LEFT", -4, 0)
  panel.btnA:SetScript("OnClick", ButtonA)

  -- table
  local tbl = CreateFrame("Frame", nil, panel, "BackdropTemplate")
  tbl:SetPoint("TOPLEFT", 0, -64)
  tbl:SetPoint("BOTTOMRIGHT", 0, 16)
  tbl:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
  tbl:SetBackdropColor(0, 0, 0, 0.45)
  tbl:SetBackdropBorderColor(1, 1, 1, 0.12)
  tbl:EnableMouseWheel(true)
  tbl:SetScript("OnMouseWheel", function(_, delta)
    if IsShiftKeyDown and IsShiftKeyDown() then
      hoffset = hoffset - delta * 60
    else
      offset = offset - delta * 3
    end
    RenderRows()
  end)
  tbl:SetScript("OnSizeChanged", function() if panel:IsShown() then RenderRows() end end)
  panel.table = tbl

  -- Columns sit in clipped strips so they can scroll sideways when the
  -- window is narrower than the table (always the case in the AH tab).
  local headerClip = CreateFrame("Frame", nil, panel)
  headerClip:SetPoint("BOTTOMLEFT", tbl, "TOPLEFT", CELLS_X, 0)
  headerClip:SetPoint("RIGHT", tbl, "RIGHT", 0, 0)
  headerClip:SetHeight(16)
  headerClip:SetClipsChildren(true)
  panel.headerClip = headerClip
  panel.headers = CreateFrame("Frame", nil, headerClip)
  panel.headers:SetSize(CONTENT_W, 16)
  panel.headers:SetPoint("BOTTOMLEFT", 0, 0)
  for c, h in ipairs(HEADERS) do
    local fs = panel.headers:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    fs:SetPoint("BOTTOMLEFT", COLS[c][1] - CELLS_X, 3)
    fs:SetWidth(COLS[c][2])
    fs:SetJustifyH(COLS[c][3])
    fs:SetText(h)
  end

  local clip = CreateFrame("Frame", nil, tbl)
  clip:SetPoint("TOPLEFT", CELLS_X, 0)
  clip:SetPoint("BOTTOMRIGHT", -1, 1)
  clip:SetClipsChildren(true)
  clip:SetFrameLevel(tbl:GetFrameLevel() + 10) -- text above the row highlights

  panel.rows = {}
  for i = 1, 40 do
    local row = CreateFrame("Button", nil, tbl)
    row:SetHeight(ROW_H)
    row:SetPoint("TOPLEFT", 0, -(i - 1) * ROW_H - 2)
    row:SetPoint("RIGHT", tbl, "RIGHT", 0, 0)
    if i % 2 == 0 then
      local zebra = row:CreateTexture(nil, "BACKGROUND")
      zebra:SetAllPoints()
      zebra:SetColorTexture(1, 1, 1, 0.03)
    end
    local hl = row:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 1, 1, 0.07)
    row.check = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
    row.check:SetSize(18, 18)
    row.check:SetPoint("LEFT", 3, 0)
    row.check:SetScript("OnClick", function(self)
      if row.data then checked[row.data.key] = self:GetChecked() and true or nil end
    end)
    -- clicking anywhere on the row toggles the tick too
    row:SetScript("OnClick", function()
      if not row.data then return end
      checked[row.data.key] = not checked[row.data.key] or nil
      row.check:SetChecked(checked[row.data.key] and true or false)
    end)
    row:SetScript("OnEnter", function(self)
      local r = self.data
      if not r then return end
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      local e = r.entry or (r.partIndex and current and ns.Ledger:Get(current.parts[r.partIndex].entry))
      if e then
        GameTooltip:AddLine(("%s %dx %s"):format(e.kind == "buy" and "Bought" or "Sold", e.qty, e.name), 1, 1, 1)
        GameTooltip:AddDoubleLine("When", date("%a %d %b %Y %H:%M", e.t), 0.8, 0.8, 0.8, 1, 1, 1)
        if e.char then GameTooltip:AddDoubleLine("Character", e.char, 0.8, 0.8, 0.8, 1, 1, 1) end
        GameTooltip:AddDoubleLine("Each", Money(e.unit), 0.8, 0.8, 0.8, 1, 1, 1)
        if e.kind == "sell" then
          GameTooltip:AddDoubleLine("Sale price", Money(e.gross), 0.8, 0.8, 0.8, 1, 1, 1)
          GameTooltip:AddDoubleLine("AH cut", "-" .. Money(e.cut), 0.8, 0.8, 0.8, 1, 1, 1)
          GameTooltip:AddDoubleLine("Received", Money(e.total), 0.8, 0.8, 0.8, 1, 1, 1)
        else
          GameTooltip:AddDoubleLine("Paid", Money(e.total), 0.8, 0.8, 0.8, 1, 1, 1)
          GameTooltip:AddLine("Break-even sell price (each):", 1, 0.82, 0)
          GameTooltip:AddDoubleLine("  Horde / Alliance AH (5% cut)", Money(ns.Data:BreakEven(e.unit, ns.Data.AH_CUT)), 0.8, 0.8, 0.8, 1, 1, 1)
          GameTooltip:AddDoubleLine("  goblin AH (15% cut)", Money(ns.Data:BreakEven(e.unit, ns.Data.AH_CUT_NEUTRAL)), 0.8, 0.8, 0.8, 1, 1, 1)
        end
        local now, nowT = NowPrice(e.name)
        if r.cols[8] ~= "" and now then
          GameTooltip:AddDoubleLine("Lowest on the AH now", Money(now) .. " |cff888888(" .. ns.FormatAgo(nowT) .. ")|r",
            0.8, 0.8, 0.8, 1, 1, 1)
          if e.kind == "buy" then
            local cut = ns.Data:CutFor(ns.UI:GetViewKey())
            GameTooltip:AddDoubleLine(("Sold at that, each (after %d%% cut)"):format(cut * 100),
              Signed(now * (1 - cut) - e.unit), 0.8, 0.8, 0.8, 1, 1, 1)
          end
        end
        local used = ns.Ledger:Used(e.id)
        GameTooltip:AddDoubleLine("Used in trades", ("%d of %d"):format(used, e.qty), 0.8, 0.8, 0.8, 1, 1, 1)
        for _, n in ipairs(ns.Ledger:TradesUsing(e.id)) do GameTooltip:AddLine("  " .. n, 0.6, 0.6, 0.6) end
      else
        GameTooltip:AddLine(r.cols[3] or "", 1, 1, 1)
      end
      GameTooltip:AddLine("Click to tick / untick", 0.5, 0.5, 0.5)
      GameTooltip:Show()
    end)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    row.cells = CreateFrame("Frame", nil, clip) -- not mouse enabled: clicks reach the row
    row.cells:SetSize(CONTENT_W, ROW_H)
    row.cells:SetPoint("TOPLEFT", row, "TOPLEFT", CELLS_X, 0)
    row.cells:Hide()
    row.cols = {}
    for c, col in ipairs(COLS) do
      local fs = row.cells:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      fs:SetPoint("LEFT", col[1] - CELLS_X, 0)
      fs:SetWidth(col[2])
      fs:SetJustifyH(col[3])
      fs:SetWordWrap(false)
      row.cols[c] = fs
    end
    row:Hide()
    panel.rows[i] = row
  end

  panel.empty = tbl:CreateFontString(nil, "OVERLAY", "GameFontDisable")
  panel.empty:SetPoint("TOPLEFT", 12, -14)
  panel.empty:SetPoint("RIGHT", -12, 0)
  panel.empty:SetJustifyH("LEFT")

  panel.scrollInfo = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  panel.scrollInfo:SetPoint("TOPRIGHT", tbl, "BOTTOMRIGHT", 0, -2)

  -- sideways scrollbar, shown only when the columns don't fit
  local hbar = CreateFrame("Slider", nil, panel)
  hbar:SetOrientation("HORIZONTAL")
  hbar:SetSize(180, 10)
  hbar:SetPoint("TOPLEFT", tbl, "BOTTOMLEFT", 2, -3)
  local track = hbar:CreateTexture(nil, "BACKGROUND")
  track:SetAllPoints()
  track:SetColorTexture(1, 1, 1, 0.1)
  local thumb = hbar:CreateTexture(nil, "OVERLAY")
  thumb:SetColorTexture(1, 0.82, 0, 0.7)
  thumb:SetSize(50, 10)
  hbar:SetThumbTexture(thumb)
  hbar:SetMinMaxValues(0, 1)
  hbar:SetValue(0)
  hbar:SetScript("OnValueChanged", function(_, v)
    if math.abs(v - hoffset) >= 1 then hoffset = v; RenderRows() end
  end)
  hbar:EnableMouseWheel(true)
  hbar:SetScript("OnMouseWheel", function(_, delta) hoffset = hoffset - delta * 60; RenderRows() end)
  hbar:Hide()
  panel.hbar = hbar

  return panel
end

ns:Listen("LEDGER_CHANGED", function() LogView:Refresh() end)
-- new prices (scan or refresh) update the "AH now" column
ns:Listen("DATA_CHANGED", function() LogView:Refresh() end)
