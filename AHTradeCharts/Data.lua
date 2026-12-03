local _, ns = ...

-- Storage layout (AHTradeChartsDB, account wide):
--   houses["<Realm> - <Alliance|Horde|Neutral>"] = {
--     realm = "...", house = "...",
--     items = { [item name] = { id = itemID, q = quality, l = itemLink,
--                               p = { "t,min,median,qty,auctions", ... } } },
--     scans = { { t = time, items = N, auctions = M }, ... },
--   }
--   favorites = { [item name] = true }
-- Items are keyed by their full name, so "Bandit Cloak of the Owl" and
-- "Bandit Cloak of the Bear" are tracked separately.
-- Points are strings because WoW's SavedVariables writer is very verbose for
-- nested tables. qty/auctions = 0 means "price only" (from an Auctionator search).

local Data = {}
ns.Data = Data

local DAY = 86400

function Data.Encode(t, minPrice, median, qty, auctions)
  return ("%d,%d,%d,%d,%d"):format(t, minPrice, median, qty or 0, auctions or 0)
end

function Data.Decode(s)
  local t, mn, md, q, n = s:match("^(%d+),(%d+),(%d+),(%d+),(%d+)$")
  if not t then return nil end
  return {
    t = tonumber(t), min = tonumber(mn), median = tonumber(md),
    qty = tonumber(q), auctions = tonumber(n),
  }
end

function Data:GetHouse(key, create)
  local h = ns.db.houses[key]
  if not h and create then
    local realm, house = key:match("^(.*) %- (.-)$")
    h = { realm = realm or key, house = house or "?", items = {}, scans = {} }
    ns.db.houses[key] = h
  end
  return h
end

-- Move all items/scans of one AH key into another (merging point lists).
function Data:MergeHouse(fromKey, toKey)
  local src = ns.db.houses[fromKey]
  if not src or fromKey == toKey then return end
  local dst = self:GetHouse(toKey, true)
  for name, e in pairs(src.items) do
    for _, s in ipairs(e.p) do
      local pt = self.Decode(s)
      if pt then
        self:AddPoint(dst, name, pt.t, pt.min, pt.median, pt.qty, pt.auctions, e.id, e.q, e.l)
      end
    end
  end
  for _, sc in ipairs(src.scans) do table.insert(dst.scans, sc) end
  table.sort(dst.scans, function(a, b) return a.t < b.t end)
  ns.db.houses[fromKey] = nil
  self:Touch(dst)
end

function Data:HouseKeys()
  local keys = {}
  for k in pairs(ns.db.houses) do table.insert(keys, k) end
  table.sort(keys)
  return keys
end

-- Insert keeping points sorted by time; same timestamp replaces.
function Data:AddPoint(h, name, t, minPrice, median, qty, auctions, itemID, quality, link)
  local e = h.items[name]
  if not e then
    e = { p = {} }
    h.items[name] = e
    self:Touch(h)
  end
  if itemID then e.id = itemID end
  if quality and quality >= 0 then e.q = quality end
  if link and not e.l then e.l = link end
  local s = self.Encode(t, minPrice, median, qty, auctions)
  local p = e.p
  local i = #p
  while i > 0 do
    local pt = tonumber(p[i]:match("^(%d+)"))
    if pt == t then
      p[i] = s
      return
    elseif pt < t then
      break
    end
    i = i - 1
  end
  table.insert(p, i + 1, s)
end

function Data:GetItem(h, name)
  return h and h.items[name]
end

function Data:GetLastPoint(h, name)
  local e = h and h.items[name]
  if e and #e.p > 0 then
    return self.Decode(e.p[#e.p])
  end
end

function Data:GetSeries(h, name, fromT)
  local out = {}
  local e = h and h.items[name]
  if not e then return out end
  fromT = fromT or 0
  for _, s in ipairs(e.p) do
    local pt = self.Decode(s)
    if pt and pt.t >= fromT then
      table.insert(out, pt)
    end
  end
  return out
end

-- Item ID / link / quality for a name, looking in every auction house.
function Data:FindItemInfo(name)
  for _, h in pairs(ns.db.houses) do
    local e = h.items[name]
    if e and e.id then return e.id, e.l, e.q end
  end
end

function Data:IsFavorite(name)
  return ns.db.favorites[name] == true
end

function Data:ToggleFavorite(name)
  if ns.db.favorites[name] then
    ns.db.favorites[name] = nil
  else
    ns.db.favorites[name] = true
  end
  ns:Fire("FAVORITES_CHANGED")
  return ns.db.favorites[name] == true
end

-- Sorted item names per auction house, kept in memory (not saved) and only
-- rebuilt when items are added or removed - not on every price update.
local listVersion = setmetatable({}, { __mode = "k" })
local sortedCache = setmetatable({}, { __mode = "k" })

function Data:Touch(h)
  listVersion[h] = (listVersion[h] or 0) + 1
end

function Data:ListVersion(h)
  return h and listVersion[h] or 0
end

function Data:SortedNames(h)
  local c = sortedCache[h]
  if c and c.v == self:ListVersion(h) then return c.names, c.lower end
  local names = {}
  for name in pairs(h.items) do names[#names + 1] = name end
  table.sort(names)
  local lower = {}
  for i, n in ipairs(names) do lower[i] = n:lower() end
  sortedCache[h] = { v = self:ListVersion(h), names = names, lower = lower }
  return names, lower
end

-- Returns a sorted list of names. Don't modify it (it may be the cached one).
function Data:Search(h, text, favoritesOnly)
  text = (text or ""):lower()
  if not favoritesOnly then
    if not h then return {} end
    local names, lower = self:SortedNames(h)
    if text == "" then return names end
    local out = {}
    for i, l in ipairs(lower) do
      if l:find(text, 1, true) then out[#out + 1] = names[i] end
    end
    return out
  end
  local results = {}
  local function consider(name)
    if text == "" or name:lower():find(text, 1, true) then
      table.insert(results, name)
    end
  end
  if favoritesOnly then
    for name in pairs(ns.db.favorites) do consider(name) end
  elseif h then
    for name in pairs(h.items) do consider(name) end
  end
  table.sort(results)
  return results
end

function Data:Stats(h)
  local items, points = 0, 0
  for _, e in pairs(h and h.items or {}) do
    items = items + 1
    points = points + #e.p
  end
  return items, points
end

---------------------------------------------------------------------------
-- Compaction (idempotent). Watched items = favorites + anything in a group:
--   every point for `detailDays`, then one point per day, kept `keepDays`.
-- All other items: one point per day from the start, kept `otherKeepDays`.
---------------------------------------------------------------------------
function Data:WatchedSet()
  local set = {}
  for name in pairs(ns.db.favorites) do set[name] = true end
  for _, g in ipairs(self:Groups()) do
    for _, name in ipairs(g.items) do set[name] = true end
  end
  return set
end

-- Cheap check (timestamps only): anything too old, or two points on the
-- same day in the "one point per day" part?
-- Non-watched items are already one-point-per-day and sorted, so only the
-- oldest point (expired?) and the newest two (same day?) can need work.
local function T(s) return tonumber(s:match("^(%d+)")) end

function Data:NeedsCompaction(p, detailCutoff, keepCutoff, quick)
  if quick then
    local n = #p
    if n == 0 then return true end
    if (T(p[1]) or 0) < keepCutoff then return true end
    if n >= 2 and math.floor(T(p[n]) / DAY) == math.floor(T(p[n - 1]) / DAY) then return true end
    return false
  end
  local lastDay
  for _, s in ipairs(p) do
    local t = tonumber(s:match("^(%d+)"))
    if not t or t < keepCutoff then return true end
    if t < detailCutoff then
      local d = math.floor(t / DAY)
      if d == lastDay then return true end
      lastDay = d
    else
      return false -- rest is in the detailed window
    end
  end
  return false
end

-- Merge several encoded points of the same day into one (lowest price of the
-- day, averages for the rest, time of the first point).
function Data:MergePoints(list)
  local first = self.Decode(list[1])
  local mn, medSum, qtySum, nSum = first.min, 0, 0, 0
  for _, s in ipairs(list) do
    local pt = self.Decode(s)
    mn = math.min(mn, pt.min)
    medSum, qtySum, nSum = medSum + pt.median, qtySum + pt.qty, nSum + pt.auctions
  end
  local c = #list
  return self.Encode(first.t, mn, math.floor(medSum / c + 0.5), math.floor(qtySum / c + 0.5), math.floor(nSum / c + 0.5))
end

-- Fast path for non-watched items (already sorted, one point per day):
-- drop expired points at the front, merge same-day points at the end.
function Data:QuickCompact(p, keepCutoff)
  local first = 1
  while first <= #p and (T(p[first]) or 0) < keepCutoff do first = first + 1 end
  if first > 1 then
    local np = {}
    for i = first, #p do np[#np + 1] = p[i] end
    p = np
  end
  local n = #p
  if n >= 2 then
    local day = math.floor(T(p[n]) / DAY)
    local k = n
    while k > 1 and math.floor(T(p[k - 1]) / DAY) == day do k = k - 1 end
    if k < n then
      local merged = self:MergePoints({ unpack(p, k, n) })
      for i = n, k + 1, -1 do p[i] = nil end
      p[k] = merged
    end
  end
  return p
end

function Data:Compact(h, watched)
  watched = watched or self:WatchedSet()
  local st = ns.db.settings
  local now = time()
  local wDetail, wKeep = now - st.detailDays * DAY, now - st.keepDays * DAY
  local oDetail, oKeep = now + DAY, now - st.otherKeepDays * DAY -- others: all daily

  for name, e in pairs(h.items) do
    local isWatched = watched[name]
    local detailCutoff = isWatched and wDetail or oDetail
    local keepCutoff = isWatched and wKeep or oKeep
    if not self:NeedsCompaction(e.p, detailCutoff, keepCutoff, not isWatched) then
      -- already clean: leave untouched
    elseif not isWatched then
      e.p = self:QuickCompact(e.p, keepCutoff)
      if #e.p == 0 then h.items[name] = nil; self:Touch(h) end
    else
    local out = {}
    local day, agg
    local function flush()
      if agg then
        table.insert(out, self.Encode(agg.t, agg.min,
          math.floor(agg.medSum / agg.count + 0.5),
          math.floor(agg.qtySum / agg.count + 0.5),
          math.floor(agg.nSum / agg.count + 0.5)))
        agg = nil
      end
    end
    for _, s in ipairs(e.p) do
      local pt = self.Decode(s)
      if pt and pt.t >= keepCutoff then
        if pt.t < detailCutoff then
          local d = math.floor(pt.t / DAY)
          if d ~= day then
            flush()
            day = d
            agg = { t = pt.t, min = pt.min, medSum = 0, qtySum = 0, nSum = 0, count = 0 }
          end
          agg.min = math.min(agg.min, pt.min)
          agg.medSum = agg.medSum + pt.median
          agg.qtySum = agg.qtySum + pt.qty
          agg.nSum = agg.nSum + pt.auctions
          agg.count = agg.count + 1
        else
          flush()
          table.insert(out, s)
        end
      end
    end
    flush()
    e.p = out
    if #out == 0 then
      h.items[name] = nil
      self:Touch(h)
    end
    end
  end

  local scans = {}
  for _, s in ipairs(h.scans) do
    if s.t >= wKeep then table.insert(scans, s) end
  end
  while #scans > 1000 do table.remove(scans, 1) end
  h.scans = scans
end

function Data:CompactAll()
  local watched = self:WatchedSet()
  for _, h in pairs(ns.db.houses) do
    self:Compact(h, watched)
  end
end

---------------------------------------------------------------------------
-- Groups: named lists of items (e.g. a crafted item + its reagents), shown
-- in the Favorites tab. Account wide, independent of auction house.
--   groups = { { name = "Elixir of the Grizzly", items = { "...", ... }, collapsed = false }, ... }
---------------------------------------------------------------------------
function Data:Groups()
  ns.db.groups = ns.db.groups or {}
  return ns.db.groups
end

function Data:GroupContains(g, name)
  for i, n in ipairs(g.items) do
    if n == name then return i end
  end
end

function Data:IsGrouped(name)
  for _, g in ipairs(self:Groups()) do
    if self:GroupContains(g, name) then return true end
  end
  return false
end

function Data:CreateGroup(name, items)
  local g = { name = name, items = items or {} }
  table.insert(self:Groups(), g)
  ns:Fire("FAVORITES_CHANGED")
  return g
end

function Data:DeleteGroup(g)
  local groups = self:Groups()
  for i, other in ipairs(groups) do
    if other == g then table.remove(groups, i) break end
  end
  ns:Fire("FAVORITES_CHANGED")
end

function Data:RenameGroup(g, name)
  g.name = name
  ns:Fire("FAVORITES_CHANGED")
end

function Data:AddToGroup(g, name)
  if not self:GroupContains(g, name) then table.insert(g.items, name) end
  ns:Fire("FAVORITES_CHANGED")
end

function Data:RemoveFromGroup(g, name)
  local i = self:GroupContains(g, name)
  if i then table.remove(g.items, i) end
  if g.product == name then g.product = nil end
  if g.qty then g.qty[name] = nil end
  if g.fixed then g.fixed[name] = nil end
  ns:Fire("FAVORITES_CHANGED")
end

---------------------------------------------------------------------------
-- Crafting: a group can be a recipe. g.product = crafted item name, every
-- other item is a reagent with g.qty[name] (default 1); g.yield = items made
-- per craft (default 1).
---------------------------------------------------------------------------
Data.AH_CUT = 0.05          -- Horde / Alliance auction houses
Data.AH_CUT_NEUTRAL = 0.15  -- goblin (Neutral) auction houses

-- AH cut for an auction house (its data table or key).
function Data:CutFor(h)
  local house = type(h) == "table" and h.house or (type(h) == "string" and h:match(" %- (.-)$"))
  return house == "Neutral" and self.AH_CUT_NEUTRAL or self.AH_CUT
end

-- Lowest price per item you can sell at without losing money after the cut.
function Data:BreakEven(paidEach, cut)
  return paidEach / (1 - (cut or self.AH_CUT))
end

function Data:IsRecipe(g)
  return g.product ~= nil and self:GroupContains(g, g.product) ~= nil and #g.items > 1
end

function Data:Reagents(g)
  local out = {}
  for _, n in ipairs(g.items) do
    if n ~= g.product then table.insert(out, n) end
  end
  return out
end

function Data:GetQty(g, name) return (g.qty and g.qty[name]) or 1 end

-- Fixed-price ingredients (bought from a vendor): g.fixed[name] = { price = copper, id = itemID }
function Data:GetFixed(g, name)
  return g.fixed and g.fixed[name]
end

function Data:SetFixedPrice(g, name, copper, itemID)
  g.fixed = g.fixed or {}
  if copper then
    local old = g.fixed[name]
    g.fixed[name] = { price = copper, id = itemID or (old and old.id) }
  else
    g.fixed[name] = nil
  end
  ns:Fire("FAVORITES_CHANGED")
end

-- Ingredients whose price comes from the AH (not fixed).
function Data:MarketReagents(g)
  local out = {}
  for _, n in ipairs(self:Reagents(g)) do
    if not self:GetFixed(g, n) then table.insert(out, n) end
  end
  return out
end
function Data:GetYield(g) return g.yield or 1 end

function Data:SetProduct(g, name)
  g.product = name
  if g.qty then g.qty[name] = nil end
  ns:Fire("FAVORITES_CHANGED")
end

function Data:SetQty(g, name, n)
  g.qty = g.qty or {}
  g.qty[name] = n
  ns:Fire("FAVORITES_CHANGED")
end

function Data:SetYield(g, n)
  g.yield = n
  ns:Fire("FAVORITES_CHANGED")
end

-- Craft cost over time: at every time any reagent got a new price, cost =
-- sum(qty * latest known lowest price) / yield. Only from the moment all
-- reagents have a price. Points look like normal points (price only).
function Data:CraftCostSeries(h, g, fromT)
  if #self:Reagents(g) == 0 then return {} end
  local fixedCost = 0
  for _, n in ipairs(self:Reagents(g)) do
    local f = self:GetFixed(g, n)
    if f then fixedCost = fixedCost + self:GetQty(g, n) * f.price end
  end
  local reagents = self:MarketReagents(g)
  local all, times, seen = {}, {}, {}
  for i, n in ipairs(reagents) do
    all[i] = self:GetSeries(h, n, 0)
    for _, p in ipairs(all[i]) do
      if not seen[p.t] then seen[p.t] = true; table.insert(times, p.t) end
    end
  end
  if #reagents == 0 then
    -- only vendor ingredients: constant cost, drawn wherever the product has prices
    for _, p in ipairs(self:GetSeries(h, g.product, 0)) do table.insert(times, p.t) end
  end
  table.sort(times)
  local idx, out, yield = {}, {}, self:GetYield(g)
  for i = 1, #reagents do idx[i] = 0 end
  for _, t in ipairs(times) do
    local cost, complete = fixedCost, true
    for i, n in ipairs(reagents) do
      local pts = all[i]
      while idx[i] < #pts and pts[idx[i] + 1].t <= t do idx[i] = idx[i] + 1 end
      local p = pts[idx[i]]
      if not p then complete = false break end
      cost = cost + self:GetQty(g, n) * p.min
    end
    if complete and t >= (fromT or 0) then
      local c = math.floor(cost / yield + 0.5)
      table.insert(out, { t = t, min = c, median = c, qty = 0, auctions = 0 })
    end
  end
  return out
end

-- Current numbers: sell price, craft cost, profit after AH cut (nil if unknown).
function Data:CraftNow(h, g)
  local last = self:GetLastPoint(h, g.product)
  local cost = self:CraftCostSeries(h, g, 0)
  cost = cost[#cost]
  if not (last and cost) then return nil end
  local profit = last.min * (1 - self:CutFor(h)) - cost.min
  return last.min, cost.min, profit
end

---------------------------------------------------------------------------
-- Ordering (drag & drop / move up-down in the Favorites tab)
---------------------------------------------------------------------------
local function MoveInList(list, from, to)
  if from == to or not list[from] then return end
  local v = table.remove(list, from)
  if to > from then to = to - 1 end -- the list shrank above the target
  to = math.max(1, math.min(to, #list + 1))
  table.insert(list, to, v)
end

local function IndexOf(list, v)
  for i, x in ipairs(list) do if x == v then return i end end
end

-- Move group g so it ends up before position `to` (1..#groups+1).
function Data:MoveGroup(g, to)
  MoveInList(self:Groups(), IndexOf(self:Groups(), g), to)
  ns:Fire("FAVORITES_CHANGED")
end

function Data:MoveItemInGroup(g, name, to)
  MoveInList(g.items, IndexOf(g.items, name), to)
  ns:Fire("FAVORITES_CHANGED")
end

-- Favorites that are in no group, in your order (new ones at the end, A-Z).
function Data:FavoriteOrder()
  ns.db.favOrder = ns.db.favOrder or {}
  local order, seen, out = ns.db.favOrder, {}, {}
  for _, name in ipairs(order) do
    if ns.db.favorites[name] and not seen[name] then seen[name] = true; out[#out + 1] = name end
  end
  local new = {}
  for name in pairs(ns.db.favorites) do
    if not seen[name] then new[#new + 1] = name end
  end
  table.sort(new)
  for _, name in ipairs(new) do out[#out + 1] = name end
  ns.db.favOrder = out -- forget removed favorites, remember new ones
  return out
end

function Data:MoveFavorite(name, to)
  local order = self:FavoriteOrder()
  MoveInList(order, IndexOf(order, name), to)
  ns:Fire("FAVORITES_CHANGED")
end
