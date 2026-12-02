-- Minimal stand-in for the WoW UI API, enough to load the addon's window code
-- outside the game. Every frame/texture/fontstring is a "stub": unknown
-- capitalized methods are no-ops; SetText/SetScript/SetShown are recorded.
local S = { created = {}, all = {} }
unpack = unpack or table.unpack
wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
math.log10 = math.log10 or function(x) return math.log(x, 10) end
date = os.date
time = function(t) if t then return os.time(t) end return S.now or 1764590000 end
GetTime = function() return S.clock or 0 end
strtrim = function(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
GetMoney = function() return 100000 end
GetCursorPosition = function() return S.cursorX or 0, S.cursorY or 0 end
IsControlKeyDown = function() return false end
UnitName = function() return "Tester" end
UnitFactionGroup = function() return "Horde" end
UISpecialFrames = {}
ITEM_QUALITY_COLORS = {}
SlashCmdList = {}
C_Timer = { After = function(_, fn) fn() end, NewTicker = function() return { Cancel = function() end } end }

function S.stub()
  local o = {}
  S.all[#S.all + 1] = o
  return setmetatable(o, { __index = function(t, k)
    if k == "GetWidth" then return function() return 250 end end
    if k == "GetHeight" then return function() return 300 end end
    if k == "GetLeft" then return function() return 0 end end
    if k == "GetCenter" then return function() return 0, rawget(t, "_cy") or 0 end end
    if k == "GetEffectiveScale" then return function() return 1 end end
    if k == "GetText" then return function() return rawget(t, "_text") or "" end end
    if k == "SetText" then return function(_, v) rawset(t, "_text", v) end end
    if k == "SetScript" then return function(_, n, fn) rawset(t, "_" .. n, fn) end end
    if k == "IsMouseOver" then return function() return rawget(t, "_over") or false end end
    if k == "IsShown" or k == "IsVisible" then return function() return rawget(t, "_shown") ~= false end end
    if k == "Show" then return function() rawset(t, "_shown", true) end end
    if k == "Hide" then return function() rawset(t, "_shown", false) end end
    if k == "SetShown" then return function(_, v) rawset(t, "_shown", v and true or false) end end
    if k == "GetValue" then return function() return 0 end end
    if k == "GetFrameLevel" then return function() return 1 end end
    if type(k) ~= "string" or not k:match("^%u") then return nil end
    return function() return S.stub() end
  end })
end
CreateFrame = function() local f = S.stub(); S.created[#S.created + 1] = f; return f end
UIParent, GameTooltip = S.stub(), S.stub()

-- click a button by its label
function S.click(label)
  for _, f in ipairs(S.created) do
    if rawget(f, "_text") == label and rawget(f, "_OnClick") then rawget(f, "_OnClick")(f, "LeftButton") return true end
  end
  error("no button " .. label)
end

-- list rows currently showing an entry
function S.rows()
  local out = {}
  for _, f in ipairs(S.created) do
    if rawget(f, "entry") and rawget(f, "_shown") ~= false then out[#out + 1] = f end
  end
  return out
end

function S.rowFor(pred)
  for _, r in ipairs(S.rows()) do if pred(rawget(r, "entry")) then return r end end
end

-- Minimal addon namespace + load the given files.
function S.load(files)
  local ns = {
    Print = function(...) print("  chat:", ...) end, Debug = function() end,
    FormatMoney = function(c) return tostring(math.floor(c or 0)) .. "c" end,
    SignedMoney = function(c) return (c < 0 and "-" or "+") .. math.abs(math.floor(c)) .. "c" end,
    FormatAgo = function() return "now" end, GetItemIcon = function() return 1 end,
    GetItemInfo = function() return nil end,
    HomeKey = function() return "PvE - Horde" end, HouseLabel = function(k) return k or "none" end,
    Capture = { auctionatorHooked = true, currentKey = "PvE - Horde", IsBusy = function() return false end },
    Refresh = { Queue = function() return 0 end, Status = function() end, Available = function() return true end, RefreshAll = function() end },
    Buy = { Open = function() end, IsSearching = function() return false end },
  }
  local listeners = {}
  function ns:On() end
  function ns:Listen(n, fn) listeners[n] = listeners[n] or {}; table.insert(listeners[n], fn) end
  function ns:Fire(n, ...) for _, fn in ipairs(listeners[n] or {}) do fn(...) end end
  for _, f in ipairs(files) do assert(loadfile("AHTradeCharts/" .. f))("AHTradeCharts", ns) end
  return ns
end

return S
