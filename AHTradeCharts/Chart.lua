local _, ns = ...

-- Price chart drawn with Line objects (straight lines between points).
--  * Single item: lowest price + quantity bars.
--  * Several series (compare / crafting): one line each, optional shaded
--    area between two series (crafting profit: green = profit, red = loss).
--  * resolution: nil = every data point, otherwise points are combined per
--    bucket of that many seconds (lowest price in the bucket), aligned to
--    local time (whole hours / days).
-- Hover snaps to the nearest data point.

local Chart = {}
ns.Chart = Chart

local PAD_LEFT, PAD_RIGHT, PAD_TOP, PAD_BOTTOM = 70, 12, 10, 22
local QTY_HEIGHT_FRAC = 0.22
local MARKER_MAX = 60 -- draw a dot on every point when there are at most this many
local FILL_COLUMN = 2 -- px width of the shading slices
local HOUR, DAY = 3600, 86400

local COLORS = {
  min = { 1, 0.82, 0.0 },
  qty = { 0.6, 0.6, 0.6, 0.35 },
  grid = { 1, 1, 1, 0.08 },
  gain = { 0.2, 0.9, 0.3, 0.2 },
  loss = { 1, 0.25, 0.25, 0.25 },
}

Chart.PALETTE = {
  { 1, 0.82, 0 }, { 0.35, 0.7, 1 }, { 0.4, 0.9, 0.4 }, { 1, 0.4, 0.4 },
  { 0.8, 0.5, 1 }, { 1, 0.6, 0.2 }, { 0.3, 0.95, 0.95 }, { 1, 0.55, 0.8 },
}

local function NiceStep(range, ticks)
  local raw = range / ticks
  local mag = 10 ^ math.floor(math.log10(raw))
  local norm = raw / mag
  local step
  if norm < 1.5 then step = 1 elseif norm < 3 then step = 2 elseif norm < 7 then step = 5 else step = 10 end
  return step * mag
end

local function ShortMoney(c)
  if c >= 10000 then
    local g = c / 10000
    if g >= 1000 then return ("%.1fkg"):format(g / 1000) end
    if g >= 100 then return ("%dg"):format(math.floor(g)) end
    return (("%.2fg"):format(g):gsub("%.?0+g$", "g"))
  elseif c >= 100 then
    return (("%.1fs"):format(c / 100):gsub("%.0s$", "s"))
  end
  return ("%dc"):format(c)
end

-- Seconds to add to a timestamp to get local wall-clock time.
local function TZOffset(t)
  local l, u = date("*t", t), date("!*t", t)
  l.isdst = false
  return time(l) - time(u)
end
Chart.TZOffset = TZOffset

-- Time-axis ticks on round values (whole hours / days) in local time.
local TICK_STEPS = { 15 * 60, 30 * 60, HOUR, 2 * HOUR, 3 * HOUR, 6 * HOUR, 12 * HOUR, DAY, 2 * DAY, 7 * DAY, 14 * DAY, 30 * DAY, 60 * DAY, 90 * DAY }

local function TimeTicks(fromT, toT, maxTicks)
  local span = toT - fromT
  local step = TICK_STEPS[#TICK_STEPS]
  for _, s in ipairs(TICK_STEPS) do
    if span / s <= maxTicks then step = s break end
  end
  local tz = TZOffset(fromT)
  local first = math.ceil((fromT + tz) / step) * step - tz
  local ticks = {}
  for t = first, toT, step do table.insert(ticks, t) end
  return ticks, step < DAY and "%H:%M" or "%d %b"
end

-- Keep points inside [fromT, toT]; combine them per bucket (lowest price,
-- average quantity) placed in the middle of the bucket.
local function Prepare(points, fromT, toT, resolution)
  local out, bucket, key = {}, nil, nil
  local tz = resolution and TZOffset(fromT or 0) or 0
  local function flush()
    if not bucket then return end
    bucket.qty = bucket.qtySum / bucket.count
    bucket.auctions = math.floor(bucket.nSum / bucket.count + 0.5)
    table.insert(out, bucket)
  end
  for _, p in ipairs(points) do
    if (not fromT or p.t >= fromT) and (not toT or p.t <= toT) then
      if not resolution then
        table.insert(out, p)
      else
        local k = math.floor((p.t + tz) / resolution)
        if k ~= key then
          flush()
          key = k
          bucket = { t = k * resolution - tz + resolution / 2, min = p.min, median = p.median,
                     qtySum = 0, nSum = 0, count = 0, bucketed = true }
        end
        bucket.min = math.min(bucket.min, p.min)
        bucket.qtySum = bucket.qtySum + p.qty
        bucket.nSum = bucket.nSum + p.auctions
        bucket.count = bucket.count + 1
      end
    end
  end
  flush()
  return out
end

-- Value of a series at time t on its straight line (nil outside its points).
local function Interpolate(points, t, valueFn)
  local prev
  for _, p in ipairs(points) do
    if p.t == t then return valueFn(p) end
    if p.t > t then
      if not prev then return nil end
      local a, b = valueFn(prev), valueFn(p)
      return a + (b - a) * (t - prev.t) / (p.t - prev.t)
    end
    prev = p
  end
  return nil
end

---------------------------------------------------------------------------
-- Widget
---------------------------------------------------------------------------
function Chart:Create(parent)
  local c = CreateFrame("Frame", nil, parent, "BackdropTemplate")
  c:SetBackdrop({
    bgFile = "Interface\\Buttons\\WHITE8X8",
    edgeFile = "Interface\\Buttons\\WHITE8X8",
    edgeSize = 1,
  })
  c:SetBackdropColor(0, 0, 0, 0.45)
  c:SetBackdropBorderColor(1, 1, 1, 0.12)

  local plot = CreateFrame("Frame", nil, c)
  plot:SetPoint("TOPLEFT", PAD_LEFT, -PAD_TOP)
  plot:SetPoint("BOTTOMRIGHT", -PAD_RIGHT, PAD_BOTTOM)
  plot:EnableMouse(true)
  c.plot = plot

  c.lines, c.lineCount = {}, 0
  c.textures, c.texCount = {}, 0
  c.labels, c.labelCount = {}, 0
  c.show = { min = true, qty = true }
  c.hoverDots = {}

  c.empty = c:CreateFontString(nil, "OVERLAY", "GameFontDisable")
  c.empty:SetPoint("CENTER")

  -- how big the visible price swing is, since the axis doesn't start at 0
  c.spread = plot:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  c.spread:SetPoint("TOPLEFT", 4, -2)

  c.cursorLine = plot:CreateTexture(nil, "OVERLAY")
  c.cursorLine:SetColorTexture(1, 1, 1, 0.35)
  c.cursorLine:SetWidth(1)
  c.cursorLine:Hide()

  for k, v in pairs(Chart) do
    if type(v) == "function" and k ~= "Create" then c[k] = v end
  end

  plot:SetScript("OnEnter", function() plot:SetScript("OnUpdate", function() c:UpdateHover() end) end)
  plot:SetScript("OnLeave", function()
    plot:SetScript("OnUpdate", nil)
    c.cursorLine:Hide()
    for _, d in ipairs(c.hoverDots) do d:Hide() end
    c.hoverT = nil
    GameTooltip:Hide()
  end)
  c:SetScript("OnSizeChanged", function() if c.points or c.multi then c:Redraw() end end)
  return c
end

function Chart:AcquireLine()
  self.lineCount = self.lineCount + 1
  local l = self.lines[self.lineCount]
  if not l then
    l = self.plot:CreateLine(nil, "ARTWORK")
    self.lines[self.lineCount] = l
  end
  l:Show()
  return l
end

function Chart:AcquireTexture(layer, sublevel)
  self.texCount = self.texCount + 1
  local t = self.textures[self.texCount]
  if not t then
    t = self.plot:CreateTexture(nil, "BACKGROUND")
    self.textures[self.texCount] = t
  end
  t:SetDrawLayer(layer or "BACKGROUND", sublevel or 0)
  t:ClearAllPoints()
  t:Show()
  return t
end

function Chart:AcquireLabel()
  self.labelCount = self.labelCount + 1
  local f = self.labels[self.labelCount]
  if not f then
    f = self:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    self.labels[self.labelCount] = f
  end
  f:ClearAllPoints()
  f:Show()
  return f
end

function Chart:ReleaseAll()
  for i = 1, #self.lines do self.lines[i]:Hide() end
  for i = 1, #self.textures do self.textures[i]:Hide() end
  for i = 1, #self.labels do self.labels[i]:Hide() end
  self.lineCount, self.texCount, self.labelCount = 0, 0, 0
  self.spread:SetText("")
end

---------------------------------------------------------------------------
-- Data in
---------------------------------------------------------------------------
-- Single item. points sorted by time; shows [fromT, toT] at `resolution`.
function Chart:SetData(points, fromT, toT, resolution)
  self.multi = nil
  self.fromT, self.toT, self.resolution = fromT, toT, resolution
  self.points = Prepare(points, fromT, toT, resolution)
  self:Redraw()
end

-- Several series: { { name =, color = {r,g,b}, points = {...} }, ... }
-- relative: plot % change from each series' first point.
-- opts.fill = { a = 1, b = 2, good = function(va, vb) ... end }: shade between
-- series a and b, green where good() is true, red otherwise.
function Chart:SetMulti(series, fromT, toT, relative, opts, resolution)
  self.points = nil
  self.fromT, self.toT, self.relative, self.resolution = fromT, toT, relative, resolution
  self.opts = opts or {}
  self.multi = {}
  for _, sr in ipairs(series) do
    table.insert(self.multi, { name = sr.name, color = sr.color, points = Prepare(sr.points, fromT, toT, resolution) })
  end
  self:Redraw()
end

function Chart:SetSeriesShown(key, shown)
  self.show[key] = shown
  if self.points or self.multi then self:Redraw() end
end

-- The series currently drawn, in one shape for both modes.
function Chart:Series()
  if self.multi then return self.multi end
  if self.points then
    return { { name = "Min buyout", color = COLORS.min, points = self.points, single = true } }
  end
  return {}
end

function Chart:Value(sr, p)
  if self.relative and not sr.single then
    local base = sr.points[1].min
    return base > 0 and (p.min / base - 1) * 100 or 0
  end
  return p.min
end

---------------------------------------------------------------------------
-- Drawing
---------------------------------------------------------------------------
function Chart:DrawAxes(fromT, toT, lo, hi, step, w, labelFn)
  local X, Y = self.X, self.Y
  local v = lo
  while v <= hi + step / 2 do
    local y = Y(v)
    local g = self:AcquireTexture("BACKGROUND")
    g:SetColorTexture(unpack(COLORS.grid))
    g:SetHeight(1)
    g:SetPoint("BOTTOMLEFT", self.plot, "BOTTOMLEFT", 0, y)
    g:SetPoint("BOTTOMRIGHT", self.plot, "BOTTOMRIGHT", 0, y)
    local lab = self:AcquireLabel()
    lab:SetPoint("RIGHT", self.plot, "BOTTOMLEFT", -6, y)
    lab:SetText(labelFn(v))
    v = v + step
  end
  local ticks, fmt = TimeTicks(fromT, toT, math.max(2, math.floor(w / 90)))
  for _, t in ipairs(ticks) do
    local x = X(t)
    local g = self:AcquireTexture("BACKGROUND")
    g:SetColorTexture(1, 1, 1, 0.04)
    g:SetWidth(1)
    g:SetPoint("TOP", self.plot, "TOPLEFT", x, 0)
    g:SetPoint("BOTTOM", self.plot, "BOTTOMLEFT", x, 0)
    local lab = self:AcquireLabel()
    local anchor = (x < 25 and "TOPLEFT") or (x > w - 25 and "TOPRIGHT") or "TOP"
    lab:SetPoint(anchor, self.plot, "BOTTOMLEFT", x, -4)
    lab:SetText(date(fmt, t))
  end
end

function Chart:DrawLine(sr, sublevel)
  local X, Y, pts = self.X, self.Y, sr.points
  local color = sr.color
  for i, p in ipairs(pts) do
    local x1, y1 = X(p.t), Y(self:Value(sr, p))
    local nxt = pts[i + 1]
    if nxt then
      local l = self:AcquireLine()
      l:SetDrawLayer("ARTWORK", sublevel)
      l:SetThickness(2)
      l:SetColorTexture(color[1], color[2], color[3], 1)
      l:SetStartPoint("BOTTOMLEFT", self.plot, x1, y1)
      l:SetEndPoint("BOTTOMLEFT", self.plot, X(nxt.t), Y(self:Value(sr, nxt)))
    end
    if #pts <= MARKER_MAX then
      local d = self:AcquireTexture("ARTWORK", math.min(7, sublevel + 1))
      d:SetColorTexture(color[1], color[2], color[3], 1)
      d:SetSize(4, 4)
      d:SetPoint("CENTER", self.plot, "BOTTOMLEFT", x1, y1)
    end
  end
end

-- Shade between the straight lines of two series, in thin vertical slices
-- (only where both series have data).
function Chart:DrawFill(fill, w)
  local a, b = self.multi[fill.a], self.multi[fill.b]
  if not (a and b and #a.points > 1 and #b.points > 1) then return end
  local function va(p) return self:Value(a, p) end
  local function vb(p) return self:Value(b, p) end
  local t0 = math.max(a.points[1].t, b.points[1].t)
  local t1 = math.min(a.points[#a.points].t, b.points[#b.points].t)
  if t1 <= t0 then return end
  local x0, x1 = self.X(t0), self.X(t1)
  local x = x0
  while x < x1 do
    local xe = math.min(x + FILL_COLUMN, x1)
    local t = self.tAt((x + xe) / 2)
    local ya, yb = Interpolate(a.points, t, va), Interpolate(b.points, t, vb)
    if ya and yb then
      local lo, hi = self.Y(math.min(ya, yb)), self.Y(math.max(ya, yb))
      if hi - lo >= 0.5 then
        local r = self:AcquireTexture("BORDER")
        r:SetColorTexture(unpack(fill.good(ya, yb) and COLORS.gain or COLORS.loss))
        r:SetPoint("BOTTOMLEFT", self.plot, "BOTTOMLEFT", x, lo)
        r:SetSize(xe - x, hi - lo)
      end
    end
    x = xe
  end
end

function Chart:Redraw()
  self:ReleaseAll()
  self.hoverT = nil
  local series = self:Series()
  local w, h = self.plot:GetWidth(), self.plot:GetHeight()
  local any = false
  for _, sr in ipairs(series) do if #sr.points > 0 then any = true end end
  if not any or w <= 0 or h <= 0 then
    self.empty:SetText((self.points or self.multi) and "No data in this period" or "Select an item")
    self.empty:Show()
    self.X = nil
    return
  end
  self.empty:Hide()
  local single = self.points ~= nil
  local showLine = not (single and not self.show.min)

  local first, last, lo, hi, qmax = math.huge, -math.huge, math.huge, -math.huge, 0
  for _, sr in ipairs(series) do
    if #sr.points > 0 then
      first = math.min(first, sr.points[1].t)
      last = math.max(last, sr.points[#sr.points].t)
    end
    for _, p in ipairs(sr.points) do
      if showLine then
        local v = self:Value(sr, p)
        lo, hi = math.min(lo, v), math.max(hi, v)
      end
      if single then qmax = math.max(qmax, p.qty) end
    end
  end
  if lo == math.huge then lo, hi = 0, 1 end
  -- "All" has no fixed start: begin where the data begins
  local fromT = self.fromT and self.fromT > 0 and self.fromT or first
  local toT = self.toT or last
  if toT <= fromT then toT = fromT + HOUR end

  local relative = self.relative and not single
  local dataLo, dataHi = lo, hi
  if relative then
    lo, hi = math.min(lo, 0), math.max(hi, 0)
    if hi - lo < 1 then lo, hi = lo - 1, hi + 1 end
  elseif hi - lo < 1 then
    lo, hi = math.max(0, lo * 0.9 - 1), hi * 1.1 + 1
  end
  local step = NiceStep(hi - lo, 4)
  lo = math.floor(lo / step) * step
  if not relative then lo = math.max(0, lo) end
  hi = math.ceil(hi / step) * step
  if hi <= lo then hi = lo + step end

  local priceBottom = (single and self.show.qty and qmax > 0) and h * QTY_HEIGHT_FRAC or 0
  local priceH = h - priceBottom
  self.X = function(t) return (t - fromT) / (toT - fromT) * w end
  self.tAt = function(x) return fromT + x / w * (toT - fromT) end
  self.Y = function(v) return priceBottom + (v - lo) / (hi - lo) * priceH end

  self:DrawAxes(fromT, toT, lo, hi, step, w, relative
    and function(v) return ("%+d%%"):format(math.floor(v + 0.5)) end
    or function(v) return ShortMoney(math.floor(v + 0.5)) end)

  if not relative and dataLo > 0 and dataHi > dataLo then
    self.spread:SetText(("lowest to highest: %+.0f%%"):format((dataHi / dataLo - 1) * 100))
  end

  if relative then -- 0% reference line
    local z = self:AcquireTexture("BORDER")
    z:SetColorTexture(1, 1, 1, 0.3)
    z:SetHeight(1)
    z:SetPoint("BOTTOMLEFT", self.plot, "BOTTOMLEFT", 0, self.Y(0))
    z:SetPoint("BOTTOMRIGHT", self.plot, "BOTTOMRIGHT", 0, self.Y(0))
  end

  if single and self.show.qty and qmax > 0 then
    local pts = series[1].points
    local barW = math.max(1, math.min(8, w / #pts - 1))
    for _, p in ipairs(pts) do
      if p.qty > 0 then
        local b = self:AcquireTexture("BORDER")
        b:SetColorTexture(unpack(COLORS.qty))
        b:SetSize(barW, math.max(1, p.qty / qmax * (priceBottom - 4)))
        b:SetPoint("BOTTOM", self.plot, "BOTTOMLEFT", self.X(p.t), 0)
      end
    end
  end

  if self.multi and self.opts and self.opts.fill then self:DrawFill(self.opts.fill, w) end

  if showLine then
    for i, sr in ipairs(series) do
      if #sr.points > 0 then self:DrawLine(sr, math.min(5, i)) end
    end
  end
end

---------------------------------------------------------------------------
-- Hover
---------------------------------------------------------------------------
function Chart:TooltipTime(t)
  if self.resolution and self.resolution >= DAY then return date("%a %d %b %Y", t) end
  if self.resolution and self.resolution >= HOUR then
    return date("%a %d %b %Y  %H:00", t - self.resolution / 2) .. date(" - %H:00", t + self.resolution / 2)
  end
  return date("%a %d %b %Y  %H:%M", t)
end

function Chart:UpdateHover()
  if not self.X then return end
  local series = self:Series()
  local x = GetCursorPosition() / self.plot:GetEffectiveScale() - self.plot:GetLeft()
  -- snap to the nearest data point of any series
  local bestT, bestD
  for _, sr in ipairs(series) do
    for _, p in ipairs(sr.points) do
      local d = math.abs(self.X(p.t) - x)
      if not bestD or d < bestD then bestT, bestD = p.t, d end
    end
  end
  if not bestT then return end
  local px = self.X(bestT)
  self.cursorLine:ClearAllPoints()
  self.cursorLine:SetPoint("TOP", self.plot, "TOPLEFT", px, 0)
  self.cursorLine:SetPoint("BOTTOM", self.plot, "BOTTOMLEFT", px, 0)
  self.cursorLine:Show()
  if self.hoverT == bestT then return end
  self.hoverT = bestT

  -- each series' own point closest to that time (within one bucket / 12h)
  local tolerance = math.max(self.resolution or 0, DAY / 2)
  GameTooltip:SetOwner(self.plot, "ANCHOR_CURSOR_RIGHT", 12, 0)
  GameTooltip:ClearLines()
  GameTooltip:AddLine(self:TooltipTime(bestT), 1, 1, 1)
  local nears = {}
  for i, sr in ipairs(series) do
    local near, nearD
    for _, p in ipairs(sr.points) do
      local d = math.abs(p.t - bestT)
      if not nearD or d < nearD then near, nearD = p, d end
    end
    local dot = self.hoverDots[i]
    if not dot then
      dot = self.plot:CreateTexture(nil, "OVERLAY")
      dot:SetSize(7, 7)
      self.hoverDots[i] = dot
    end
    dot:ClearAllPoints()
    if near and nearD <= tolerance then
      nears[i] = near
      local v = self:Value(sr, near)
      dot:SetColorTexture(sr.color[1], sr.color[2], sr.color[3], 1)
      dot:SetPoint("CENTER", self.plot, "BOTTOMLEFT", self.X(near.t), self.Y(v))
      dot:SetShown(not (sr.single and not self.show.min))
      local r, g, b = unpack(sr.color)
      local value = ns.FormatMoney(near.min)
      if self.relative and not sr.single then value = value .. ("  (%+.1f%%)"):format(v) end
      if near.bucketed and near.count and near.count > 1 then value = value .. " |cff888888(lowest)|r" end
      GameTooltip:AddDoubleLine(sr.name, value, r, g, b, 1, 1, 1)
      if sr.single then
        if near.qty > 0 then
          GameTooltip:AddDoubleLine("Available", math.floor(near.qty + 0.5), 0.8, 0.8, 0.8, 1, 1, 1)
        end
        if near.auctions > 0 then
          GameTooltip:AddDoubleLine("Auctions", near.auctions, 0.8, 0.8, 0.8, 1, 1, 1)
        end
      end
    else
      dot:Hide()
    end
  end
  for i = #series + 1, #self.hoverDots do self.hoverDots[i]:Hide() end
  if self.tooltipExtra and self.multi then self.tooltipExtra(nears, bestT) end
  GameTooltip:Show()
end
