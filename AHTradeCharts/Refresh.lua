local _, ns = ...

-- Live refresh: when you click an item or group while the auction house is
-- open, search the AH for exactly those items (one at a time) and store a
-- fresh point (lowest price + total quantity), like a mini summary scan.
-- Modern AH only (C_AuctionHouse browse search).

local Refresh = {}
ns.Refresh = Refresh

local COOLDOWN = 300      -- don't re-search the same item within 5 minutes
local QUERY_TIMEOUT = 6   -- seconds to wait for one search
local NAME_WAIT = 2       -- extra seconds for item names to load

local queue, current = {}, nil
local lastRefresh = {}    -- [houseKey .. name] = time()
local driver = CreateFrame("Frame")

function Refresh:Available()
  return C_AuctionHouse and C_AuctionHouse.SendBrowseQuery and C_AuctionHouse.GetBrowseResults
    and ns.Capture.currentKey ~= nil
end

function Refresh:Status()
  if not current and #queue == 0 then return nil end
  return current and current.name, #queue + (current and 1 or 0)
end

local function Ready()
  if ns.Capture:IsBusy() then return false end -- a full scan is running
  if ns.Buy and ns.Buy:IsSearching() then return false end -- the buy window is searching
  if C_AuctionHouse.IsThrottledMessageSystemReady then
    return C_AuctionHouse.IsThrottledMessageSystemReady()
  end
  return true
end

local function Finish(found)
  local c = current
  current = nil
  if found then
    local h = ns.Data:GetHouse(c.key, true)
    ns.Data:AddPoint(h, c.name, time(), found.min, found.min, found.qty, 0, found.id, found.quality)
    ns.Debug(("refreshed %s: %d (%d listed)"):format(c.name, found.min, found.qty))
  else
    ns.Debug("refreshed " .. c.name .. ": none listed")
  end
  ns:Fire("DATA_CHANGED", c.key)
  ns:Fire("REFRESH_PROGRESS")
end

-- Look through the browse results for the exact item name.
local function Collect()
  local results = C_AuctionHouse.GetBrowseResults() or {}
  local wanted = current.name:lower()
  local found, unknown = nil, 0
  for _, r in ipairs(results) do
    local info = r.itemKey and C_AuctionHouse.GetItemKeyInfo(r.itemKey)
    if not (info and info.itemName) then
      unknown = unknown + 1
    elseif info.itemName:lower() == wanted and (r.totalQuantity or 0) > 0 and (r.minPrice or 0) > 0 then
      found = found or { min = r.minPrice, qty = 0, id = r.itemKey.itemID, quality = info.quality }
      found.min = math.min(found.min, r.minPrice)
      found.qty = found.qty + r.totalQuantity
    end
  end
  return found, unknown
end

local function OnResults()
  if not current or not current.sent then return end
  current.gotResults = GetTime()
end

ns:On("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", OnResults)
ns:On("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", OnResults)
ns:On("AUCTION_HOUSE_CLOSED", function()
  wipe(queue)
  current = nil
  driver:Hide()
  ns:Fire("REFRESH_PROGRESS")
end)

driver:Hide()
driver:SetScript("OnUpdate", function(self)
  if not current then
    if #queue == 0 then self:Hide() return end
    if not Ready() then return end
    current = table.remove(queue, 1)
    current.sent = GetTime()
    C_AuctionHouse.SendBrowseQuery({
      searchString = current.name, sorts = {}, filters = {}, itemClassFilters = {},
    })
    ns:Fire("REFRESH_PROGRESS")
    return
  end
  local now = GetTime()
  if current.gotResults then
    local found, unknown = Collect()
    -- if nothing matched yet but some names are still loading, give them a moment
    if found or unknown == 0 or now - current.gotResults > NAME_WAIT then
      Finish(found)
    end
  elseif now - current.sent > QUERY_TIMEOUT then
    ns.Debug("refresh timed out for " .. current.name)
    current = nil
    ns:Fire("REFRESH_PROGRESS")
  end
end)

-- names: list of item names. Skips recently refreshed ones unless force.
function Refresh:Queue(names, force)
  if not self:Available() then return 0 end
  local key = ns.Capture.currentKey
  local now = time()
  local added = 0
  for _, name in ipairs(names) do
    local k = key .. "\0" .. name
    local queued = current and current.name == name
    for _, q in ipairs(queue) do if q.name == name then queued = true end end
    if not queued and (force or not lastRefresh[k] or now - lastRefresh[k] > COOLDOWN) then
      lastRefresh[k] = now
      table.insert(queue, { name = name, key = key })
      added = added + 1
    end
  end
  if added > 0 then
    driver:Show()
    ns:Fire("REFRESH_PROGRESS")
  end
  return added
end

-- Everything worth tracking: favorites + every item in a group, except
-- ingredients that only ever have a fixed vendor price.
function Refresh:WatchedItems()
  local set, market, fixedOnly = {}, {}, {}
  for name in pairs(ns.db.favorites) do set[name] = true end
  for _, g in ipairs(ns.Data:Groups()) do
    for _, name in ipairs(g.items) do
      set[name] = true
      if ns.Data:GetFixed(g, name) then fixedOnly[name] = true else market[name] = true end
    end
  end
  local out = {}
  for name in pairs(set) do
    if market[name] or not fixedOnly[name] then table.insert(out, name) end
  end
  table.sort(out)
  return out
end

function Refresh:RefreshAll()
  if not self:Available() then
    ns.Print("open the auction house to refresh prices.")
    return
  end
  local names = self:WatchedItems()
  local added = self:Queue(names, true)
  ns.Print(("refreshing %d favorite and group items from the AH..."):format(added))
end
