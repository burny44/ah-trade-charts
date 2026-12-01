local _, ns = ...

-- One-time backfill from Auctionator's own price history (default: 21 days,
-- one entry per day: lowest price, highest price, amount available).
--
-- This uses Auctionator INTERNALS (Auctionator.Database), not its public API,
-- so everything is wrapped in pcall: if an Auctionator update changes them,
-- the import is skipped with a message and the rest of the addon still works.
--
-- Auctionator keeps one database per realm + faction, so the history goes into
-- "<realm> - <your faction>". Days we already have data for are not touched.

local Import = {}
ns.Import = Import

local KEYS_PER_FRAME = 400
local NAME_WAIT_SECONDS = 20
local DAY = 86400

local GetNameByID = C_Item and C_Item.GetItemNameByID
local RequestItem = C_Item and C_Item.RequestLoadItemDataByID
local runner = CreateFrame("Frame")

-- Auctionator key -> (itemID, suffix index or nil)
--   "12345"            plain item
--   "g:12345:60"       gear by item level  -> base name
--   "gr:12345:7"       gear with random suffix (index into Auctionator's suffix table)
local function ParseKey(key)
  local id = key:match("^(%d+)$")
  if id then return tonumber(id) end
  id = key:match("^g:(%d+):")
  if id then return tonumber(id) end
  local gid, suffix = key:match("^gr:(%d+):(%d+)$")
  if gid then return tonumber(gid), tonumber(suffix) end
end

local suffixText -- [index] = "of the Owl"
local function BuildSuffixTable()
  suffixText = {}
  local labels = Auctionator.Utilities and Auctionator.Utilities.SuffixesToLabel
  if type(labels) == "table" then
    for text, index in pairs(labels) do suffixText[index] = text end
  end
end

local function NameFor(itemID, suffix)
  local base = GetNameByID and GetNameByID(itemID) or (ns.GetItemInfo(itemID))
  if not base then return nil end
  if suffix then
    local s = suffixText[suffix]
    if not s then return false end -- unknown suffix: can't name it, skip
    return base .. " " .. s
  end
  return base
end

local function Finish(st)
  runner:SetScript("OnUpdate", nil)
  Import.running = false
  ns.db.imported = ns.db.imported or {}
  ns.db.imported[st.houseKey] = time()
  ns.Print(("imported Auctionator history into %s: %d items, %d days of prices added%s."):format(
    st.houseKey, st.items, st.points,
    st.unnamed > 0 and (" (" .. st.unnamed .. " items skipped: name unknown)") or ""))
  ns:Fire("DATA_CHANGED", st.houseKey)
end

local function ImportOne(st, key, name, itemID)
  local ok, history = pcall(Auctionator.Database.GetPriceHistory, Auctionator.Database, key)
  if not ok or type(history) ~= "table" or #history == 0 then return end

  local h = st.house
  -- days we already have (from our own scans or a previous import)
  local have = {}
  local e = h.items[name]
  if e then
    for _, s in ipairs(e.p) do
      local t = tonumber(s:match("^(%d+)"))
      have[math.floor(t / DAY)] = true
    end
  end

  local added = 0
  for _, day in ipairs(history) do
    local raw = tonumber(day.rawDay)
    local low = tonumber(day.minSeen)
    if raw and low and low > 0 then
      local t = st.day0 + raw * DAY + DAY / 2 -- midday of that day
      if not have[math.floor(t / DAY)] then
        ns.Data:AddPoint(h, name, t, low, low, tonumber(day.available) or 0, 0, itemID)
        added = added + 1
      end
    end
  end
  if added > 0 then
    st.items = st.items + 1
    st.points = st.points + added
  end
end

-- Phase 2: wait for item names the client didn't have cached.
local function ResolvePending(st)
  if GetTime() < st.nextTry then return end
  st.nextTry = GetTime() + 0.5
  local timedOut = GetTime() - st.waitStart > NAME_WAIT_SECONDS
  local still = {}
  for _, p in ipairs(st.pending) do
    local name = NameFor(p.itemID, p.suffix)
    if name then
      ImportOne(st, p.key, name, p.itemID)
    elseif name == nil and not timedOut then
      table.insert(still, p)
    else
      st.unnamed = st.unnamed + 1
    end
  end
  st.pending = still
  if #still == 0 then Finish(st) end
end

-- Phase 1: walk all Auctionator keys in batches.
local function Step(st)
  local n = 0
  while n < KEYS_PER_FRAME do
    st.idx = st.idx + 1
    local key = st.keys[st.idx]
    if key == nil then
      ns.Debug(("import: walked all keys, waiting for %d names"):format(#st.pending))
      if #st.pending == 0 then return Finish(st) end
      st.waitStart, st.nextTry = GetTime(), GetTime() + 0.5
      runner:SetScript("OnUpdate", function()
        local ok, err = pcall(ResolvePending, st)
        if not ok then
          runner:SetScript("OnUpdate", nil)
          Import.running = false
          ns.Print("Auctionator import failed (Auctionator may have changed): " .. tostring(err))
        end
      end)
      return
    end
    if type(key) == "string" then
      local itemID, suffix = ParseKey(key)
      if itemID then
        local name = NameFor(itemID, suffix)
        if name then
          ImportOne(st, key, name, itemID)
        elseif name == nil then
          if RequestItem then RequestItem(itemID) end
          table.insert(st.pending, { key = key, itemID = itemID, suffix = suffix })
        else
          st.unnamed = st.unnamed + 1
        end
      end
    end
    n = n + 1
  end
end

function Import:CanImport()
  return Auctionator and Auctionator.Database and type(Auctionator.Database.db) == "table"
    and type(Auctionator.Database.GetPriceHistory) == "function"
    and Auctionator.Constants and type(Auctionator.Constants.SCAN_DAY_0) == "number"
end

function Import:Run(manual)
  if self.running then return end
  if not self:CanImport() then
    if manual then ns.Print("can't read Auctionator's history (Auctionator missing or changed); import skipped.") end
    return
  end
  local houseKey = ns.HomeKey()
  if houseKey:find("^Unknown realm") then
    if manual then ns.Print("realm name not available yet; try again in a moment.") end
    return
  end
  local ok, err = pcall(BuildSuffixTable)
  if not ok then suffixText = {} ns.Debug("suffix table: " .. tostring(err)) end

  -- snapshot the keys: Auctionator may add entries while we work
  local keys = {}
  for key in pairs(Auctionator.Database.db) do keys[#keys + 1] = key end

  self.running = true
  local st = {
    keys = keys, idx = 0,
    day0 = Auctionator.Constants.SCAN_DAY_0,
    houseKey = houseKey,
    house = ns.Data:GetHouse(houseKey, true),
    pending = {}, items = 0, points = 0, unnamed = 0,
  }
  ns.Print("importing Auctionator's price history into " .. houseKey .. "...")
  runner:SetScript("OnUpdate", function()
    local okStep, errStep = pcall(Step, st)
    if not okStep then
      runner:SetScript("OnUpdate", nil)
      self.running = false
      ns.Print("Auctionator import failed (Auctionator may have changed): " .. tostring(errStep))
    end
  end)
end

-- Automatic: once per realm/faction, the first time you open an auction house
-- (the realm name is reliably known by then).
ns:On("AUCTION_HOUSE_SHOW", function()
  local key = ns.HomeKey()
  if not (ns.db.imported and ns.db.imported[key]) then
    C_Timer.After(1, function() Import:Run(false) end)
  end
end)
