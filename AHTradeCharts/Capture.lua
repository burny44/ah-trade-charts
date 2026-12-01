local _, ns = ...

-- How data gets in:
--  1. Full scans: when Auctionator starts its full scan (a "getAll" query),
--     we read the same result list it reads, group rows by item name and store
--     one data point per item for that scan. We never send queries ourselves.
--  2. Auctionator searches: Auctionator's public API tells us when its price
--     database changed; we then store its latest price for your favorites.
-- Everything is filed under the realm + auction house (Alliance / Horde /
-- Neutral) that was open when the scan happened.

local Capture = {}
ns.Capture = Capture

local ROWS_PER_FRAME = 1500
local NAME_WAIT_SECONDS = 15

local pendingGetAll = false
local reader = CreateFrame("Frame")
local state

-- Two auction APIs exist: the modern one ("replicate" full scan, used by
-- WoW Forever) and the classic one (QueryAuctionItems getAll). Rows are 1-based here.
local AH
if C_AuctionHouse and C_AuctionHouse.ReplicateItems then
  AH = {
    kind = "modern",
    event = "REPLICATE_ITEM_LIST_UPDATE",
    count = function() return C_AuctionHouse.GetNumReplicateItems() end,
    info = function(i) return C_AuctionHouse.GetReplicateItemInfo(i - 1) end,
    link = function(i) return C_AuctionHouse.GetReplicateItemLink(i - 1) end,
  }
elseif QueryAuctionItems and GetAuctionItemInfo then
  AH = {
    kind = "classic",
    event = "AUCTION_ITEM_LIST_UPDATE",
    count = function() return (GetNumAuctionItems("list")) end,
    info = function(i) return GetAuctionItemInfo("list", i) end,
    link = function(i) return GetAuctionItemLink("list", i) end,
  }
end

local function Stop(reason)
  reader:SetScript("OnUpdate", nil)
  state = nil
  if reason then ns.Print("full scan capture aborted: " .. reason) end
end

local function NameFromLink(link)
  return link and link:match("|h%[(.-)%]|h")
end

local function AddRow(i, name, itemID, quality, count, buyout)
  local a = state.agg[name]
  if not a then
    a = { prices = {}, qty = 0, priced = 0, auctions = 0, id = itemID, quality = quality,
          link = AH.link(i) }
    state.agg[name] = a
  end
  a.qty = a.qty + count
  a.auctions = a.auctions + 1
  if buyout and buyout > 0 then
    table.insert(a.prices, { buyout / count, count })
    a.priced = a.priced + count
  end
end

local function Finish()
  local s = state
  Stop()

  local h = ns.Data:GetHouse(s.key, true)
  local recordAll = ns.db.settings.recordAll
  local favorites = ns.db.favorites
  local stored = 0
  for name, a in pairs(s.agg) do
    if #a.prices > 0 and (recordAll or favorites[name]) then
      table.sort(a.prices, function(x, y) return x[1] < y[1] end)
      -- quantity-weighted median of unit buyout prices
      local half, cum, median = a.priced / 2, 0, a.prices[1][1]
      for _, pr in ipairs(a.prices) do
        cum = cum + pr[2]
        if cum >= half then
          median = pr[1]
          break
        end
      end
      ns.Data:AddPoint(h, name, s.t, math.floor(a.prices[1][1] + 0.5), math.floor(median + 0.5),
        a.qty, a.auctions, a.id, a.quality, a.link)
      stored = stored + 1
    end
  end

  table.insert(h.scans, { t = s.t, items = stored, auctions = s.total })
  Capture.lastFullCapture = time()
  ns.Print(("recorded %d items from a full scan of %s (%d auctions)%s. Open with /ahtc."):format(
    stored, s.key, s.total, s.dropped > 0 and (", " .. s.dropped .. " without a name skipped") or ""))
  ns:Fire("DATA_CHANGED", s.key)
end

-- Phase 2: some rows had no name yet (item not cached). Ask the client to
-- load them, retry twice a second for a while, then use the item link, else skip.
local RequestItem = C_Item and C_Item.RequestLoadItemDataByID

local function ResolveMissing()
  if GetTime() < state.nextTry then return end
  state.nextTry = GetTime() + 0.5
  if AH.count() ~= state.total then return Stop("the auction list changed while reading.") end
  local still = {}
  local timedOut = GetTime() - state.missingSince > NAME_WAIT_SECONDS
  for _, r in ipairs(state.missing) do
    local name = AH.info(r.i)
    if not name or name == "" then
      name = NameFromLink(AH.link(r.i))
    end
    if name and name ~= "" then
      AddRow(r.i, name, r.itemID, r.quality, r.count, r.buyout)
    elseif timedOut then
      state.dropped = state.dropped + 1
    else
      table.insert(still, r)
    end
  end
  state.missing = still
  if #still == 0 then
    ns.Debug(("names resolved, %d rows skipped"):format(state.dropped))
    Finish()
  end
end

-- Phase 1: read all rows in batches.
local function ReadBatch()
  local total = AH.count()
  if total ~= state.total then
    -- The list grew/changed (data still arriving): start over.
    ns.Debug(("row count changed %d -> %d, restarting read"):format(state.total, total or 0))
    state.total, state.i, state.agg, state.missing = total or 0, 1, {}, {}
    if state.total == 0 then return Stop("the auction list was cleared.") end
    return
  end
  local last = math.min(state.i + ROWS_PER_FRAME - 1, total)
  local requested = state.requested
  for i = state.i, last do
    local name, _, count, quality, _, _, _, _, _, buyout, _, _, _, _, _, _, itemID = AH.info(i)
    if itemID and itemID > 0 then
      count = (count and count > 0) and count or 1
      if name and name ~= "" then
        AddRow(i, name, itemID, quality, count, buyout)
      else
        table.insert(state.missing, { i = i, itemID = itemID, quality = quality, count = count, buyout = buyout })
        if RequestItem and not requested[itemID] then
          requested[itemID] = true
          RequestItem(itemID)
        end
      end
    end
  end
  state.i = last + 1
  if state.i > total then
    ns.Debug(("read %d rows, %d without name yet"):format(total, #state.missing))
    if #state.missing > 0 then
      state.missingSince = GetTime()
      state.nextTry = GetTime() + 0.5
      reader:SetScript("OnUpdate", ResolveMissing)
    else
      Finish()
    end
  end
end

local function StartRead(total)
  local key = Capture.currentKey or ns.HouseKey(ns.GetRealm(), ns.DetectHouse())
  state = { total = total, i = 1, agg = {}, missing = {}, requested = {}, dropped = 0, t = time(), key = key }
  ns.Print(("reading full scan for %s (%d auctions)..."):format(key, total))
  reader:SetScript("OnUpdate", ReadBatch)
end

local browse -- summary-mode scan state (see below)
local browseWatching = false -- an empty browse search (summary scan) is collecting pages
local browseSince = 0
local BROWSE_SCAN_MAX = 90   -- an empty search not finished by then isn't a scan in progress

-- True while any full scan is being sent, collected or processed.
function Capture:IsBusy()
  return pendingGetAll or state ~= nil or browse ~= nil
    or (browseWatching and GetTime() - browseSince < BROWSE_SCAN_MAX)
end

---------------------------------------------------------------------------
-- Summary-mode full scan (Auctionator's default on the modern AH): an empty
-- browse search paged until the AH says it has all results. Each result is
-- one item with its lowest price and total quantity (no median/auction count).
---------------------------------------------------------------------------
local browseFrame = CreateFrame("Frame")
local BROWSE_PER_FRAME = 1000

local function BrowseFinish()
  browseFrame:SetScript("OnUpdate", nil)
  local b = browse
  browse = nil
  local h = ns.Data:GetHouse(b.key, true)
  local recordAll, favorites = ns.db.settings.recordAll, ns.db.favorites
  local stored = 0
  for name, a in pairs(b.agg) do
    if recordAll or favorites[name] then
      ns.Data:AddPoint(h, name, b.t, a.min, a.min, a.qty, 0, a.id, a.quality)
      stored = stored + 1
    end
  end
  table.insert(h.scans, { t = b.t, items = stored, mode = "summary" })
  Capture.lastFullCapture = time()
  ns.Print(("recorded %d items from a full scan (summary mode) of %s%s. Open the Charts tab."):format(
    stored, b.key, b.dropped > 0 and (", " .. b.dropped .. " without a name skipped") or ""))
  ns:Fire("DATA_CHANGED", b.key)
end

local function BrowseAdd(name, r, quality)
  local a = browse.agg[name]
  if not a then
    a = { min = r.minPrice, qty = 0, id = r.itemKey.itemID, quality = quality }
    browse.agg[name] = a
  end
  a.min = math.min(a.min, r.minPrice)
  a.qty = a.qty + r.totalQuantity
end

local function BrowseName(r)
  local info = C_AuctionHouse.GetItemKeyInfo(r.itemKey)
  if info and info.itemName and info.itemName ~= "" then
    return info.itemName, info.quality
  end
end

local function BrowseResolve()
  if GetTime() < browse.nextTry then return end
  browse.nextTry = GetTime() + 0.5
  local timedOut = GetTime() - browse.waitStart > 20
  local still = {}
  for _, r in ipairs(browse.missing) do
    local name, quality = BrowseName(r)
    if name then
      BrowseAdd(name, r, quality)
    elseif timedOut then
      browse.dropped = browse.dropped + 1
    else
      table.insert(still, r)
    end
  end
  browse.missing = still
  if #still == 0 then BrowseFinish() end
end

local function BrowseStep()
  local results = browse.results
  local last = math.min(browse.i + BROWSE_PER_FRAME - 1, #results)
  for i = browse.i, last do
    local r = results[i]
    if r.itemKey and (r.totalQuantity or 0) > 0 and (r.minPrice or 0) > 0 then
      local name, quality = BrowseName(r)
      if name then
        BrowseAdd(name, r, quality)
      else
        table.insert(browse.missing, r)
      end
    end
  end
  browse.i = last + 1
  if browse.i > #results then
    ns.Debug(("summary scan: %d results, %d waiting for names"):format(#results, #browse.missing))
    if #browse.missing == 0 then return BrowseFinish() end
    browse.waitStart, browse.nextTry = GetTime(), GetTime() + 0.5
    browseFrame:SetScript("OnUpdate", BrowseResolve)
  end
end

local function IsEmptyQuery(q)
  return type(q) == "table" and (q.searchString or "") == ""
    and #(q.filters or {}) == 0 and #(q.itemClassFilters or {}) == 0
    and (q.minLevel or 0) == 0 and (q.maxLevel or 0) == 0
end

local function InitBrowseCapture()
  hooksecurefunc(C_AuctionHouse, "SendBrowseQuery", function(query)
    if browse then return end -- already processing a finished scan
    browseWatching = IsEmptyQuery(query)
    browseSince = GetTime()
    if browseWatching then ns.Debug("summary full scan started (empty browse search)") end
  end)
  local function OnBrowseResults()
    if not browseWatching or browse then return end
    if not C_AuctionHouse.HasFullBrowseResults() then return end
    browseWatching = false
    local results = C_AuctionHouse.GetBrowseResults() or {}
    ns.Debug("summary scan complete, results=" .. #results)
    if #results == 0 then return end
    browse = {
      results = results, i = 1, agg = {}, missing = {}, dropped = 0, t = time(),
      key = Capture.currentKey or ns.HouseKey(ns.GetRealm(), ns.DetectHouse()),
    }
    browseFrame:SetScript("OnUpdate", BrowseStep)
  end
  ns:On("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", OnBrowseResults)
  ns:On("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", OnBrowseResults)
end

function Capture:Init()
  ns:On("AUCTION_HOUSE_SHOW", function()
    self.currentKey = ns.HouseKey(ns.GetRealm(), ns.DetectHouse())
    ns.Debug("auction house opened: " .. self.currentKey)
    ns:Fire("AH_OPENED", self.currentKey)
  end)
  ns:On("AUCTION_HOUSE_CLOSED", function()
    pendingGetAll = false
    browseWatching = false
    if state then Stop("auction house closed.") end
    self.currentKey = nil
  end)

  if AH then
    self.ahAPI = AH.kind
    local function OnFullScanStarted()
      ns.Debug("full scan request sent (" .. AH.kind .. " API)")
      pendingGetAll = true
    end
    if AH.kind == "modern" then
      hooksecurefunc(C_AuctionHouse, "ReplicateItems", OnFullScanStarted)
      if C_AuctionHouse.SendBrowseQuery and C_AuctionHouse.HasFullBrowseResults then
        InitBrowseCapture()
      end
    else
      hooksecurefunc("QueryAuctionItems", function(...)
        if select(7, ...) then OnFullScanStarted() end
      end)
    end
    ns:On(AH.event, function()
      if not pendingGetAll or state then return end
      local total = AH.count()
      ns.Debug("full scan data arrived, rows=" .. tostring(total))
      if total and total > 0 then
        pendingGetAll = false
        StartRead(total)
      end
    end)
  else
    ns.Print("no known auction house API found; only Auctionator search prices will be recorded.")
  end

  local api = Auctionator and Auctionator.API and Auctionator.API.v1
  if api and api.RegisterForDBUpdate then
    local ok, err = pcall(api.RegisterForDBUpdate, ns.CALLER_ID, function()
      Capture:OnAuctionatorUpdate()
    end)
    self.auctionatorHooked = ok
    if not ok then
      ns.Print("could not register with Auctionator: " .. tostring(err))
    end
  end
end

-- Auctionator finished a search (or a full scan). Store its current price for
-- favorites so searched favorites get points between full scans.
function Capture:OnAuctionatorUpdate()
  ns.Debug("Auctionator database updated")
  if self:IsBusy() or not self.currentKey then return end
  if self.lastFullCapture and time() - self.lastFullCapture < 60 then return end
  local api = Auctionator.API.v1
  local h = ns.Data:GetHouse(self.currentKey, true)
  local now = time()
  local changed = false
  for name in pairs(ns.db.favorites) do
    local itemID, link, quality = ns.Data:FindItemInfo(name)
    local ok, price, okAge, age
    if link then
      ok, price = pcall(api.GetAuctionPriceByItemLink, ns.CALLER_ID, link)
      okAge, age = pcall(api.GetAuctionAgeByItemLink, ns.CALLER_ID, link)
    elseif itemID then
      ok, price = pcall(api.GetAuctionPriceByItemID, ns.CALLER_ID, itemID)
      okAge, age = pcall(api.GetAuctionAgeByItemID, ns.CALLER_ID, itemID)
    end
    if ok and price and price > 0 and okAge and age == 0 then
      local last = ns.Data:GetLastPoint(h, name)
      -- Only store real changes; Auctionator can't tell us which item a
      -- search was for, so an unchanged price is most likely stale.
      if not last or last.min ~= price then
        ns.Data:AddPoint(h, name, now, price, price, 0, 0, itemID, quality, link)
        changed = true
      end
    end
  end
  if changed then ns:Fire("DATA_CHANGED", self.currentKey) end
end
