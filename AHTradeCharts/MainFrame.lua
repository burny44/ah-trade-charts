local ADDON, ns = ...

local UI = {}
ns.UI = UI

local ROW_H = 30
local LEFT_W = 250
local HOUR, DAY = 3600, 86400
-- days: period length (nil = everything). res: chart resolution
-- (nil = every data point, to the minute; HOUR / DAY = one point per hour / day).
local RANGES = {
  { label = "1D", days = 1, res = nil },
  { label = "7D", days = 7, res = HOUR },
  { label = "14D", days = 14, res = DAY },
  { label = "30D", days = 30, res = DAY },
  { label = "90D", days = 90, res = DAY },
  { label = "All", days = nil, res = DAY },
}

-- Where the content sits inside the auction house frame (left, top, right,
-- bottom). The standalone window uses the same, so both look identical.
local AH_INSETS = { 14, -66, -8, 30 }
local DEFAULT_SIZE = { 800, 538 } -- modern AH frame size; replaced by the real one once seen

local frame
local results = {}
local offset = 0
local favoritesOnly = false
local logMode = false -- "Log" tab: trade log instead of charts
local logSel          -- selected trade in the Log tab (nil = all log entries)
local selected = {}      -- ordered item names; more than one = compare mode
local MAX_COMPARE = 8
local relative = false

local function SelectedIndex(name)
  for i, n in ipairs(selected) do
    if n == name then return i end
  end
end
local rangeIndex = 2
local periodOffset = 0 -- 0 = current period, 1 = the one before, ...

-- Calendar-aligned period: 1D = today (00:00 until now), 7D = the last 7 days
-- including today, ... The arrows step back/forward one whole period.
local function Period()
  local r = RANGES[rangeIndex]
  local now = time()
  if not r.days then return 0, now, r.res, "all recorded data" end
  local tz = ns.Chart.TZOffset(now)
  local todayStart = math.floor((now + tz) / DAY) * DAY - tz
  local periodEnd = todayStart + DAY - periodOffset * r.days * DAY
  local periodStart = periodEnd - r.days * DAY
  local label
  if r.days == 1 then
    label = periodOffset == 0 and ("today, " .. date("%d %b", periodStart)) or date("%a %d %b", periodStart)
  else
    label = date("%d %b", periodStart) .. " - " .. date("%d %b", periodEnd - 1)
  end
  return periodStart, math.min(periodEnd, now), r.res, label
end
local viewKey

local function QualityColor(q)
  local c = q and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
  if c then return c.r, c.g, c.b end
  return 1, 1, 1
end

local function ViewHouse()
  return viewKey and ns.Data:GetHouse(viewKey)
end

-- id/link/quality for a name: prefer the viewed AH, else any AH.
local function ItemInfo(name)
  local e = ns.Data:GetItem(ViewHouse(), name)
  if e and e.id then return e.id, e.l, e.q end
  return ns.Data:FindItemInfo(name)
end

function UI:GetViewKey()
  return viewKey or ns.HomeKey()
end

---------------------------------------------------------------------------
-- Item list
---------------------------------------------------------------------------
local function VisibleRows()
  return math.max(1, math.floor(frame.list:GetHeight() / ROW_H))
end

-- results: list entries { kind = "item", name, indent } | { kind = "group", group } | { kind = "label", text }
local selectedGroup -- group currently charted (header highlight)
local craftGroup    -- recipe group shown as sell price vs. craft cost

local function SignedMoney(c) return ns.SignedMoney(c) end

local function SetRowLayout(row, kind)
  if kind == "trade" or kind == "ledgerall" then kind = "group" end
  row.name:ClearAllPoints()
  if kind == "item" then
    row.name:SetPoint("TOPLEFT", row.icon, "TOPRIGHT", 6, -1)
    row.name:SetPoint("RIGHT", row.fav, "LEFT", -2, 0)
  elseif kind == "group" then
    row.name:SetPoint("LEFT", row.icon, "RIGHT", 6, 0)
    row.name:SetPoint("RIGHT", row.count, "LEFT", -4, 0)
  else
    row.name:SetPoint("LEFT", row, "LEFT", 6, 0)
    row.name:SetPoint("RIGHT", row, "RIGHT", -4, 0)
  end
  row.count:SetShown(kind == "group")
  row.price:SetShown(kind == "item")
end

local function RefreshRows()
  if not (frame and frame.scroll) then return end
  local h = ViewHouse()
  local visible = VisibleRows()
  for i, row in ipairs(frame.rows) do
    local entry = results[offset + i]
    row.entry = entry
    if entry and i <= visible then
      row.icon:ClearAllPoints()
      row.icon:SetPoint("LEFT", entry.indent and 16 or 2, 0)
      SetRowLayout(row, entry.kind)
      if entry.kind == "item" then
        local name = entry.name
        local id, _, quality = ItemInfo(name)
        local g = entry.group
        local recipe = g and ns.Data:IsRecipe(g)
        local fixed = g and ns.Data:GetFixed(g, name)
        if fixed and not id then id = fixed.id end
        row.icon:SetSize(24, 24)
        row.icon:SetTexture(id and ns.GetItemIcon(id) or 134400)
        row.icon:Show()
        row.name:SetFontObject("GameFontNormalSmall")
        local prefix = ""
        if recipe and g.product ~= name then
          prefix = ("|cffcccccc%sx|r "):format(ns.Data:GetQty(g, name))
        end
        row.name:SetText(prefix .. name)
        row.name:SetTextColor(QualityColor(quality))
        local last = ns.Data:GetLastPoint(h, name)
        local tag = (g and g.product == name) and "|cff44ff44crafted|r  " or ""
        if fixed then
          row.price:SetText("|cff88ccffvendor|r  " .. ns.FormatMoney(fixed.price))
        elseif last then
          row.price:SetText(tag .. ns.FormatMoney(last.min) .. "  |cff888888" .. ns.FormatAgo(last.t) .. "|r")
        else
          row.price:SetText(tag .. "|cff888888no data on this AH|r")
        end
        row.fav:SetShown(ns.Data:IsFavorite(name))
        local si = SelectedIndex(name)
        if si then
          local c = #selected > 1 and ns.Chart.PALETTE[si] or { 0.2, 0.5, 1 }
          row.selected:SetColorTexture(c[1], c[2], c[3], 0.28)
        end
        row.selected:SetShown(si ~= nil)
      elseif entry.kind == "group" then
        local g = entry.group
        row.icon:SetSize(16, 16)
        row.icon:SetTexture(g.collapsed and "Interface\\Buttons\\UI-PlusButton-Up" or "Interface\\Buttons\\UI-MinusButton-Up")
        row.icon:Show()
        row.name:SetFontObject("GameFontNormal")
        row.name:SetText(g.name)
        row.name:SetTextColor(1, 0.82, 0)
        local countText = ("|cff888888%d %s|r"):format(#g.items, #g.items == 1 and "item" or "items")
        if ns.Data:IsRecipe(g) then
          local _, _, profit = ns.Data:CraftNow(h, g)
          if profit then countText = SignedMoney(profit) end
        end
        row.count:SetText(countText)
        row.fav:Hide()
        row.selected:SetColorTexture(1, 0.82, 0, 0.15)
        row.selected:SetShown(selectedGroup == g and (#selected > 0 or craftGroup == g))
      elseif entry.kind == "ledgerall" or entry.kind == "trade" then
        local tr = entry.trade
        row.icon:SetSize(20, 20)
        row.icon:SetTexture(tr and "Interface\\Icons\\INV_Misc_Coin_02"
          or entry.deletedView and "Interface\\Icons\\INV_Misc_Bag_EnchantedRunecloth"
          or "Interface\\Icons\\INV_Misc_Note_01")
        row.icon:Show()
        row.name:SetFontObject("GameFontNormal")
        if tr then
          row.name:SetText(tr.name)
          row.name:SetTextColor(1, 1, 1)
          if #tr.parts > 0 or #tr.vendor > 0 then
            row.count:SetText(SignedMoney(ns.Ledger:Summary(tr).profit))
          else
            row.count:SetText("|cff888888empty|r")
          end
        elseif entry.deletedView then
          row.name:SetText("Deleted entries")
          row.name:SetTextColor(0.6, 0.6, 0.6)
          row.count:SetText("|cff888888" .. #ns.Ledger:Deleted() .. "|r")
        else
          row.name:SetText("All log entries")
          row.name:SetTextColor(1, 0.82, 0)
          row.count:SetText("|cff888888" .. #ns.Ledger:Unassigned() .. "|r")
        end
        row.fav:Hide()
        row.selected:SetColorTexture(1, 0.82, 0, 0.15)
        row.selected:SetShown(logSel == (entry.deletedView and ns.LogView.DELETED or tr))
      else -- label
        row.icon:Hide()
        row.name:SetFontObject("GameFontDisable")
        row.name:SetText(entry.text)
        row.name:SetTextColor(0.6, 0.6, 0.6)
        row.price:SetText("")
        row.fav:Hide()
        row.selected:Hide()
      end
      row:Show()
    else
      row:Hide()
    end
  end
  local maxOffset = math.max(0, #results - visible)
  frame.scroll:SetMinMaxValues(0, maxOffset)
  frame.scroll:SetShown(maxOffset > 0)
  local items = 0
  for _, e in ipairs(results) do if e.kind == "item" then items = items + 1 end end
  if logMode then
    local n = #ns.Ledger:Trades()
    frame.count:SetText(n .. (n == 1 and " trade" or " trades"))
  else
    frame.count:SetText(items .. " items")
  end
end

local function SetOffset(v)
  local maxOffset = math.max(0, #results - VisibleRows())
  offset = math.max(0, math.min(maxOffset, math.floor(v + 0.5)))
  if frame.scroll:GetValue() ~= offset then
    frame.scroll:SetValue(offset)
  end
  RefreshRows()
end

-- Favorites tab: groups (with their items) first, then favorites not in any group.
local function BuildFavoriteEntries(text)
  text = (text or ""):lower()
  local function match(name) return text == "" or name:lower():find(text, 1, true) ~= nil end
  local out = {}
  local groups = ns.Data:Groups()
  for _, g in ipairs(groups) do
    local groupMatch = match(g.name)
    local items = {}
    for _, name in ipairs(g.items) do
      if groupMatch or match(name) then table.insert(items, name) end
    end
    if groupMatch or #items > 0 then
      table.insert(out, { kind = "group", group = g })
      if not g.collapsed then
        for _, name in ipairs(items) do
          table.insert(out, { kind = "item", name = name, indent = true, group = g })
        end
      end
    end
  end
  local rest = {}
  for _, name in ipairs(ns.Data:FavoriteOrder()) do -- your order (drag & drop)
    if not ns.Data:IsGrouped(name) and match(name) then table.insert(rest, name) end
  end
  if #rest > 0 and #groups > 0 then
    table.insert(out, { kind = "label", text = "Other favorites" })
  end
  for _, name in ipairs(rest) do table.insert(out, { kind = "item", name = name }) end
  return out
end

function UI:RefreshList()
  if not frame then return end
  local h = ViewHouse()
  frame.houseButton:SetText("AH: " .. ns.HouseLabel(viewKey))
  -- only worth showing once there is data from more than one auction house
  local multi = #ns.Data:HouseKeys() > 1
  if multi ~= frame.houseButton:IsShown() or not frame.searchPlaced then
    frame.searchPlaced = true
    frame.houseButton:SetShown(multi)
    frame.search:ClearAllPoints()
    if multi then
      frame.search:SetPoint("TOPLEFT", frame.houseButton, "BOTTOMLEFT", 6, -4)
    else
      frame.search:SetPoint("TOPLEFT", frame.content, "TOPLEFT", 10, -4)
      frame.houseMenu:Hide()
    end
  end
  if logMode then
    results = { { kind = "ledgerall" } }
    local text = frame.search:GetText():lower()
    local trades = ns.Ledger:Trades()
    for i = #trades, 1, -1 do -- newest first
      local tr = trades[i]
      if text == "" or tr.name:lower():find(text, 1, true) then
        table.insert(results, { kind = "trade", trade = tr })
      end
    end
    if #ns.Ledger:Deleted() > 0 then
      table.insert(results, { kind = "ledgerall", deletedView = true })
    end
    ns.LogView:Refresh()
  elseif favoritesOnly then
    results = BuildFavoriteEntries(frame.search:GetText())
  else
    -- reuse the list unless the AH, the search text or the set of items changed
    local text, ver = frame.search:GetText(), ns.Data:ListVersion(h)
    local c = UI.allCache
    if c and c.h == h and c.text == text and c.ver == ver then
      results = c.results
    else
      results = {}
      for _, name in ipairs(ns.Data:Search(h, text, false)) do
        results[#results + 1] = { kind = "item", name = name }
      end
      UI.allCache = { h = h, text = text, ver = ver, results = results }
    end
  end
  local live = ns.Refresh:Available() and true or false -- at the auction house
  frame.newGroup:SetShown(favoritesOnly)
  frame.newTrade:SetShown(logMode)
  frame.refreshAll:SetShown(favoritesOnly and live)
  frame.refreshAll:SetEnabled(live)
  UI:UpdateBuyButton()
  SetOffset(offset)
  local items = (h and next(h.items)) and 1 or 0
  local last = h and h.scans[#h.scans]
  local imported = ns.db.imported and ns.db.imported[viewKey or ""]
  if live then
    frame.status:SetText(("Last full scan: %s     Auctionator: %s"):format(
      last and ns.FormatAgo(last.t) or "never - run Full Scan in the Auctionator tab",
      ns.Capture.auctionatorHooked and "|cff00ff00connected|r" or "|cffff4444not found|r"))
  else
    frame.status:SetText(("Last full scan: %s     |cff88ccffOpen the auction house to refresh prices or buy.|r"):format(
      last and ns.FormatAgo(last.t) or "never"))
  end
  -- an active search that hides everything must say so (easy to miss)
  local search = frame.search:GetText()
  local filteredOut = search ~= "" and (#results == 0 or (logMode and #results <= 1))
  frame.searchHint:SetShown(filteredOut and not logMode)
  if filteredOut and not logMode then
    frame.searchHint:SetText(("Nothing matches \"%s\".\n\nClear the search box (the x on the right) to see everything."):format(search))
  end
  frame.emptyHint:SetShown(items == 0 and not favoritesOnly and not logMode and not filteredOut)
  frame.favHint:SetShown(favoritesOnly and #results == 0 and not filteredOut)
end

---------------------------------------------------------------------------
-- Popup menu + name prompt
---------------------------------------------------------------------------
-- entries: { { text =, func =, title = bool }, ... }
function UI:ShowMenu(entries)
  local menu = frame.popup
  for i, e in ipairs(entries) do
    local b = menu.buttons[i]
    if not b then
      b = CreateFrame("Button", nil, menu)
      b:SetHeight(18)
      b:SetPoint("TOPLEFT", 6, -6 - (i - 1) * 18)
      b:SetPoint("RIGHT", -6, 0)
      b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      b.text:SetPoint("LEFT", 4, 0)
      b.text:SetPoint("RIGHT", -4, 0)
      b.text:SetJustifyH("LEFT")
      b.text:SetWordWrap(false)
      b.hl = b:CreateTexture(nil, "HIGHLIGHT")
      b.hl:SetAllPoints()
      b.hl:SetColorTexture(1, 1, 1, 0.12)
      b:SetScript("OnClick", function(self)
        menu:Hide()
        if self.func then self.func() end
      end)
      menu.buttons[i] = b
    end
    b.func = e.func
    b.text:SetText(e.title and ("|cffffd100" .. e.text .. "|r") or e.text)
    b:EnableMouse(not e.title)
    b:Show()
  end
  for i = #entries + 1, #menu.buttons do menu.buttons[i]:Hide() end
  menu:SetHeight(12 + #entries * 18)
  local x, y = GetCursorPosition()
  local scale = menu:GetEffectiveScale()
  menu:ClearAllPoints()
  menu:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x / scale - 4, y / scale + 4)
  menu:Show()
end

-- acceptLinks: Shift-clicking an item fills in its name (and remembers its ID).
function UI:Prompt(title, default, onAccept, acceptLinks)
  local p = frame.prompt
  p.title:SetText(title)
  p.edit:SetText(default or "")
  p.onAccept = onAccept
  p.acceptLinks = acceptLinks
  p.linkedID, p.linkedName = nil, nil
  p:Show()
  p.edit:SetFocus()
  p.edit:HighlightText()
end

local MAX_GROUPS_IN_MENU = 15

-- Second level: groups this item isn't in yet.
local function AddToGroupMenu(name)
  local entries = { { text = "Add " .. name .. " to:", title = true } }
  local shown, hidden = 0, 0
  for _, g in ipairs(ns.Data:Groups()) do
    if not ns.Data:GroupContains(g, name) then
      if shown < MAX_GROUPS_IN_MENU then
        table.insert(entries, { text = g.name, func = function()
          ns.Data:AddToGroup(g, name)
          ns.Debug(name .. " added to " .. g.name .. ".")
        end })
        shown = shown + 1
      else
        hidden = hidden + 1
      end
    end
  end
  if shown == 0 then
    table.insert(entries, { text = "|cff888888(already in every group)|r", title = true })
  end
  if hidden > 0 then
    table.insert(entries, { text = ("|cff888888+%d more - search for the group name to narrow down|r"):format(hidden), title = true })
  end
  table.insert(entries, { text = "|cff888888Cancel|r" })
  UI:ShowMenu(entries)
end

-- group: the group the clicked row belongs to (nil in the All items list).
-- Only that group's options are shown, never one block per group.
function UI:AskPrice(g, name, itemID)
  local f = ns.Data:GetFixed(g, name)
  self:Prompt("Vendor price of one " .. name .. " (e.g. 20s or 1s 50c)",
    f and ns.FormatMoney(f.price):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "") or "", function(text)
      local copper = ns.ParseMoney(text)
      if copper then
        ns.Data:SetFixedPrice(g, name, copper, itemID)
      else
        ns.Print("couldn't read that price - use g/s/c, e.g. 20s or 1s 50c.")
      end
    end)
end

local function IndexOf(list, v)
  for i, x in ipairs(list) do if x == v then return i end end
end

local function ItemMenu(name, group)
  local entries = { { text = name, title = true } }
  if group then
    if ns.Data:IsRecipe(group) or group.product then
      if group.product ~= name then
        table.insert(entries, { text = ("Amount needed per craft: %sx..."):format(ns.Data:GetQty(group, name)),
          func = function()
            UI:Prompt("How many " .. name .. " per craft?", tostring(ns.Data:GetQty(group, name)), function(text)
              local n = tonumber(text)
              if n and n > 0 then ns.Data:SetQty(group, name, n) else ns.Print("please enter a number.") end
            end)
          end })
        local fixed = ns.Data:GetFixed(group, name)
        table.insert(entries, {
          text = fixed and ("Vendor price: %s (change...)"):format(ns.FormatMoney(fixed.price)) or "Use a fixed vendor price...",
          func = function() UI:AskPrice(group, name) end })
        if fixed then
          table.insert(entries, { text = "Use AH price instead", func = function() ns.Data:SetFixedPrice(group, name, nil) end })
        else
          table.insert(entries, { text = "Make this the crafted item", func = function() ns.Data:SetProduct(group, name) end })
        end
      end
    else
      table.insert(entries, { text = "Make this the crafted item", func = function() ns.Data:SetProduct(group, name) end })
    end
    local ii = IndexOf(group.items, name)
    if ii and ii > 1 then
      table.insert(entries, { text = "Move up", func = function() ns.Data:MoveItemInGroup(group, name, ii - 1) end })
    end
    if ii and ii < #group.items then
      table.insert(entries, { text = "Move down", func = function() ns.Data:MoveItemInGroup(group, name, ii + 2) end })
    end
    table.insert(entries, { text = "Remove from " .. group.name, func = function() ns.Data:RemoveFromGroup(group, name) end })
  end
  if not group and favoritesOnly and ns.Data:IsFavorite(name) then
    -- neighbours among the favorites you can see (grouped ones are listed under their group)
    local order, loose = ns.Data:FavoriteOrder(), {}
    for _, n in ipairs(order) do if not ns.Data:IsGrouped(n) then loose[#loose + 1] = n end end
    local li = IndexOf(loose, name)
    local prev, nxt = li and loose[li - 1], li and loose[li + 1]
    if prev then
      table.insert(entries, { text = "Move up", func = function() ns.Data:MoveFavorite(name, IndexOf(order, prev)) end })
    end
    if nxt then
      table.insert(entries, { text = "Move down", func = function() ns.Data:MoveFavorite(name, IndexOf(order, nxt) + 1) end })
    end
  end
  table.insert(entries, {
    text = ns.Data:IsFavorite(name) and "Remove from favorites" or "Add to favorites",
    func = function() ns.Data:ToggleFavorite(name) end,
  })
  if #ns.Data:Groups() > 0 then
    table.insert(entries, { text = "Add to group...", func = function() AddToGroupMenu(name) end })
  end
  table.insert(entries, { text = "New group with this item...", func = function()
    UI:Prompt("Name of the new group", name, function(groupName)
      local g = ns.Data:CreateGroup(groupName, { name })
      ns.Data:SetProduct(g, name)
      ns.Print("group '" .. groupName .. "' created - right-click ingredients > Add to group.")
    end)
  end })
  table.insert(entries, { text = SelectedIndex(name) and "Remove from comparison" or "Add to comparison",
    func = function() UI:ToggleCompare(name) end })
  table.insert(entries, { text = "|cff888888Cancel|r" })
  UI:ShowMenu(entries)
end

local function GroupMenu(g)
  local entries = { { text = g.name, title = true } }
  if ns.Data:IsRecipe(g) then
    table.insert(entries, { text = "Show crafting chart (sell price vs. cost)", func = function() UI:SelectGroup(g) end })
    table.insert(entries, { text = ("Items made per craft: %s..."):format(ns.Data:GetYield(g)), func = function()
      UI:Prompt("How many " .. g.product .. " does one craft make?", tostring(ns.Data:GetYield(g)), function(text)
        local n = tonumber(text)
        if n and n > 0 then ns.Data:SetYield(g, n) else ns.Print("please enter a number.") end
      end)
    end })
  end
  if g.product then
    table.insert(entries, { text = "Add vendor ingredient...", func = function()
      UI:Prompt("Vendor ingredient name (or Shift-click the item)", "", function(name, itemID)
        ns.Data:AddToGroup(g, name)
        UI:AskPrice(g, name, itemID)
      end, true)
    end })
  end
  table.insert(entries, { text = "Compare all items", func = function() UI:CompareGroup(g) end })
  local gi = IndexOf(ns.Data:Groups(), g)
  if gi > 1 then
    table.insert(entries, { text = "Move group up", func = function() ns.Data:MoveGroup(g, gi - 1) end })
  end
  if gi < #ns.Data:Groups() then
    table.insert(entries, { text = "Move group down", func = function() ns.Data:MoveGroup(g, gi + 2) end })
  end
  for _, e in ipairs({
    { text = g.collapsed and "Expand" or "Collapse", func = function()
      g.collapsed = not g.collapsed
      UI:RefreshList()
    end },
    { text = "Rename group...", func = function()
      UI:Prompt("Rename group", g.name, function(n) ns.Data:RenameGroup(g, n) end)
    end },
    { text = "Delete group", func = function()
      if selectedGroup == g then selectedGroup = nil end
      if craftGroup == g then craftGroup = nil end
      ns.Data:DeleteGroup(g)
    end },
    { text = "|cff888888Cancel|r" },
  }) do table.insert(entries, e) end
  UI:ShowMenu(entries)
end

local function TradeMenu(tr)
  UI:ShowMenu({
    { text = tr.name, title = true },
    { text = "Rename trade...", func = function()
      UI:Prompt("Rename trade", tr.name, function(n) ns.Ledger:RenameTrade(tr, n) end)
    end },
    { text = "Delete trade (log entries are kept)", func = function()
      if logSel == tr then logSel = nil; ns.LogView:Show(nil) end
      ns.Ledger:DeleteTrade(tr)
    end },
    { text = "|cff888888Cancel|r" },
  })
end

---------------------------------------------------------------------------
-- Drag & drop in the Favorites tab
---------------------------------------------------------------------------

-- What dropping D on T (before or after it) would do: label, action, isAdd
local function DropAction(D, T, after)
  if not (D and T) or T == D or T.kind == "label" then return nil end
  local groups = ns.Data:Groups()
  if D.kind == "group" then
    local G = T.group
    if not G then
      return "Move to the end", function() ns.Data:MoveGroup(D.group, #groups + 1) end
    end
    if G == D.group then return nil end
    local gi = IndexOf(groups, G)
    local to = (T.kind == "item" or after) and gi + 1 or gi
    return "Move here", function() ns.Data:MoveGroup(D.group, to) end
  elseif D.kind == "item" then
    local name = D.name
    if T.group and T.group ~= D.group then
      if ns.Data:GroupContains(T.group, name) then return "Already in " .. T.group.name end
      return "Add to " .. T.group.name, function()
        ns.Data:AddToGroup(T.group, name)
        ns.Print(name .. " added to " .. T.group.name .. ".")
      end, true
    end
    if D.group and T.group == D.group then
      local g = D.group
      if T.kind == "group" then
        return "Move to the top", function() ns.Data:MoveItemInGroup(g, name, 1) end
      end
      local ti = IndexOf(g.items, T.name)
      return "Move here", function() ns.Data:MoveItemInGroup(g, name, after and ti + 1 or ti) end
    end
    if not D.group and not T.group and T.kind == "item" then
      local ti = IndexOf(ns.Data:FavoriteOrder(), T.name)
      return "Move here", function() ns.Data:MoveFavorite(name, after and ti + 1 or ti) end
    end
  end
  return nil
end

local drag -- { entry = ..., row = ... } while dragging

local function DragTarget()
  for _, row in ipairs(frame.rows) do
    if row:IsShown() and row.entry and row:IsMouseOver() then
      local _, cy = GetCursorPosition()
      cy = cy / row:GetEffectiveScale()
      local _, centerY = row:GetCenter()
      return row, cy < centerY -- below the middle = drop after it
    end
  end
end

local function UpdateDrag()
  if not drag then return end
  local x, y = GetCursorPosition()
  local scale = UIParent:GetEffectiveScale()
  frame.dragLabel:ClearAllPoints()
  frame.dragLabel:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", x / scale + 14, y / scale - 6)
  local row, after = DragTarget()
  local label, action, isAdd = DropAction(drag.entry, row and row.entry, after)
  local line = frame.dropLine
  line:ClearAllPoints()
  frame.dropGlow:ClearAllPoints()
  if action and isAdd then
    line:Hide()
    frame.dropGlow:SetAllPoints(row)
    frame.dropGlow:Show()
  elseif action then
    frame.dropGlow:Hide()
    line:SetPoint("LEFT", row, after and "BOTTOMLEFT" or "TOPLEFT", 0, 0)
    line:SetPoint("RIGHT", row, after and "BOTTOMRIGHT" or "TOPRIGHT", 0, 0)
    line:Show()
  else
    line:Hide()
    frame.dropGlow:Hide()
  end
  frame.dragText:SetText(drag.text .. "\n|cff" .. (action and "ffd100" or "888888") .. (label or "drop on a group or between rows") .. "|r")
end

local function StartDrag(row)
  local e = row.entry
  if not favoritesOnly or not e or (e.kind ~= "item" and e.kind ~= "group") then return end
  frame.popup:Hide()
  drag = { entry = e, text = e.kind == "group" and e.group.name or e.name }
  frame.dragLabel:Show()
  frame.list:SetScript("OnUpdate", UpdateDrag)
  UpdateDrag()
end

local function StopDrag()
  if not drag then return end
  local row, after = DragTarget()
  local _, action = DropAction(drag.entry, row and row.entry, after)
  drag = nil
  frame.list:SetScript("OnUpdate", nil)
  frame.dragLabel:Hide()
  frame.dropLine:Hide()
  frame.dropGlow:Hide()
  if action then action() end
end

local function CreateRow(parent, i)
  local row = CreateFrame("Button", nil, parent)
  row:SetHeight(ROW_H)
  row:SetPoint("TOPLEFT", 0, -(i - 1) * ROW_H)
  row:SetPoint("RIGHT", parent, "RIGHT", -14, 0)
  row:RegisterForClicks("LeftButtonUp", "RightButtonUp")

  row.selected = row:CreateTexture(nil, "BACKGROUND")
  row.selected:SetAllPoints()
  row.selected:SetColorTexture(0.2, 0.5, 1, 0.25)
  local hl = row:CreateTexture(nil, "HIGHLIGHT")
  hl:SetAllPoints()
  hl:SetColorTexture(1, 1, 1, 0.08)

  row.icon = row:CreateTexture(nil, "ARTWORK")
  row.icon:SetSize(24, 24)
  row.icon:SetPoint("LEFT", 2, 0)

  row.fav = row:CreateTexture(nil, "OVERLAY")
  row.fav:SetTexture("Interface\\TargetingFrame\\UI-RaidTargetingIcon_1")
  row.fav:SetSize(12, 12)
  row.fav:SetPoint("TOPRIGHT", -2, -2)

  row.name = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  row.name:SetPoint("TOPLEFT", row.icon, "TOPRIGHT", 6, -1)
  row.name:SetPoint("RIGHT", row.fav, "LEFT", -2, 0)
  row.name:SetJustifyH("LEFT")
  row.name:SetWordWrap(false)

  row.price = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  row.price:SetPoint("BOTTOMLEFT", row.icon, "BOTTOMRIGHT", 6, 1)
  row.price:SetJustifyH("LEFT")

  row.count = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  row.count:SetPoint("RIGHT", -4, 0)
  row.count:SetJustifyH("RIGHT")

  row:SetScript("OnClick", function(self, button)
    local e = self.entry
    if not e then return end
    frame.popup:Hide()
    if e.kind == "ledgerall" or e.kind == "trade" then
      if button == "RightButton" and e.trade then
        TradeMenu(e.trade)
      else
        logSel = e.deletedView and ns.LogView.DELETED or e.trade
        ns.LogView:Show(logSel)
        RefreshRows()
      end
    elseif e.kind == "group" then
      if button == "RightButton" then
        GroupMenu(e.group)
      elseif self.icon:IsMouseOver() then
        e.group.collapsed = not e.group.collapsed
        UI:RefreshList()
      else
        UI:SelectGroup(e.group)
      end
    elseif e.kind == "item" then
      if button == "RightButton" then
        ItemMenu(e.name, e.group)
      elseif IsControlKeyDown() then
        UI:ToggleCompare(e.name)
      else
        UI:SelectItem(e.name)
      end
    end
  end)
  row:RegisterForDrag("LeftButton")
  row:SetScript("OnDragStart", function(self) StartDrag(self) end)
  row:SetScript("OnDragStop", function() StopDrag() end)
  row:SetScript("OnDoubleClick", function(self, button)
    local e = self.entry
    if button ~= "LeftButton" or not (e and e.kind == "item") then return end
    if e.group and ns.Data:GetFixed(e.group, e.name) then
      ns.Print(e.name .. " has a fixed vendor price here - buy it from the vendor.")
      return
    end
    ns.Buy:Open(e.name)
  end)
  row:SetScript("OnEnter", function(self)
    local e = self.entry
    if not e then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    if e.kind == "trade" then
      local sm = ns.Ledger:Summary(e.trade)
      GameTooltip:AddLine(e.trade.name)
      GameTooltip:AddDoubleLine("Spent", ns.FormatMoney(math.floor(sm.spent + 0.5)), 1, 1, 1)
      GameTooltip:AddDoubleLine("Received", ns.FormatMoney(math.floor(sm.received + 0.5)), 1, 1, 1)
      GameTooltip:AddDoubleLine("Profit", SignedMoney(sm.profit), 1, 1, 1)
      GameTooltip:AddLine("Click: open   Right-click: rename / delete", 0.6, 0.6, 0.6)
    elseif e.kind == "ledgerall" and e.deletedView then
      GameTooltip:AddLine("Deleted entries")
      GameTooltip:AddLine("Log entries you deleted. Open to restore them.", 1, 1, 1, true)
    elseif e.kind == "ledgerall" then
      GameTooltip:AddLine("All log entries")
      GameTooltip:AddLine("Purchases made with the Buy window and sales from your mailbox.", 1, 1, 1, true)
    elseif e.kind == "group" then
      local g = e.group
      GameTooltip:AddLine(g.name)
      if ns.Data:IsRecipe(g) then
        GameTooltip:AddLine(("Makes %dx %s from:"):format(ns.Data:GetYield(g), g.product), 0.4, 1, 0.4)
        for _, n in ipairs(ns.Data:Reagents(g)) do
          local f = ns.Data:GetFixed(g, n)
          GameTooltip:AddLine(("  %sx %s%s"):format(ns.Data:GetQty(g, n), n,
            f and ("  |cff88ccff(vendor " .. ns.FormatMoney(f.price) .. ")|r") or ""), 1, 1, 1)
        end
        local sell, cost, profit = ns.Data:CraftNow(ViewHouse(), g)
        if sell then
          GameTooltip:AddDoubleLine("Sells for", ns.FormatMoney(sell), 1, 1, 1)
          GameTooltip:AddDoubleLine("Craft cost", ns.FormatMoney(cost), 1, 1, 1)
          GameTooltip:AddDoubleLine(("Profit (after %d%% AH cut)"):format(ns.Data:CutFor(ViewHouse()) * 100), SignedMoney(profit), 1, 1, 1)
        end
        GameTooltip:AddLine("Click: sell price vs. craft cost chart", 0.6, 0.6, 0.6)
      else
        for _, n in ipairs(g.items) do GameTooltip:AddLine("  " .. n, 1, 1, 1) end
        GameTooltip:AddLine("Click: compare all items", 0.6, 0.6, 0.6)
      end
      GameTooltip:AddLine("+/-: collapse   Right-click: more options", 0.6, 0.6, 0.6)
    elseif e.kind == "item" then
      local id, link = ItemInfo(e.name)
      if link then
        GameTooltip:SetHyperlink(link)
      elseif id then
        GameTooltip:SetItemByID(id)
      else
        GameTooltip:AddLine(e.name)
      end
      GameTooltip:AddLine("Click: show chart   Ctrl-click: add to comparison", 0.6, 0.6, 0.6)
      GameTooltip:AddLine("Right-click: favorite / groups", 0.6, 0.6, 0.6)
    else
      GameTooltip:Hide()
      return
    end
    GameTooltip:Show()
  end)
  row:SetScript("OnLeave", function() GameTooltip:Hide() end)
  return row
end

-- Selected buttons (tabs, time range): full brightness + gold bar underneath;
-- the others are dimmed.
local function MarkSelected(button, on)
  if not button.selBar then
    button.selBar = button:CreateTexture(nil, "OVERLAY")
    button.selBar:SetColorTexture(1, 0.82, 0, 1)
    button.selBar:SetHeight(2)
    button.selBar:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", 3, -3)
    button.selBar:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -3, -3)
  end
  button.selBar:SetShown(on)
  button:SetAlpha(on and 1 or 0.55)
  if on then button:LockHighlight() else button:UnlockHighlight() end
end

-- mode: "all" | "fav" | "log"
local function SetTab(mode)
  favoritesOnly = mode == "fav"
  logMode = mode == "log"
  MarkSelected(frame.tabAll, mode == "all")
  MarkSelected(frame.tabFav, mode == "fav")
  MarkSelected(frame.tabLog, mode == "log")
  frame.right:SetShown(not logMode)
  if logMode then ns.LogView:Show(logSel) else ns.LogView:Hide() end
  offset = 0
  UI:RefreshList()
  UI:UpdateBuyButton()
end

function UI:SearchText()
  return frame and frame.search:GetText() or ""
end

---------------------------------------------------------------------------
-- Auction house picker
---------------------------------------------------------------------------
local function ShowHouseMenu(anchor)
  local menu = frame.houseMenu
  if menu:IsShown() then menu:Hide() return end
  local keys = ns.Data:HouseKeys()
  if #keys == 0 then
    ns.Print("nothing recorded yet - open an auction house and run Auctionator's Full Scan.")
    return
  end
  for i, key in ipairs(keys) do
    local b = menu.buttons[i]
    if not b then
      b = CreateFrame("Button", nil, menu)
      b:SetHeight(18)
      b:SetPoint("TOPLEFT", 6, -6 - (i - 1) * 18)
      b:SetPoint("RIGHT", -6, 0)
      b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      b.text:SetPoint("LEFT", 4, 0)
      local hl = b:CreateTexture(nil, "HIGHLIGHT")
      hl:SetAllPoints()
      hl:SetColorTexture(1, 1, 1, 0.12)
      b:SetScript("OnClick", function(self)
        menu:Hide()
        UI:SetView(self.key)
      end)
      menu.buttons[i] = b
    end
    local h = ns.Data:GetHouse(key)
    local last = h.scans[#h.scans]
    b.key = key
    b.text:SetText((key == viewKey and "|cffffd100> " or "  ") .. ns.HouseLabel(key) .. "|r  |cff888888" ..
      (last and ns.FormatAgo(last.t) or "no full scan") .. "|r")
    b:Show()
  end
  for i = #keys + 1, #menu.buttons do menu.buttons[i]:Hide() end
  menu:SetHeight(12 + #keys * 18)
  menu:ClearAllPoints()
  menu:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -2)
  menu:Show()
end

function UI:SetView(key)
  viewKey = key
  ns.db.lastView = key
  offset = 0
  self:RefreshList()
  self:RefreshChart()
end

---------------------------------------------------------------------------
-- Chart panel
---------------------------------------------------------------------------
local function SetCompareControls(mode) -- "single" | "compare" | "craft"
  for _, cb in ipairs(frame.seriesToggles) do cb:SetShown(mode == "single") end
  frame.relativeToggle:SetShown(mode == "compare")
end

local CRAFT_COLORS = { sell = { 1, 0.82, 0 }, cost = { 1, 0.4, 0.4 } }

local function RefreshCraft(g, fromT, toT, res)
  local h = ViewHouse()
  local id, _, quality = ItemInfo(g.product)
  frame.itemIcon:SetTexture(id and ns.GetItemIcon(id) or 134400)
  frame.itemIcon:Show()
  frame.favButton:Hide()
  frame.itemName:SetText(g.name .. "  |cff888888crafting|r")
  frame.itemName:SetTextColor(QualityColor(quality))
  local sell, cost, profit = ns.Data:CraftNow(h, g)
  if sell then
    frame.bigValue:SetText(SignedMoney(profit))
    frame.stats:SetText(("|cffffd100Sells|r %s   |cffff6666Costs|r %s   profit per craft after %d%% AH cut (%+.0f%%)"):format(
      ns.FormatMoney(sell), ns.FormatMoney(cost), ns.Data:CutFor(h) * 100, cost > 0 and profit / cost * 100 or 0))
  else
    frame.bigValue:SetText("")
    frame.stats:SetText("Not enough price data yet for the crafted item and all ingredients.")
  end
  -- full history of each ingredient, to look up its price at any hovered time
  local reagents = {}
  for _, n in ipairs(ns.Data:Reagents(g)) do
    table.insert(reagents, { name = n, qty = ns.Data:GetQty(g, n), points = ns.Data:GetSeries(h, n, 0),
      fixed = ns.Data:GetFixed(g, n) })
  end
  local yield = ns.Data:GetYield(g)
  frame.chart.tooltipExtra = function(nears, t)
    local c = nears[2]
    local at = c and c.t or t -- the cost point's own time, so the parts add up to it
    for _, r in ipairs(reagents) do
      local p -- latest price at or before that time
      for _, pt in ipairs(r.points) do
        if pt.t <= at then p = pt else break end
      end
      local label = ("   %sx %s"):format(r.qty, r.name)
      if r.fixed then
        GameTooltip:AddDoubleLine(label, ("%s = %s |cff88ccff(vendor)|r"):format(
          ns.FormatMoney(r.fixed.price), ns.FormatMoney(r.fixed.price * r.qty)), 0.85, 0.85, 0.85, 1, 1, 1)
      elseif p then
        local value = ("%s = %s"):format(ns.FormatMoney(p.min), ns.FormatMoney(p.min * r.qty))
        if at - p.t > 86400 then value = value .. date(" |cff888888(%d %b)|r", p.t) end
        GameTooltip:AddDoubleLine(label, value, 0.85, 0.85, 0.85, 1, 1, 1)
      else
        GameTooltip:AddDoubleLine(label, "|cff888888no price yet|r", 0.85, 0.85, 0.85)
      end
    end
    if yield ~= 1 then
      GameTooltip:AddLine(("   (cost divided by %s items per craft)"):format(yield), 0.6, 0.6, 0.6)
    end
    local s = nears[1]
    if s and c then
      GameTooltip:AddDoubleLine(("Profit (after %d%% AH cut)"):format(ns.Data:CutFor(h) * 100),
        SignedMoney(s.min * (1 - ns.Data:CutFor(h)) - c.min), 1, 1, 1)
    end
  end
  frame.chart:SetMulti({
    { name = g.product .. " (sell)", color = CRAFT_COLORS.sell, points = ns.Data:GetSeries(h, g.product, fromT) },
    { name = "Craft cost", color = CRAFT_COLORS.cost, points = ns.Data:CraftCostSeries(h, g, fromT) },
  }, fromT, toT, false, {
    -- green where selling (after the AH cut) beats the cost, red where it doesn't
    fill = { a = 1, b = 2, good = function(sellV, costV) return sellV * (1 - ns.Data:CutFor(h)) > costV end },
  }, res)
end

local function RefreshCompare(fromT, toT, res)
  frame.chart.tooltipExtra = nil
  frame.bigValue:SetText("")
  frame.itemIcon:Hide()
  frame.favButton:Hide()
  frame.itemName:SetText(selectedGroup and selectedGroup.name or ("Comparing " .. #selected .. " items"))
  frame.itemName:SetTextColor(1, 1, 1)
  local series, legend = {}, {}
  for i, name in ipairs(selected) do
    local c = ns.Chart.PALETTE[i]
    local pts = ns.Data:GetSeries(ViewHouse(), name, fromT)
    table.insert(series, { name = name, color = c, points = pts })
    local last = pts[#pts]
    table.insert(legend, ("|cff%02x%02x%02x%s|r %s"):format(math.floor(c[1] * 255), math.floor(c[2] * 255), math.floor(c[3] * 255), name,
      last and ns.FormatMoney(last.min) or "|cff888888no data|r"))
  end
  frame.stats:SetText(table.concat(legend, "   "))
  frame.chart:SetMulti(series, fromT, toT, relative, nil, res)
end

local function UpdatePeriodNav(label)
  local hasDays = RANGES[rangeIndex].days ~= nil
  frame.periodLabel:SetText(label)
  frame.prevPeriod:SetShown(hasDays)
  frame.nextPeriod:SetShown(hasDays)
  frame.nextPeriod:SetEnabled(periodOffset > 0)
end

-- The item the Buy button buys: the single selected item (not vendor-only).
function UI:BuyTarget()
  if craftGroup or #selected ~= 1 then return nil end
  local name = selected[1]
  local fixedSomewhere, marketSomewhere = false, false
  for _, g in ipairs(ns.Data:Groups()) do
    if ns.Data:GroupContains(g, name) then
      if ns.Data:GetFixed(g, name) then fixedSomewhere = true else marketSomewhere = true end
    end
  end
  if fixedSomewhere and not marketSomewhere then return nil end
  return name
end

function UI:UpdateBuyButton()
  if not frame then return end
  local live = ns.Refresh:Available() and true or false
  frame.buyButton:SetShown(live and not logMode)
  frame.buyButton:SetEnabled((live and UI:BuyTarget()) and true or false)
end

function UI:RefreshChart()
  if not frame then return end
  self:UpdateBuyButton()
  local name = selected[1]
  local fromT, toT, res, label = Period()
  UpdatePeriodNav(label)
  if craftGroup then
    SetCompareControls("craft")
    return RefreshCraft(craftGroup, fromT, toT, res)
  end
  SetCompareControls(#selected > 1 and "compare" or "single")
  if #selected > 1 then
    return RefreshCompare(fromT, toT, res)
  end
  if not name then
    frame.itemIcon:Hide()
    frame.bigValue:SetText("")
    frame.itemName:SetText("Select an item on the left")
    frame.itemName:SetTextColor(1, 1, 1)
    frame.stats:SetText("")
    frame.favButton:Hide()
    frame.chart.points = nil
    frame.chart.multi = nil
    frame.chart:Redraw()
    return
  end
  local id, _, quality = ItemInfo(name)
  frame.itemIcon:SetTexture(id and ns.GetItemIcon(id) or 134400)
  frame.itemIcon:Show()
  frame.itemName:SetText(name)
  frame.itemName:SetTextColor(QualityColor(quality))
  frame.favButton:Show()
  frame.favButton:SetText(ns.Data:IsFavorite(name) and "Unfavorite" or "Favorite")

  local all = ns.Data:GetSeries(ViewHouse(), name, fromT)
  frame.chart:SetData(all, fromT, toT, res)
  local pts = {}
  for _, p in ipairs(all) do if p.t <= toT then table.insert(pts, p) end end

  local latest = ns.Data:GetLastPoint(ViewHouse(), name)
  frame.bigValue:SetText(latest and ("|cffffd100" .. ns.FormatMoney(latest.min):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "") .. "|r") or "")
  if #pts == 0 then
    frame.stats:SetText("No recorded data in this period.")
    return
  end
  local lo, hi, sum = math.huge, 0, 0
  for _, p in ipairs(pts) do
    lo = math.min(lo, p.min)
    hi = math.max(hi, p.min)
    sum = sum + p.min
  end
  local first, last = pts[1], pts[#pts]
  local change = first.min > 0 and (last.min - first.min) / first.min * 100 or 0
  local changeColor = change > 0 and "|cff44ff44+" or (change < 0 and "|cffff4444" or "|cffffffff")
  frame.stats:SetText(("Low %s   High %s   Avg %s   change %s%.1f%%|r   |cff888888(%d points)|r"):format(
    ns.FormatMoney(lo), ns.FormatMoney(hi), ns.FormatMoney(sum / #pts), changeColor, change, #pts))
end

-- Click on a group: recipe -> crafting chart, otherwise compare its items.
function UI:SelectGroup(g)
  if ns.Data:IsRecipe(g) then
    craftGroup, selectedGroup, selected = g, g, {}
    local market = ns.Data:MarketReagents(g)
    table.insert(market, g.product)
    ns.Refresh:Queue(market)
    self:RefreshChart()
    RefreshRows()
    return
  end
  self:CompareGroup(g)
end

function UI:CompareGroup(g)
  craftGroup = nil
  selected = {}
  for i, name in ipairs(g.items) do
    if i > MAX_COMPARE then
      ns.Print(("group has %d items; showing the first %d."):format(#g.items, MAX_COMPARE))
      break
    end
    table.insert(selected, name)
  end
  selectedGroup = g
  ns.Refresh:Queue(selected)
  self:RefreshChart()
  RefreshRows()
end

function UI:SelectItem(name)
  selectedGroup, craftGroup = nil, nil
  selected = { name }
  ns.Refresh:Queue(selected)
  self:RefreshChart()
  RefreshRows()
end

-- Ctrl-click: add/remove an item from the comparison.
function UI:ToggleCompare(name)
  selectedGroup, craftGroup = nil, nil
  local i = SelectedIndex(name)
  if i then
    table.remove(selected, i)
  elseif #selected >= MAX_COMPARE then
    ns.Print("you can compare up to " .. MAX_COMPARE .. " items.")
    return
  else
    table.insert(selected, name)
    ns.Refresh:Queue({ name })
  end
  self:RefreshChart()
  RefreshRows()
end

function UI:SetSearch(text)
  frame.search:SetText(text or "")
  self:RefreshList()
  if #results == 1 and results[1].kind == "item" then self:SelectItem(results[1].name) end
end

---------------------------------------------------------------------------
-- Frame construction
---------------------------------------------------------------------------
local function SmallButton(parent, text, width)
  local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
  b:SetSize(width or 44, 20)
  b:SetText(text)
  return b
end

local function Build()
  -- Same frame style as the auction house (portrait frame); older clients
  -- without it get a basic frame.
  local ok = pcall(function()
    frame = CreateFrame("Frame", "AHTradeChartsFrame", UIParent, "PortraitFrameTemplate")
  end)
  if not ok or not frame then
    frame = CreateFrame("Frame", "AHTradeChartsFrame", UIParent, "BasicFrameTemplateWithInset")
  end
  frame:Hide()
  local size = ns.db.settings.ahSize or DEFAULT_SIZE
  frame:SetSize(size[1], size[2])
  frame:SetPoint("CENTER")
  -- dark background like the AH
  local bg = frame:CreateTexture(nil, "BACKGROUND", nil, -7)
  bg:SetColorTexture(0.06, 0.06, 0.07, 0.96)
  bg:SetPoint("TOPLEFT", 3, -22)
  bg:SetPoint("BOTTOMRIGHT", -3, 3)
  frame:SetFrameStrata("HIGH")
  frame:SetMovable(true)
  frame:SetResizable(true)
  if frame.SetResizeBounds then frame:SetResizeBounds(700, 400) end
  frame:EnableMouse(true)
  frame:RegisterForDrag("LeftButton")
  frame:SetScript("OnDragStart", frame.StartMoving)
  frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
  frame:SetClampedToScreen(true)
  table.insert(UISpecialFrames, "AHTradeChartsFrame")

  if frame.SetTitle then
    frame:SetTitle("AH Trade Charts")
  else
    frame.title = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    frame.title:SetPoint("TOP", 0, -5)
    frame.title:SetText("AH Trade Charts")
  end
  pcall(function()
    if frame.SetPortraitToAsset then
      frame:SetPortraitToAsset("Interface\\Icons\\INV_Misc_Coin_01")
    elseif frame.SetPortraitTextureRaw then
      frame:SetPortraitTextureRaw("Interface\\Icons\\INV_Misc_Coin_01")
    end
  end)

  -- your gold, bottom left like the AH
  frame.money = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  frame.money:SetPoint("BOTTOMLEFT", 18, 9)

  local grip = CreateFrame("Button", nil, frame)
  grip:SetSize(16, 16)
  grip:SetPoint("BOTTOMRIGHT", -4, 4)
  grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
  grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
  grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
  grip:SetScript("OnMouseDown", function() frame:StartSizing("BOTTOMRIGHT") end)
  grip:SetScript("OnMouseUp", function() frame:StopMovingOrSizing(); RefreshRows() end)

  -- All widgets live in `content`, which can be hosted either in this window
  -- or inside the auction house "Charts" tab.
  local content = CreateFrame("Frame", nil, frame)
  frame.content = content
  UI:Host(frame, unpack(AH_INSETS))

  -- left: AH picker, search, tabs, list
  frame.houseButton = SmallButton(content, "AH:", LEFT_W)
  frame.houseButton:SetHeight(22)
  frame.houseButton:SetPoint("TOPLEFT", 4, -4)
  frame.houseButton:SetScript("OnClick", function(self) ShowHouseMenu(self) end)

  -- same style as the right-click menu: on top of everything, solid background
  local menu = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
  menu:SetFrameStrata("FULLSCREEN_DIALOG")
  menu:SetWidth(LEFT_W)
  menu:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
  menu:SetBackdropColor(0.05, 0.05, 0.05, 0.97)
  menu:SetBackdropBorderColor(1, 1, 1, 0.25)
  menu:SetClampedToScreen(true)
  menu:EnableMouse(true)
  menu.buttons = {}
  menu:SetScript("OnShow", function(self) self.away = 0 end)
  menu:SetScript("OnUpdate", function(self, elapsed)
    if self:IsMouseOver() or frame.houseButton:IsMouseOver() then
      self.away = 0
    else
      self.away = (self.away or 0) + elapsed
      if self.away > 1.5 then self:Hide() end
    end
  end)
  menu:Hide()
  frame.houseMenu = menu

  local search = CreateFrame("EditBox", nil, content, "SearchBoxTemplate")
  search:SetSize(LEFT_W - 8, 22)
  -- position set in UpdateHouseButton (moves up when the AH selector is hidden)
  search:SetAutoFocus(false)
  search:HookScript("OnTextChanged", function() offset = 0; UI:RefreshList() end)
  frame.search = search

  local tabW = (LEFT_W - 8) / 3
  frame.tabAll = SmallButton(content, "All items", tabW)
  frame.tabAll:SetPoint("TOPLEFT", search, "BOTTOMLEFT", -6, -4)
  frame.tabAll:SetScript("OnClick", function() SetTab("all") end)
  frame.tabFav = SmallButton(content, "Favorites", tabW)
  frame.tabFav:SetPoint("LEFT", frame.tabAll, "RIGHT", 4, 0)
  frame.tabFav:SetScript("OnClick", function() SetTab("fav") end)
  frame.tabLog = SmallButton(content, "Log", tabW)
  frame.tabLog:SetPoint("LEFT", frame.tabFav, "RIGHT", 4, 0)
  frame.tabLog:SetScript("OnClick", function() SetTab("log") end)

  local list = CreateFrame("Frame", nil, content)
  list:SetPoint("TOPLEFT", frame.tabAll, "BOTTOMLEFT", 0, -6)
  list:SetPoint("BOTTOMLEFT", content, "BOTTOMLEFT", 4, 36)
  list:SetWidth(LEFT_W)
  list:EnableMouseWheel(true)
  list:SetScript("OnMouseWheel", function(_, delta) SetOffset(offset - delta * 3) end)
  list:SetScript("OnSizeChanged", function() RefreshRows() end)
  frame.list = list

  frame.emptyHint = list:CreateFontString(nil, "OVERLAY", "GameFontDisable")
  frame.emptyHint:SetPoint("TOPLEFT", 4, -10)
  frame.emptyHint:SetWidth(LEFT_W - 10)
  frame.emptyHint:SetJustifyH("LEFT")
  frame.emptyHint:SetText("No data for this auction house yet.\n\nGo to the Auctionator tab and click Full Scan. When it reaches 100%, chat says 'recorded N items' and they show up here.\n\n(The game allows one full scan every 15 minutes.)")

  frame.rows = {}
  for i = 1, 40 do
    frame.rows[i] = CreateRow(list, i)
  end

  local scroll = CreateFrame("Slider", nil, list)
  scroll:SetOrientation("VERTICAL")
  scroll:SetPoint("TOPRIGHT", 0, 0)
  scroll:SetPoint("BOTTOMRIGHT", 0, 0)
  scroll:SetWidth(10)
  local track = scroll:CreateTexture(nil, "BACKGROUND")
  track:SetAllPoints()
  track:SetColorTexture(1, 1, 1, 0.05)
  scroll:SetThumbTexture("Interface\\Buttons\\WHITE8X8")
  local thumb = scroll:GetThumbTexture()
  thumb:SetVertexColor(0.6, 0.6, 0.6, 0.7)
  thumb:SetSize(10, 30)
  scroll:SetValueStep(1)
  if scroll.SetObeyStepOnDrag then scroll:SetObeyStepOnDrag(true) end
  scroll:SetMinMaxValues(0, 0)
  scroll:SetValue(0)
  scroll:SetScript("OnValueChanged", function(_, v)
    if math.floor(v + 0.5) ~= offset then SetOffset(v) end
  end)
  frame.scroll = scroll

  frame.count = content:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  frame.count:SetPoint("TOPLEFT", list, "BOTTOMLEFT", 2, -4)

  frame.refreshAll = SmallButton(content, "Refresh all", 80)
  frame.refreshAll:SetHeight(18)
  frame.refreshAll:SetScript("OnClick", function() ns.Refresh:RefreshAll() end)
  frame.refreshAll:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("Refresh all")
    GameTooltip:AddLine("Search the AH for every favorite and every item in your groups", 1, 1, 1, true)
    GameTooltip:AddLine("(vendor-price ingredients are skipped). Auction house must be open.", 0.6, 0.6, 0.6, true)
    GameTooltip:Show()
  end)
  frame.refreshAll:SetScript("OnLeave", function() GameTooltip:Hide() end)
  frame.refreshAll:Hide()

  frame.newTrade = SmallButton(content, "New trade", 80)
  frame.newTrade:SetHeight(18)
  frame.newTrade:SetPoint("TOPRIGHT", list, "BOTTOMRIGHT", 0, -1)
  frame.newTrade:SetScript("OnClick", function()
    UI:Prompt("Name of the new trade (e.g. Frenzy potions week 1)", "", function(name)
      logSel = ns.Ledger:CreateTrade(name)
      ns.LogView:Show(logSel)
    end)
  end)
  frame.newTrade:Hide()

  frame.newGroup = SmallButton(content, "New group", 80)
  frame.newGroup:SetHeight(18)
  frame.newGroup:SetPoint("TOPRIGHT", list, "BOTTOMRIGHT", 0, -1)
  frame.refreshAll:SetPoint("RIGHT", frame.newGroup, "LEFT", -4, 0)
  frame.newGroup:SetScript("OnClick", function()
    UI:Prompt("Name of the new group", selected[1] or "", function(name)
      local g = ns.Data:CreateGroup(name, selected[1] and { selected[1] } or {})
      if selected[1] then ns.Data:SetProduct(g, selected[1]) end
    end)
  end)
  frame.newGroup:Hide()

  frame.favHint = list:CreateFontString(nil, "OVERLAY", "GameFontDisable")
  frame.favHint:SetPoint("TOPLEFT", 4, -10)
  frame.favHint:SetWidth(LEFT_W - 10)
  frame.favHint:SetJustifyH("LEFT")
  frame.favHint:SetText("No favorites or groups yet.\n\nIn All items, right-click an item to add it to favorites or to create a group (e.g. a crafted item), then right-click its reagents > Add to group.")
  frame.favHint:Hide()

  frame.searchHint = list:CreateFontString(nil, "OVERLAY", "GameFontDisable")
  frame.searchHint:SetPoint("TOPLEFT", 4, -10)
  frame.searchHint:SetWidth(LEFT_W - 10)
  frame.searchHint:SetJustifyH("LEFT")
  frame.searchHint:Hide()

  -- drag & drop visuals
  frame.dropLine = list:CreateTexture(nil, "OVERLAY")
  frame.dropLine:SetColorTexture(1, 0.82, 0, 1)
  frame.dropLine:SetHeight(2)
  frame.dropLine:Hide()
  frame.dropGlow = list:CreateTexture(nil, "OVERLAY")
  frame.dropGlow:SetColorTexture(0.3, 1, 0.3, 0.2)
  frame.dropGlow:Hide()
  local dragLabel = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
  dragLabel:SetFrameStrata("TOOLTIP")
  dragLabel:SetSize(220, 36)
  dragLabel:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
  dragLabel:SetBackdropColor(0.05, 0.05, 0.05, 0.9)
  dragLabel:SetBackdropBorderColor(1, 0.82, 0, 0.6)
  dragLabel:Hide()
  frame.dragText = dragLabel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  frame.dragText:SetPoint("LEFT", 8, 0)
  frame.dragText:SetPoint("RIGHT", -8, 0)
  frame.dragText:SetJustifyH("LEFT")
  frame.dragLabel = dragLabel

  -- right-click menu
  local popup = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
  popup:SetFrameStrata("FULLSCREEN_DIALOG")
  popup:SetWidth(260)
  popup:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
  popup:SetBackdropColor(0.05, 0.05, 0.05, 0.97)
  popup:SetBackdropBorderColor(1, 1, 1, 0.25)
  popup:SetClampedToScreen(true)
  popup:EnableMouse(true)
  popup.buttons = {}
  -- close once the mouse has been away from it for a moment
  popup:SetScript("OnShow", function(self) self.away = 0 end)
  popup:SetScript("OnUpdate", function(self, elapsed)
    if self:IsMouseOver() then
      self.away = 0
    else
      self.away = (self.away or 0) + elapsed
      if self.away > 1.5 then self:Hide() end
    end
  end)
  popup:Hide()
  frame.popup = popup

  -- name prompt
  local prompt = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
  prompt:SetFrameStrata("FULLSCREEN_DIALOG")
  prompt:SetSize(300, 100)
  prompt:SetPoint("CENTER", 0, 120)
  prompt:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
  prompt:SetBackdropColor(0.05, 0.05, 0.05, 0.97)
  prompt:SetBackdropBorderColor(1, 0.82, 0, 0.5)
  prompt:EnableMouse(true)
  prompt:Hide()
  prompt.title = prompt:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  prompt.title:SetPoint("TOP", 0, -12)
  local edit = CreateFrame("EditBox", nil, prompt, "InputBoxTemplate")
  edit:SetSize(260, 22)
  edit:SetPoint("TOP", 0, -36)
  edit:SetAutoFocus(false)
  prompt.edit = edit
  local function Accept()
    local text = strtrim(edit:GetText() or "")
    prompt:Hide()
    local id = (text == prompt.linkedName) and prompt.linkedID or nil
    if text ~= "" and prompt.onAccept then prompt.onAccept(text, id) end
  end
  local function OnLink(link)
    if not (prompt:IsShown() and prompt.acceptLinks and type(link) == "string") then return end
    local name = link:match("|h%[(.-)%]|h")
    if name then
      prompt.linkedName, prompt.linkedID = name, tonumber(link:match("item:(%d+)"))
      edit:SetText(name)
      edit:SetFocus()
    end
  end
  if ChatEdit_InsertLink then hooksecurefunc("ChatEdit_InsertLink", OnLink) end
  if ChatFrameUtil and ChatFrameUtil.InsertLink then hooksecurefunc(ChatFrameUtil, "InsertLink", OnLink) end
  edit:SetScript("OnEnterPressed", Accept)
  edit:SetScript("OnEscapePressed", function() prompt:Hide() end)
  local ok = SmallButton(prompt, "OK", 80)
  ok:SetPoint("BOTTOMRIGHT", prompt, "BOTTOM", -4, 10)
  ok:SetScript("OnClick", Accept)
  local cancel = SmallButton(prompt, "Cancel", 80)
  cancel:SetPoint("BOTTOMLEFT", prompt, "BOTTOM", 4, 10)
  cancel:SetScript("OnClick", function() prompt:Hide() end)
  frame.prompt = prompt

  -- right: header, ranges, chart
  local right = CreateFrame("Frame", nil, content)
  right:SetPoint("TOPLEFT", LEFT_W + 16, 0)
  right:SetPoint("BOTTOMRIGHT", 0, 22)
  frame.right = right

  -- Log tab: same place as the chart side
  local logPanel = ns.LogView:Create(content)
  logPanel:SetPoint("TOPLEFT", LEFT_W + 16, 0)
  logPanel:SetPoint("BOTTOMRIGHT", 0, 22)
  frame.logPanel = logPanel

  frame.itemIcon = right:CreateTexture(nil, "ARTWORK")
  frame.itemIcon:SetSize(32, 32)
  frame.itemIcon:SetPoint("TOPLEFT", 0, -2)

  frame.itemName = right:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  frame.itemName:SetPoint("TOPLEFT", frame.itemIcon, "TOPRIGHT", 8, -1)
  frame.itemName:SetJustifyH("LEFT")

  -- the number that matters, big: current price, or profit for a recipe
  frame.bigValue = right:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
  frame.bigValue:SetPoint("LEFT", frame.itemName, "RIGHT", 12, 0)

  frame.stats = right:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  frame.stats:SetPoint("BOTTOMLEFT", frame.itemIcon, "BOTTOMRIGHT", 8, 1)
  frame.stats:SetPoint("RIGHT", right, "RIGHT", 0, 0)
  frame.stats:SetJustifyH("LEFT")
  frame.stats:SetWordWrap(false)

  frame.favButton = SmallButton(right, "Favorite", 90)
  frame.favButton:SetPoint("TOPRIGHT", 0, -2)

  frame.refreshText = right:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  frame.refreshText:SetPoint("TOPRIGHT", frame.favButton, "BOTTOMRIGHT", 0, -4)
  frame.refreshText:SetTextColor(0.5, 0.9, 1)
  frame.favButton:SetScript("OnClick", function()
    if selected[1] then ns.Data:ToggleFavorite(selected[1]) end
  end)

  frame.rangeButtons = {}
  local prev
  for i, r in ipairs(RANGES) do
    local b = SmallButton(right, r.label, 38)
    if prev then
      b:SetPoint("LEFT", prev, "RIGHT", 2, 0)
    else
      b:SetPoint("TOPLEFT", frame.itemIcon, "BOTTOMLEFT", 0, -8)
    end
    b:SetScript("OnClick", function()
      rangeIndex = i
      periodOffset = 0
      for j, other in ipairs(frame.rangeButtons) do
        MarkSelected(other, j == i)
      end
      UI:RefreshChart()
    end)
    frame.rangeButtons[i] = b
    prev = b
  end
  for j, b in ipairs(frame.rangeButtons) do MarkSelected(b, j == rangeIndex) end

  -- period: < label >
  frame.prevPeriod = SmallButton(right, "<", 22)
  frame.prevPeriod:SetPoint("LEFT", prev, "RIGHT", 10, 0)
  frame.prevPeriod:SetScript("OnClick", function()
    periodOffset = periodOffset + 1
    UI:RefreshChart()
  end)
  frame.periodLabel = right:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  frame.periodLabel:SetPoint("LEFT", frame.prevPeriod, "RIGHT", 4, 0)
  frame.periodLabel:SetWidth(120)
  frame.periodLabel:SetJustifyH("CENTER")
  frame.nextPeriod = SmallButton(right, ">", 22)
  frame.nextPeriod:SetPoint("LEFT", frame.periodLabel, "RIGHT", 4, 0)
  frame.nextPeriod:SetScript("OnClick", function()
    periodOffset = math.max(0, periodOffset - 1)
    UI:RefreshChart()
  end)

  local function Toggle(label, key, color)
    local cb = CreateFrame("CheckButton", nil, right, "UICheckButtonTemplate")
    cb:SetSize(22, 22)
    cb:SetPoint("RIGHT", right, "RIGHT", -62, 0)
    cb:SetPoint("TOP", frame.rangeButtons[1], "TOP", 0, 1)
    cb:SetChecked(true)
    local text = cb:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    text:SetPoint("LEFT", cb, "RIGHT", 0, 1)
    text:SetText(label)
    text:SetTextColor(unpack(color))
    cb:SetScript("OnClick", function(self) frame.chart:SetSeriesShown(key, self:GetChecked()) end)
    table.insert(frame.seriesToggles, cb)
    return text
  end
  frame.seriesToggles = {}
  Toggle("Quantity", "qty", { 0.7, 0.7, 0.7 })

  -- compare mode only: plot % change instead of gold
  local rel = CreateFrame("CheckButton", nil, right, "UICheckButtonTemplate")
  rel:SetSize(22, 22)
  rel:SetPoint("RIGHT", right, "RIGHT", -62, 0)
  rel:SetPoint("TOP", frame.rangeButtons[1], "TOP", 0, 1)
  rel:SetChecked(relative)
  local relText = rel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  relText:SetPoint("LEFT", rel, "RIGHT", 0, 1)
  relText:SetText("Relative %")
  rel:SetScript("OnClick", function(self)
    relative = self:GetChecked() and true or false
    UI:RefreshChart()
  end)
  rel:Hide()
  frame.relativeToggle = rel

  frame.chart = ns.Chart:Create(right)
  frame.chart:SetPoint("TOPLEFT", frame.rangeButtons[1], "BOTTOMLEFT", 0, -8)
  frame.chart:SetPoint("BOTTOMRIGHT", 0, 0)

  frame.buyButton = SmallButton(content, "Buy", 90)
  frame.buyButton:SetPoint("BOTTOMRIGHT", content, "BOTTOMRIGHT", -18, 0)
  frame.buyButton:SetScript("OnClick", function()
    local name = UI:BuyTarget()
    if name then ns.Buy:Open(name) end
  end)
  frame.buyButton:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    local name = UI:BuyTarget()
    if not ns.Refresh:Available() then
      GameTooltip:AddLine("Open the auction house to buy.")
    elseif name then
      GameTooltip:AddLine("Buy " .. name)
      GameTooltip:AddLine("Tip: double-click an item in the list to buy it.", 0.6, 0.6, 0.6)
    else
      GameTooltip:AddLine("Select a single item to buy (or double-click one).")
    end
    GameTooltip:Show()
  end)
  frame.buyButton:SetScript("OnLeave", function() GameTooltip:Hide() end)

  frame.status = content:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  frame.status:SetPoint("BOTTOMLEFT", 6, 4)
  frame.status:SetPoint("RIGHT", frame.buyButton, "LEFT", -8, 0)
  frame.status:SetJustifyH("LEFT")

  content:SetScript("OnShow", function() UI:RefreshList(); UI:RefreshChart() end)
  content:SetScript("OnHide", function()
    frame.houseMenu:Hide()
    frame.popup:Hide()
    frame.prompt:Hide()
  end)

  -- default view: AH currently open, else last viewed, else home AH if it has data
  local key = ns.Capture.currentKey or ns.db.lastView
  if not (key and ns.db.houses[key]) then
    key = ns.db.houses[ns.HomeKey()] and ns.HomeKey() or ns.Data:HouseKeys()[1]
  end
  viewKey = key
  SetTab("all")
end

function UI:Host(parent, left, top, right, bottom)
  local content = frame.content
  content:SetParent(parent)
  content:ClearAllPoints()
  content:SetPoint("TOPLEFT", parent, "TOPLEFT", left, top)
  content:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", right, bottom)
  content:Show()
end

-- Standalone window (minimap button / slash command).
function UI:Show()
  if not frame then Build() end
  if self.tabPanel and self.tabPanel:IsVisible() then
    return -- already visible inside the auction house tab
  end
  self:Host(frame, unpack(AH_INSETS))
  frame.money:SetText(ns.FormatMoney(GetMoney()))
  frame:Show()
end

function UI:Toggle()
  if frame and frame:IsShown() then
    frame:Hide()
  else
    self:Show()
  end
end

local function RefreshIfShown()
  if frame and frame.content:IsVisible() then
    UI:RefreshList()
    UI:RefreshChart()
  end
end

ns:Listen("DATA_CHANGED", function(key)
  if key and (not viewKey or not ns.db.houses[viewKey]) then viewKey = key end
  if not ns.db.houses[viewKey or ""] then viewKey = nil end
  RefreshIfShown()
end)
ns:Listen("FAVORITES_CHANGED", RefreshIfShown)
ns:Listen("LEDGER_CHANGED", function()
  if frame and frame.content:IsVisible() then UI:RefreshList() end
end)
ns:On("PLAYER_MONEY", function()
  if frame and frame:IsShown() then frame.money:SetText(ns.FormatMoney(GetMoney())) end
end)
ns:Listen("REFRESH_PROGRESS", function()
  if not frame then return end
  local name, left = ns.Refresh:Status()
  if name then
    frame.refreshText:SetText(("Updating prices from AH... (%d left)"):format(left))
  elseif left then
    frame.refreshText:SetText("Updating prices from AH...")
  else
    frame.refreshText:SetText("")
  end
end)
ns:On("AUCTION_HOUSE_CLOSED", function()
  -- Capture clears the AH key in its own handler; refresh the view without sync controls
  C_Timer.After(0, function() if frame then UI:RefreshList() end end)
end)

ns:Listen("AH_OPENED", function(key)
  if frame then UI:RefreshList() end
  -- remember the real AH size so the standalone window matches it
  if AuctionHouseFrame and AuctionHouseFrame.GetSize then
    local w, h = AuctionHouseFrame:GetSize()
    if w and w > 300 and h and h > 300 then
      ns.db.settings.ahSize = { w, h }
      if frame and not frame:IsShown() then frame:SetSize(w, h) end
    end
  end
  if frame and ns.db.houses[key] then UI:SetView(key) end
end)

---------------------------------------------------------------------------
-- "Charts" tab on the auction house, after the existing tabs (Auctionator's)
---------------------------------------------------------------------------
-- Where the charts sit inside the auction house frame (left, top, right, bottom).
local TAB_INSETS = { 24, -76, -14, 40 }

local function ShowTab()
  if not frame then Build() end
  local tab = UI.tab
  PanelTemplates_SetTab(AuctionFrame, tab:GetID())
  frame:Hide()
  UI.tabPanel:Show()
  UI:Host(UI.tabPanel, unpack(TAB_INSETS))
  UI:RefreshList()
  UI:RefreshChart()
end

local function CreateAHTab()
  if UI.tab or not AuctionFrame or not AuctionFrame.numTabs then
    ns.Debug("cannot add AH tab: no AuctionFrame tabs")
    return
  end
  local index = AuctionFrame.numTabs + 1
  local tab = CreateFrame("Button", "AuctionFrameTab" .. index, AuctionFrame, "AuctionTabTemplate")
  tab:SetID(index)
  tab:SetText("Charts")
  PanelTemplates_TabResize(tab, 0)
  tab:SetPoint("LEFT", _G["AuctionFrameTab" .. (index - 1)], "RIGHT", -15, 0)
  PanelTemplates_SetNumTabs(AuctionFrame, index)
  PanelTemplates_EnableTab(AuctionFrame, index)
  UI.tab = tab

  -- Opaque background so whatever the previous tab drew doesn't show through.
  local panel = CreateFrame("Frame", nil, AuctionFrame, "BackdropTemplate")
  panel:SetPoint("TOPLEFT", TAB_INSETS[1] - 8, TAB_INSETS[2] + 8)
  panel:SetPoint("BOTTOMRIGHT", TAB_INSETS[3] + 6, TAB_INSETS[4] - 6)
  panel:SetFrameLevel(AuctionFrame:GetFrameLevel() + 20)
  panel:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8" })
  panel:SetBackdropColor(0.06, 0.06, 0.07, 1)
  panel:Hide()
  UI.tabPanel = panel

  -- Our tab shows the charts; any other tab hides them. Hook the buttons
  -- directly (works no matter what their OnClick does) and Blizzard's tab
  -- handler (covers tabs added later and programmatic switches).
  tab:HookScript("OnClick", ShowTab)
  for i = 1, index - 1 do
    local other = _G["AuctionFrameTab" .. i]
    if other then other:HookScript("OnClick", function() panel:Hide() end) end
  end
  if AuctionFrameTab_OnClick then
    hooksecurefunc("AuctionFrameTab_OnClick", function(button)
      if button ~= tab then panel:Hide() end
    end)
  end
  AuctionFrame:HookScript("OnHide", function() panel:Hide() end)
  ns.Debug("added AH tab #" .. index)
end

-- Modern auction house (WoW Forever / retail-style AuctionHouseFrame):
-- use LibAHTab, the tab library Auctionator ships for this purpose.
-- Where the charts sit inside the AH frame (left, top, right, bottom).

local function CreateModernTab()
  local LibAHTab = LibStub and LibStub("LibAHTab-1-0", true)
  if UI.tab or not LibAHTab or not AuctionHouseFrame then
    ns.Debug("cannot add AH tab: LibAHTab=" .. tostring(LibAHTab ~= nil))
    return
  end
  local panel = CreateFrame("Frame", nil, AuctionHouseFrame)
  panel:SetAllPoints()
  panel:SetScript("OnShow", function()
    if not frame then Build() end
    frame:Hide()
    UI:Host(panel, unpack(AH_INSETS))
    UI:RefreshList()
    UI:RefreshChart()
  end)
  local ok, err = pcall(LibAHTab.CreateTab, LibAHTab, "AHTradeCharts", panel, "Charts", "AH Trade Charts")
  if not ok then
    ns.Print("could not add the Charts tab: " .. tostring(err))
    return
  end
  UI.tab = LibAHTab:GetButton("AHTradeCharts")
  UI.tabPanel = panel
  ns.Debug("added Charts tab (modern AH)")
end

-- Wait one frame so Auctionator has added its tabs first; ours goes after them.
ns:On("AUCTION_HOUSE_SHOW", function()
  if UI.tab then return end
  C_Timer.After(0, function()
    if AuctionHouseFrame then
      CreateModernTab()
    else
      CreateAHTab()
    end
  end)
end)

function UI:InitMinimap()
  local LDB = LibStub and LibStub("LibDataBroker-1.1", true)
  local DBIcon = LibStub and LibStub("LibDBIcon-1.0", true)
  if not (LDB and DBIcon) then return end
  local obj = LDB:NewDataObject(ADDON, {
    type = "launcher",
    text = "AH Trade Charts",
    icon = "Interface\\Icons\\INV_Misc_Coin_01",
    OnClick = function() UI:Toggle() end,
    OnTooltipShow = function(tt)
      tt:AddLine("AH Trade Charts")
      tt:AddLine("Click to open the price charts.", 1, 1, 1)
      tt:AddLine("/ahtc help for commands", 0.6, 0.6, 0.6)
    end,
  })
  DBIcon:Register(ADDON, obj, ns.db.settings.minimap)
  self.dbicon = DBIcon
end

function UI:UpdateMinimap()
  if not self.dbicon then return end
  if ns.db.settings.minimap.hide then
    self.dbicon:Hide(ADDON)
  else
    self.dbicon:Show(ADDON)
  end
end
