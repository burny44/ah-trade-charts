local _, ns = ...

-- Buying from the charts window (modern auction house).
--  1. Browse-search the exact item name to get its item key.
--  2. Search that item key (sorted by price).
--  3a. Commodities (stackables): enter a quantity -> Buy asks the AH for the
--      exact price (StartCommoditiesPurchase) -> Confirm buys it.
--  3b. Single items: pick a listing -> Buy places a buyout (PlaceBid).
-- The AH only accepts purchases from a real mouse click, so every purchase
-- call is made directly inside a button's OnClick.

local Buy = {}
ns.Buy = Buy

local MAX_ROWS = 6
local SEARCH_TIMEOUT = 8
local NAME_WAIT = 2

local st        -- current purchase state
local dialog
local driver = CreateFrame("Frame")
driver:Hide()

local function Money(c) return ns.FormatMoney(c or 0) end

function Buy:IsSearching()
  return st ~= nil and (st.step == "wait" or st.step == "browse" or st.step == "search")
end

local function Ready()
  if ns.Capture:IsBusy() then return false end
  local _, refreshLeft = ns.Refresh:Status()
  if refreshLeft then return false end -- let running/queued price refreshes finish
  if C_AuctionHouse.IsThrottledMessageSystemReady then
    return C_AuctionHouse.IsThrottledMessageSystemReady()
  end
  return true
end

local function PriceSorts()
  local order = Enum and Enum.AuctionHouseSortOrder and Enum.AuctionHouseSortOrder.Price or 0
  return { { sortOrder = order, reverseSort = false } }
end

---------------------------------------------------------------------------
-- Dialog
---------------------------------------------------------------------------
local function SetStatus(text) dialog.status:SetText(text or "") end

-- Estimated cost of buying qty from the cheapest commodity listings.
local function CommodityEstimate(qty)
  local left, total = qty, 0
  for _, l in ipairs(st.listings) do
    local take = math.min(left, l.quantity)
    total = total + take * l.unitPrice
    left = left - take
    if left <= 0 then return total, true end
  end
  return total, false
end

local function UpdateDialog()
  if not (dialog and st) then return end
  local rows = dialog.rows
  for i = 1, MAX_ROWS do rows[i]:Hide() end
  dialog.qtyBox:SetShown(st.commodity == true and st.step ~= "done")
  dialog.qtyLabel:SetShown(st.commodity == true and st.step ~= "done")
  local buy = dialog.buyButton

  if st.step == "ready" or st.step == "pricing" or st.step == "confirm" or st.step == "buying" then
    for i, l in ipairs(st.listings) do
      if i > MAX_ROWS then break end
      local r = rows[i]
      if st.commodity then
        r.text:SetText(("%s each   |cff888888%d available|r"):format(Money(l.unitPrice), l.quantity))
        r.sel:Hide()
      else
        r.text:SetText(("%s   |cff888888x%d|r"):format(Money(l.buyoutAmount), l.quantity))
        r.sel:SetShown(i == st.selected)
      end
      r:Show()
    end
  end

  if st.step == "ready" then
    if st.commodity then
      local qty = tonumber(dialog.qtyBox:GetText()) or 0
      local total, enough = CommodityEstimate(qty)
      if qty <= 0 then
        buy:SetText("Buy"); buy:Disable(); SetStatus("Enter how many to buy.")
      elseif not enough then
        buy:SetText("Buy"); buy:Disable(); SetStatus("Not that many listed.")
      else
        buy:SetText("Buy " .. qty); buy:Enable()
        SetStatus(("About %s for %d (exact price on the next step)."):format(Money(total), qty))
      end
    else
      local l = st.listings[st.selected]
      if l then
        buy:SetText("Buy"); buy:Enable()
        SetStatus(("Selected: %s for %d."):format(Money(l.buyoutAmount), l.quantity))
      else
        buy:Disable()
      end
    end
  elseif st.step == "confirm" then
    buy:SetText("Confirm"); buy:Enable()
    SetStatus(("Exact price: %s for %d (%s each). Click Confirm to buy."):format(
      Money(st.total), st.qty, Money(st.unit)))
  elseif st.step == "pricing" then
    buy:Disable(); SetStatus("Getting the exact price...")
  elseif st.step == "buying" then
    buy:Disable(); SetStatus("Buying...")
  else
    buy:SetText("Buy"); buy:Disable()
  end
  dialog.money:SetText("You have " .. Money(GetMoney()))
end

local function CreateDialog()
  local d = CreateFrame("Frame", "AHTradeChartsBuyDialog", UIParent, "BackdropTemplate")
  d:SetFrameStrata("FULLSCREEN_DIALOG")
  d:SetSize(330, 250)
  d:SetPoint("CENTER", 0, 60)
  d:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
  d:SetBackdropColor(0.05, 0.05, 0.05, 0.97)
  d:SetBackdropBorderColor(1, 0.82, 0, 0.5)
  d:EnableMouse(true)
  d:SetMovable(true)
  d:RegisterForDrag("LeftButton")
  d:SetScript("OnDragStart", d.StartMoving)
  d:SetScript("OnDragStop", d.StopMovingOrSizing)
  table.insert(UISpecialFrames, "AHTradeChartsBuyDialog")

  d.icon = d:CreateTexture(nil, "ARTWORK")
  d.icon:SetSize(28, 28)
  d.icon:SetPoint("TOPLEFT", 12, -12)
  d.title = d:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  d.title:SetPoint("LEFT", d.icon, "RIGHT", 8, 0)
  d.title:SetPoint("RIGHT", -12, 0)
  d.title:SetJustifyH("LEFT")
  d.title:SetWordWrap(false)

  d.rows = {}
  for i = 1, MAX_ROWS do
    local r = CreateFrame("Button", nil, d)
    r:SetHeight(18)
    r:SetPoint("TOPLEFT", 14, -48 - (i - 1) * 18)
    r:SetPoint("RIGHT", -14, 0)
    r.sel = r:CreateTexture(nil, "BACKGROUND")
    r.sel:SetAllPoints()
    r.sel:SetColorTexture(1, 0.82, 0, 0.18)
    local hl = r:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 1, 1, 0.08)
    r.text = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.text:SetPoint("LEFT", 4, 0)
    r:SetScript("OnClick", function()
      if st and not st.commodity and st.step == "ready" then
        st.selected = i
        UpdateDialog()
      end
    end)
    r:Hide()
    d.rows[i] = r
  end

  d.qtyLabel = d:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  d.qtyLabel:SetPoint("BOTTOMLEFT", 14, 78)
  d.qtyLabel:SetText("Quantity:")
  d.qtyBox = CreateFrame("EditBox", nil, d, "InputBoxTemplate")
  d.qtyBox:SetSize(60, 20)
  d.qtyBox:SetPoint("LEFT", d.qtyLabel, "RIGHT", 10, 0)
  d.qtyBox:SetAutoFocus(false)
  d.qtyBox:SetNumeric(true)
  d.qtyBox:SetScript("OnTextChanged", function()
    if st and st.step == "confirm" then
      -- quantity changed after pricing: start over
      C_AuctionHouse.CancelCommoditiesPurchase()
      st.step = "ready"
    end
    UpdateDialog()
  end)
  d.qtyBox:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)

  d.status = d:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  d.status:SetPoint("BOTTOMLEFT", 14, 52)
  d.status:SetPoint("RIGHT", -14, 0)
  d.status:SetJustifyH("LEFT")

  d.money = d:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  d.money:SetPoint("BOTTOMLEFT", 14, 16)

  d.cancel = CreateFrame("Button", nil, d, "UIPanelButtonTemplate")
  d.cancel:SetSize(80, 22)
  d.cancel:SetPoint("BOTTOMRIGHT", -12, 10)
  d.cancel:SetText("Close")
  d.cancel:SetScript("OnClick", function() d:Hide() end)

  d.buyButton = CreateFrame("Button", nil, d, "UIPanelButtonTemplate")
  d.buyButton:SetSize(110, 22)
  d.buyButton:SetPoint("RIGHT", d.cancel, "LEFT", -6, 0)
  d.buyButton:SetText("Buy")
  d.buyButton:SetScript("OnClick", function() Buy:OnBuyClicked() end)

  d:SetScript("OnHide", function()
    if st and (st.step == "pricing" or st.step == "confirm") then
      C_AuctionHouse.CancelCommoditiesPurchase()
    end
    st = nil
    driver:Hide()
  end)
  d:Hide()
  return d
end

---------------------------------------------------------------------------
-- Flow
---------------------------------------------------------------------------
function Buy:Open(name)
  if not ns.Refresh:Available() then
    ns.Print("open the auction house to buy.")
    return
  end
  dialog = dialog or CreateDialog()
  local id = ns.Data:FindItemInfo(name)
  dialog.icon:SetTexture(id and ns.GetItemIcon(id) or 134400)
  dialog.title:SetText(name)
  dialog.qtyBox:SetText("1")
  st = { name = name, step = "wait", listings = {}, selected = 1, since = GetTime() }
  dialog:Show()
  SetStatus("Searching the auction house...")
  UpdateDialog()
  driver:Show()
end

local function Done(message)
  if not st then return end
  st.step = "done"
  SetStatus(message)
  UpdateDialog()
  driver:Hide()
end

-- find the exact item among browse results
local function FindItemKey()
  local wanted = st.name:lower()
  local unknown = 0
  for _, r in ipairs(C_AuctionHouse.GetBrowseResults() or {}) do
    local info = r.itemKey and C_AuctionHouse.GetItemKeyInfo(r.itemKey)
    if not (info and info.itemName) then
      unknown = unknown + 1
    elseif info.itemName:lower() == wanted then
      return r.itemKey
    end
  end
  return nil, unknown
end

local function SearchListings()
  st.step = "search"
  st.since = GetTime()
  C_AuctionHouse.SendSearchQuery(st.itemKey, PriceSorts(), true)
end

driver:SetScript("OnUpdate", function()
  if not st then driver:Hide() return end
  local now = GetTime()
  if st.step == "wait" then
    if Ready() then
      st.step, st.since, st.gotBrowse = "browse", now, nil
      C_AuctionHouse.SendBrowseQuery({ searchString = st.name, sorts = {}, filters = {}, itemClassFilters = {} })
    end
  elseif st.step == "browse" then
    if st.gotBrowse then
      local key, unknown = FindItemKey()
      if key then
        st.itemKey = key
        SearchListings()
      elseif unknown == 0 or now - st.gotBrowse > NAME_WAIT then
        Done("None listed right now.")
      end
    elseif now - st.since > SEARCH_TIMEOUT then
      Done("The auction house didn't answer. Try again.")
    end
  elseif st.step == "search" then
    if now - st.since > SEARCH_TIMEOUT then Done("The auction house didn't answer. Try again.") end
  end
end)

local function OnBrowse()
  if st and st.step == "browse" then st.gotBrowse = st.gotBrowse or GetTime() end
end
ns:On("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", OnBrowse)
ns:On("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", OnBrowse)

ns:On("COMMODITY_SEARCH_RESULTS_UPDATED", function(itemID)
  if not (st and st.step == "search" and st.itemKey and itemID == st.itemKey.itemID) then return end
  st.commodity = true
  st.listings = {}
  for i = 1, C_AuctionHouse.GetNumCommoditySearchResults(itemID) do
    local r = C_AuctionHouse.GetCommoditySearchResultInfo(itemID, i)
    if r and r.quantity > (r.numOwnerItems or 0) then
      table.insert(st.listings, { unitPrice = r.unitPrice, quantity = r.quantity - (r.numOwnerItems or 0) })
    end
  end
  st.step = "ready"
  driver:Hide()
  if #st.listings == 0 then return Done("None listed right now (except your own).") end
  UpdateDialog()
end)

ns:On("ITEM_SEARCH_RESULTS_UPDATED", function(itemKey)
  if not (st and st.step == "search" and st.itemKey and itemKey and itemKey.itemID == st.itemKey.itemID) then return end
  st.commodity = false
  st.listings = {}
  local wanted = st.name:lower()
  for i = 1, C_AuctionHouse.GetNumItemSearchResults(st.itemKey) do
    local r = C_AuctionHouse.GetItemSearchResultInfo(st.itemKey, i)
    local linkName = r and r.itemLink and r.itemLink:match("|h%[(.-)%]|h")
    if r and r.buyoutAmount and r.buyoutAmount > 0 and not r.containsOwnerItem
      and (not linkName or linkName:lower() == wanted) then
      table.insert(st.listings, { auctionID = r.auctionID, buyoutAmount = r.buyoutAmount, quantity = r.quantity or 1 })
    end
  end
  table.sort(st.listings, function(a, b) return a.buyoutAmount < b.buyoutAmount end)
  st.step, st.selected = "ready", 1
  driver:Hide()
  if #st.listings == 0 then return Done("No buyout listings right now (except your own).") end
  UpdateDialog()
end)

-- Called from the Buy button's OnClick (a real mouse click).
function Buy:OnBuyClicked()
  if not st then return end
  if st.commodity then
    local itemID = st.itemKey.itemID
    if st.step == "ready" then
      local qty = tonumber(dialog.qtyBox:GetText()) or 0
      if qty <= 0 then return end
      st.qty = qty
      st.step = "pricing"
      C_AuctionHouse.StartCommoditiesPurchase(itemID, qty)
    elseif st.step == "confirm" then
      if (st.total or 0) > GetMoney() then return SetStatus("|cffff4444You don't have enough gold.|r") end
      st.step = "buying"
      C_AuctionHouse.ConfirmCommoditiesPurchase(itemID, st.qty)
    end
  else
    local l = st.listings[st.selected]
    if st.step ~= "ready" or not l then return end
    if l.buyoutAmount > GetMoney() then return SetStatus("|cffff4444You don't have enough gold.|r") end
    st.step = "buying"
    st.boughtFor = l.buyoutAmount
    st.boughtQty = l.quantity
    local mine = st
    C_AuctionHouse.PlaceBid(l.auctionID, l.buyoutAmount)
    -- if the AH never confirms, don't leave the dialog stuck on "Buying..."
    C_Timer.After(6, function()
      if st == mine and st.step == "buying" then
        st.step = "ready"
        SetStatus("No answer from the AH - check your mailbox. Searching again...")
        SearchListings()
        driver:Show()
      end
    end)
  end
  UpdateDialog()
end

ns:On("COMMODITY_PRICE_UPDATED", function(unitPrice, totalPrice)
  if not (st and st.step == "pricing") then return end
  st.unit, st.total, st.step = unitPrice, totalPrice, "confirm"
  UpdateDialog()
end)

ns:On("COMMODITY_PRICE_UNAVAILABLE", function()
  if not (st and st.step == "pricing") then return end
  st.step = "ready"
  UpdateDialog()
  SetStatus("|cffff4444That quantity isn't available any more. Searching again...|r")
  SearchListings()
  driver:Show()
end)

local function Bought(what, qty, total)
  ns.Print("bought " .. what .. ".")
  ns.Ledger:AddBuy(st.name, qty, total, st.itemKey and st.itemKey.itemID)
  local name = st.name
  ns.Refresh:Queue({ name }, true) -- record the new lowest price
  st.step = "ready"
  SetStatus("|cff44ff44Bought " .. what .. ".|r Searching again...")
  SearchListings()
  driver:Show()
end

ns:On("COMMODITY_PURCHASE_SUCCEEDED", function()
  if not (st and st.step == "buying") then return end
  Bought(("%dx %s for %s"):format(st.qty, st.name, Money(st.total)), st.qty, st.total)
end)

ns:On("COMMODITY_PURCHASE_FAILED", function()
  if not (st and st.step == "buying") then return end
  st.step = "ready"
  UpdateDialog()
  SetStatus("|cffff4444Purchase failed.|r")
end)

ns:On("AUCTION_HOUSE_PURCHASE_COMPLETED", function()
  if not (st and st.step == "buying" and not st.commodity) then return end
  Bought(("%s for %s"):format(st.name, Money(st.boughtFor)), st.boughtQty or 1, st.boughtFor)
end)

ns:On("AUCTION_HOUSE_SHOW_ERROR", function()
  if not (st and st.step == "buying") then return end
  st.step = "ready"
  UpdateDialog()
  SetStatus("|cffff4444The auction house refused the purchase (sold already?).|r")
end)

ns:On("PLAYER_MONEY", function() if dialog and dialog:IsShown() then UpdateDialog() end end)
ns:On("AUCTION_HOUSE_CLOSED", function() if dialog then dialog:Hide() end end)
