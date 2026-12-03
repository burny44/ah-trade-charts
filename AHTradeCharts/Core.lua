local ADDON, ns = ...

ns.VERSION = "1.0.0"
ns.CALLER_ID = "AH Trade Charts"

ns.GetItemInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
ns.GetItemIcon = (C_Item and C_Item.GetItemIconByID) or GetItemIcon

---------------------------------------------------------------------------
-- Tiny event dispatcher + internal callbacks
---------------------------------------------------------------------------
local eventFrame = CreateFrame("Frame")
local handlers = {}

function ns:On(event, fn)
  if not handlers[event] then
    handlers[event] = {}
    eventFrame:RegisterEvent(event)
  end
  table.insert(handlers[event], fn)
end

eventFrame:SetScript("OnEvent", function(_, event, ...)
  for _, fn in ipairs(handlers[event]) do
    fn(...)
  end
end)

local callbacks = {}
function ns:Listen(name, fn)
  callbacks[name] = callbacks[name] or {}
  table.insert(callbacks[name], fn)
end
function ns:Fire(name, ...)
  for _, fn in ipairs(callbacks[name] or {}) do
    fn(...)
  end
end

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------
function ns.Print(...)
  print("|cff33ccffAH Trade Charts|r:", ...)
end

function ns.Debug(...)
  if ns.db and ns.db.settings.debug then
    print("|cff888888AHTC debug:|r", ...)
  end
end

function ns.FormatMoney(copper)
  copper = math.floor((copper or 0) + 0.5)
  local g = math.floor(copper / 10000)
  local s = math.floor((copper % 10000) / 100)
  local c = copper % 100
  local parts = {}
  if g > 0 then
    table.insert(parts, "|cffffd700" .. (BreakUpLargeNumbers and BreakUpLargeNumbers(g) or g) .. "g|r")
  end
  if s > 0 or (g > 0 and c > 0) then
    table.insert(parts, "|cffc7c7cf" .. s .. "s|r")
  end
  if g == 0 and (c > 0 or s == 0) then
    table.insert(parts, "|cffeda55f" .. c .. "c|r")
  end
  return table.concat(parts, " ")
end

-- "1g 20s 5c", "20s", "1g5s" -> copper. Plain numbers are rejected (ambiguous).
function ns.ParseMoney(text)
  text = (text or ""):lower():gsub("%s+", "")
  if text == "" then return nil end
  local total, rest = 0, text
  for num, unit in text:gmatch("(%d+%.?%d*)([gsc])") do
    local n = tonumber(num)
    total = total + n * (unit == "g" and 10000 or unit == "s" and 100 or 1)
  end
  rest = text:gsub("%d+%.?%d*[gsc]", "")
  if rest ~= "" or total <= 0 then return nil end
  return math.floor(total + 0.5)
end

-- Profit/loss: the whole amount green (+) or red (-), so the sign is obvious.
function ns.SignedMoney(c)
  c = math.floor((c or 0) + 0.5)
  local plain = ns.FormatMoney(math.abs(c)):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
  if c < 0 then return "|cffff4444-" .. plain .. "|r" end
  return "|cff44ff44+" .. plain .. "|r"
end

function ns.FormatAgo(t)
  if not t then return "never" end
  local d = time() - t
  if d < 60 then return "just now" end
  if d < 3600 then return math.floor(d / 60) .. "m ago" end
  if d < 86400 then return math.floor(d / 3600) .. "h ago" end
  return math.floor(d / 86400) .. "d ago"
end

---------------------------------------------------------------------------
-- Realm + auction house detection
---------------------------------------------------------------------------
-- The per-character server name (on WoW Forever this is just a suffix of the
-- character's name, e.g. Rocky-Boarboa, not a shared realm).
local function CharacterRealmName()
  local r = GetNormalizedRealmName and GetNormalizedRealmName()
  if not r or r == "" then r = GetRealmName() end
  if not r or r == "" then
    local _, realm = UnitFullName("player")
    r = realm
  end
  if r == "" then r = nil end
  return r
end

-- Regions with unique character names (WoW Forever): there are no shared
-- realms, auction houses are shared per ruleset (+ faction).
local function UsesRulesetAH()
  return RegionalUniqueNamesEnabled and RegionalUniqueNamesEnabled() and true or false
end

function ns.RulesetName()
  local ok, name = pcall(function()
    local E = Enum.GameRule
    local function on(k) return E[k] and C_GameRules.IsGameRuleActive(E[k]) end
    if on("PvPRuleset") and on("RPRuleset") then return "RPPvP" end
    if on("PvPRuleset") then return "PvP" end
    if on("RPRuleset") then return "RP" end
    if on("HardcoreRuleset") then return "HC" end
    return "PvE"
  end)
  return ok and name or "PvE"
end

-- Identifies whose auction house data this is (first half of the AH key).
function ns.GetRealm()
  if UsesRulesetAH() then return ns.RulesetName() end
  return CharacterRealmName() or "Unknown realm"
end

-- Older versions stored data under the character's suffix ("Boarboa - Horde").
-- Merge those into the shared ruleset AH. Runs per character, whenever its
-- suffix is known; harmless once done.
function ns.MigrateCharacterRealm()
  if not (ns.db and UsesRulesetAH()) then return end
  local old = CharacterRealmName()
  local new = ns.RulesetName()
  if not old or old == new then return end
  for _, house in ipairs({ "Alliance", "Horde", "Neutral", "Unknown" }) do
    local oldKey, newKey = ns.HouseKey(old, house), ns.HouseKey(new, house)
    if ns.db.houses[oldKey] then
      ns.Data:MergeHouse(oldKey, newKey)
      if ns.db.imported and ns.db.imported[oldKey] then
        ns.db.imported[newKey] = ns.db.imported[newKey] or ns.db.imported[oldKey]
        ns.db.imported[oldKey] = nil
      end
      if ns.db.lastView == oldKey then ns.db.lastView = newKey end
      ns.Print(("moved price data from '%s' to the shared %s auction house."):format(oldKey, house))
      ns:Fire("DATA_CHANGED", newKey)
    end
  end
end

-- What to show for an AH key: just the house ("Horde") unless you have data
-- from more than one ruleset, then "PvP Horde".
function ns.HouseLabel(key)
  if not key then return "none yet" end
  local realm, house = key:match("^(.*) %- (.-)$")
  if not realm then return key end
  local realms = {}
  for k in pairs(ns.db.houses) do
    local r = k:match("^(.*) %- ")
    if r then realms[r] = true end
  end
  local n = 0
  for _ in pairs(realms) do n = n + 1 end
  local label = house == "Neutral" and "Neutral (goblin)" or house
  if n > 1 then label = realm .. " " .. label end
  return label
end

-- Goblin (neutral) auction houses: Booty Bay, Gadgetzan, Everlook.
-- Map IDs cover classic and modern map numbering; names are an English fallback.
local NEUTRAL_MAPS = {
  [1434] = true, [1446] = true, [1452] = true,           -- classic: STV, Tanaris, Winterspring
  [50] = true, [210] = true, [224] = true, [71] = true, [83] = true, -- modern numbering
}
local NEUTRAL_NAMES = {
  ["Booty Bay"] = true, ["Gadgetzan"] = true, ["Everlook"] = true,
  ["Tanaris"] = true, ["Winterspring"] = true,
  ["Stranglethorn Vale"] = true, ["Cape of Stranglethorn"] = true,
}

function ns.DetectHouse()
  local map = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
  if map and NEUTRAL_MAPS[map] then return "Neutral" end
  for _, z in ipairs({ GetSubZoneText() or "", GetZoneText() or "", GetRealZoneText() or "" }) do
    if NEUTRAL_NAMES[z] then return "Neutral" end
  end
  return UnitFactionGroup("player") or "Unknown"
end

function ns.HouseKey(realm, house)
  return realm .. " - " .. house
end

-- The AH you would normally use: own realm, own faction.
function ns.HomeKey()
  return ns.HouseKey(ns.GetRealm(), UnitFactionGroup("player") or "Unknown")
end

---------------------------------------------------------------------------
-- Saved data (account wide)
---------------------------------------------------------------------------
local DEFAULTS = {
  settings = {
    detailDays = 14,     -- favorites/group items: every point for this long, then 1/day
    keepDays = 365,      -- favorites/group items: history kept this long
    otherKeepDays = 30,  -- all other items: 1 point/day, kept this long
    recordAll = true,  -- false = only record favorites from full scans
    debug = false,
    minimap = { hide = false },
  },
  favorites = {},      -- [item name] = true, shared by all auction houses
  houses = {},         -- [realm - house] = { realm, house, items, scans }
}

local function ApplyDefaults(dst, src)
  for k, v in pairs(src) do
    if dst[k] == nil then
      if type(v) == "table" then
        dst[k] = {}
        ApplyDefaults(dst[k], v)
      else
        dst[k] = v
      end
    elseif type(v) == "table" and type(dst[k]) == "table" then
      ApplyDefaults(dst[k], v)
    end
  end
end

ns:On("ADDON_LOADED", function(name)
  if name ~= ADDON then return end
  AHTradeChartsDB = AHTradeChartsDB or {}
  ApplyDefaults(AHTradeChartsDB, DEFAULTS)
  ns.db = AHTradeChartsDB
  ns.db.version = 2
end)

ns:On("PLAYER_LOGOUT", function()
  if ns.db then
    ns.Data:CompactAll()
    ns.Ledger:PurgeDeleted()
  end
end)

ns:On("PLAYER_ENTERING_WORLD", function() ns.MigrateCharacterRealm() end)
ns:On("AUCTION_HOUSE_SHOW", function() ns.MigrateCharacterRealm() end)

ns:On("PLAYER_LOGIN", function()
  ns.Capture:Init()
  ns.UI:InitMinimap()
  if not ns.db.welcomed then -- only the very first time
    ns.db.welcomed = true
    ns.Print("loaded. Open the auction house and use the Charts tab, or click the minimap coin / type /ahtc.")
  end
end)

---------------------------------------------------------------------------
-- Slash command
---------------------------------------------------------------------------
local function Help()
  ns.Print("commands:")
  print("  /ahtc - toggle the chart window")
  print("  /ahtc <item link | name> - open chart / search")
  print("  /ahtc fav <item link | name> - toggle favorite")
  print("  /ahtc status - show what has been recorded")
  print("  /ahtc refresh - search the AH for all favorites and group items")
  print("  /ahtc import - (re)import Auctionator's price history for this realm/faction")
  print("  /ahtc debug - toggle capture debug messages")
  print("  /ahtc minimap - show/hide the minimap button")
  print("  /ahtc favonly on|off - record only favorites from full scans")
  print("  /ahtc detail <days> - favorites/groups: keep every point this long, then 1/day (now " .. ns.db.settings.detailDays .. ")")
  print("  /ahtc keep <days> - favorites/groups: days of history (now " .. ns.db.settings.keepDays .. ")")
  print("  /ahtc keepother <days> - all other items: days of daily history (now " .. ns.db.settings.otherKeepDays .. ")")
  print("  /ahtc wipe confirm - delete history of the AH shown in the window")
end

local function NameFromText(text)
  return text:match("|h%[(.-)%]|h") or text
end

SLASH_AHTRADECHARTS1 = "/ahtc"
SLASH_AHTRADECHARTS2 = "/ahcharts"
SlashCmdList.AHTRADECHARTS = function(msg)
  msg = strtrim(msg or "")
  local cmd, rest = msg:match("^(%S+)%s*(.-)$")
  cmd = cmd and cmd:lower()

  if msg == "" then
    ns.UI:Toggle()
  elseif cmd == "help" then
    Help()
  elseif cmd == "status" then
    ns.Print(("realm '%s', you are %s, AH here would be '%s'."):format(
      ns.GetRealm(), UnitFactionGroup("player") or "?", ns.HouseKey(ns.GetRealm(), ns.DetectHouse())))
    local any = false
    for key, h in pairs(ns.db.houses) do
      any = true
      local items, points = ns.Data:Stats(h)
      local last = h.scans[#h.scans]
      print(("  %s: %d items, %d points, %d scans, last %s"):format(
        key, items, points, #h.scans, last and ns.FormatAgo(last.t) or "never"))
    end
    if not any then print("  nothing recorded yet - open the AH and run Auctionator's Full Scan.") end
    ns.Print("Auctionator: " .. (ns.Capture.auctionatorHooked and "connected" or "NOT found")
      .. ", AH API: " .. (ns.Capture.ahAPI or "NONE"))
  elseif cmd == "refresh" then
    ns.Refresh:RefreshAll()
  elseif cmd == "import" then
    ns.Import:Run(true)
  elseif cmd == "debug" then
    ns.db.settings.debug = not ns.db.settings.debug
    ns.Print("debug " .. (ns.db.settings.debug and "on" or "off"))
  elseif cmd == "minimap" then
    ns.db.settings.minimap.hide = not ns.db.settings.minimap.hide
    ns.UI:UpdateMinimap()
  elseif cmd == "fav" and rest ~= "" then
    local name = NameFromText(rest)
    local isFav = ns.Data:ToggleFavorite(name)
    ns.Print(("%s %s favorites."):format(name, isFav and "added to" or "removed from"))
  elseif cmd == "favonly" then
    ns.db.settings.recordAll = (rest:lower() ~= "on")
    ns.Print("full scans record " .. (ns.db.settings.recordAll and "ALL items." or "only favorites."))
  elseif cmd == "detail" and tonumber(rest) then
    ns.db.settings.detailDays = math.max(1, tonumber(rest))
    ns.Data:CompactAll()
    ns.Print("detail days set to " .. ns.db.settings.detailDays)
  elseif cmd == "keepother" and tonumber(rest) then
    ns.db.settings.otherKeepDays = math.max(1, tonumber(rest))
    ns.Data:CompactAll()
    ns.Print("other items: keep days set to " .. ns.db.settings.otherKeepDays)
    ns:Fire("DATA_CHANGED")
  elseif cmd == "keep" and tonumber(rest) then
    ns.db.settings.keepDays = math.max(1, tonumber(rest))
    ns.Data:CompactAll()
    ns.Print("keep days set to " .. ns.db.settings.keepDays)
  elseif cmd == "wipe" then
    local key = ns.UI:GetViewKey()
    if rest == "confirm" then
      ns.db.houses[key] = nil
      ns.Print("history wiped for " .. key .. " (favorites kept).")
      ns:Fire("DATA_CHANGED")
    else
      ns.Print("type '/ahtc wipe confirm' to delete all history of " .. key .. ".")
    end
  else
    ns.UI:Show()
    ns.UI:SetSearch(NameFromText(msg))
  end
end
