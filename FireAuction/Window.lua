-- The price window (/fah, the key binding, or Prices on the auction house):
-- search your saved prices, pick an item, and see its price over time. Its
-- second tab, Profit, is what your Quick buy sessions made (Profit.lua).
local _, ns = ...

local Window = {}
ns.Window = Window

local WIDTH, HEIGHT = 680, 430
local LIST_W = 260
local ROWS, ROW_H = 15, 20
local GRAPH_H = 170

local PRICE_COLOR = { 1, 0.82, 0 }
local TREND_COLOR = { 0.45, 0.65, 1 }

local frame, search, sortButton, countText, rows = nil, nil, nil, nil, {}
local titleText, houseButton, UpdateHouse
local prices, profit, tab = nil, nil, 1 -- the two tabs' contents, and the one showing
local detail = {}
local results, offset, selected = {}, 0, nil

local SORTS = {
	{ key = "name", label = "Name" },
	{ key = "price", label = "Price" },
	{ key = "rising", label = "Rising" },
	{ key = "falling", label = "Falling" },
	{ key = "flip", label = "Flip" },
	{ key = "alerts", label = "Alerts" },
}
local sortIndex = 1
local SEARCH_DELAY = 0.15 -- seconds after the last letter typed before searching

-- Sorts other addons add (FireAuction.AddSort): { key, label, help,
-- value = fn(itemID, house) -> copper or nil, detail = fn(itemID, house) ->
-- a line for the item's details or nil }. They list the items with a value,
-- highest first.
function Window.AddSort(s)
	SORTS[#SORTS + 1] = s
end

-- Which auction house's prices the window shows: "faction" or "neutral" if
-- switched, else nil - the one you're at (your faction's when you aren't).
local view = nil
local function View()
	return view or ns.house or "faction"
end

-- (ids here are Data.lua's keys: a suffix's key for "of the Monkey" items.)
local function ItemIcon(key)
	local id = ns.Data.ItemID(key)
	return (C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(id))
		or (GetItemIcon and GetItemIcon(id)) or 134400 -- question mark
end

---------------------------------------------------------------------------
-- Favorites: pinned to the top of the list in every sort (all characters).
---------------------------------------------------------------------------
local function IsFavorite(id)
	return ns.db.favorites[id] == true
end

local STAR_ATLAS_ON, STAR_ATLAS_OFF = "auctionhouse-icon-favorite", "auctionhouse-icon-favorite-off"
local hasStarAtlas = C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(STAR_ATLAS_ON) ~= nil

-- on: filled star; off: an empty one (or a faded star without the atlas).
local function SetStar(texture, on)
	if hasStarAtlas then
		texture:SetAtlas(on and STAR_ATLAS_ON or STAR_ATLAS_OFF)
		texture:SetAlpha(1)
	else
		texture:SetTexture("Interface\\Common\\ReputationStar")
		texture:SetTexCoord(0, 0.5, 0, 0.5)
		texture:SetDesaturated(not on)
		texture:SetAlpha(on and 1 or 0.4)
	end
end

-- Rows at their alert price: green at or below it (cheap), orange at or above.
local ALERT_COLORS = { below = { 0.25, 1, 0.25 }, above = { 1, 0.55, 0.1 } }

local function QualityColor(key)
	local q = C_Item and C_Item.GetItemQualityByID and C_Item.GetItemQualityByID(ns.Data.ItemID(key))
	local c = q and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
	if c then return c.r, c.g, c.b end
	return 1, 1, 1
end

---------------------------------------------------------------------------
-- Results
---------------------------------------------------------------------------
-- Every item for the sort and auction house shown, in order, each with its
-- name lowercased for searching: built once, and a search only picks from it
-- (keeping the order) - so typing doesn't redo the names, prices and sort of
-- every item. Built a few milliseconds a frame (tens of thousands of items
-- at once would freeze the game a moment), the rows keeping the old list
-- until it's done; also while the window is closed, so it opens at once.
-- Items without a name yet are kept apart (unnamed), listed last until
-- their names arrive.
local all, unnamed, order -- the list; entries waiting for a name; its sort
local searched, searchedIn -- the search the rows are for, and the list they're from
local stale = true -- prices, sort or auction house changed since the list was built
local building -- the coroutine building the next one
local BUILD_MS = 8 -- milliseconds a frame for it while the list shows
local BUILD_MS_CLOSED = 2 -- while it doesn't
local deadline = 0
-- Each item's entry, kept from one list to the next: building anew every
-- time made tens of thousands of tables and names to clean up after, which
-- stalled frames as much as the building did.
local entries = {}

local function Pause()
	if debugprofilestop() > deadline then coroutine.yield() end
end

-- Sorts in steps: pieces of SORT_RUN with table.sort, then merged.
local SORT_RUN = 512
local function SortInSteps(list, less)
	local n = #list
	for lo = 1, n, SORT_RUN do
		local hi, run = math.min(lo + SORT_RUN - 1, n), {}
		for i = lo, hi do run[#run + 1] = list[i] end
		table.sort(run, less)
		for i = lo, hi do list[i] = run[i - lo + 1] end
		Pause()
	end
	local src, dst, width = list, {}, SORT_RUN
	while width < n do
		local k = 1
		for lo = 1, n, 2 * width do
			local mid, hi = math.min(lo + width - 1, n), math.min(lo + 2 * width - 1, n)
			local i, j = lo, mid + 1
			while i <= mid and j <= hi do
				if less(src[j], src[i]) then
					dst[k], j = src[j], j + 1
				else
					dst[k], i = src[i], i + 1
				end
				k = k + 1
				if k % 256 == 0 then Pause() end
			end
			for x = i, mid do dst[k], k = src[x], k + 1 end
			for x = j, hi do dst[k], k = src[x], k + 1 end
		end
		src, dst = dst, src
		width = width * 2
	end
	return src
end

-- The list, its unnamed entries and its sort (run as a coroutine: Pause).
local function MakeList()
	local list, waiting = {}, {}
	local realm = ns.Realm(View())
	if not realm then return list, waiting, nil end
	local sort = SORTS[sortIndex].key
	local flips = sort == "flip" and (ns.Flip.All(View(), function() Window.Refresh() end) or {})
	local valueOf = SORTS[sortIndex].value
	-- (Keys first: a scan saved meanwhile may add items, and that would
	-- break going through them over several frames.)
	local ids = {}
	for id in pairs(realm.items) do ids[#ids + 1] = id end
	Pause()
	local kept = {}
	for n, id in ipairs(ids) do
		local rec = realm.items[id]
		if rec then
			local name = ns.Data.Name(id, rec)
			if not name and C_Item and C_Item.RequestLoadItemDataByID then
				pcall(C_Item.RequestLoadItemDataByID, ns.Data.ItemID(id))
			end
			local entry = entries[id]
			if not entry then
				entry = { id = id }
			end
			kept[id] = entry
			if entry.lower == nil or entry.name ~= name then
				entry.name, entry.lower = name or ("item " .. id), name and name:lower()
			end
			entry.rec, entry.fav, entry.alert = rec, IsFavorite(id), ns.Alerts.Hit(realm, id)
			entry.pct, entry.score = nil, nil
			if sort == "rising" or sort == "falling" then entry.pct = ns.Data.Trend(rec) end
			if flips then
				local f = flips[id]
				entry.pct = f and f.gain
			end
			if valueOf then
				local ok, v = ns.SafeCall(valueOf, id, View())
				entry.score = ok and type(v) == "number" and v or nil
			end
			-- Rising/falling/flip/alerts and added sorts only list items with one - except
			-- items at their alert price and favorites, which always show.
			local include
			if sort == "alerts" then
				include = realm.alerts and realm.alerts[id] or entry.fav
			else
				include = (sort ~= "rising" and sort ~= "falling" and sort ~= "flip" and not valueOf)
					or entry.pct or entry.score or entry.fav or entry.alert
			end
			if include then
				if name then list[#list + 1] = entry else waiting[#waiting + 1] = entry end
			end
		end
		if n % 64 == 0 then Pause() end
	end
	entries = kept
	local function Less(a, b)
		if (a.alert ~= nil) ~= (b.alert ~= nil) then return a.alert ~= nil end
		if a.fav ~= b.fav then return a.fav end
		if valueOf then
			if a.score ~= b.score then
				if not a.score or not b.score then return a.score ~= nil end
				return a.score > b.score
			end
		elseif sort == "flip" then
			if a.pct ~= b.pct then
				if not a.pct or not b.pct then return a.pct ~= nil end
				return a.pct > b.pct
			end
		elseif sort == "price" then
			local ma, mb = ns.Data.Market(a.rec) or 0, ns.Data.Market(b.rec) or 0
			if ma ~= mb then return ma > mb end
		elseif sort == "rising" or sort == "falling" then
			if a.pct ~= b.pct then
				if not a.pct or not b.pct then return a.pct ~= nil end
				if sort == "rising" then return a.pct > b.pct end
				return a.pct < b.pct
			end
		end
		return a.name < b.name
	end
	return SortInSteps(list, Less), waiting, Less
end

local function ListShown()
	return frame and frame:IsShown() and tab == 1
end

local Built, Rebuild -- (below)
local builder = CreateFrame("Frame")
builder:Hide()

-- One frame's share of building; true when it's done (or failed).
local function Step()
	deadline = debugprofilestop() + (ListShown() and BUILD_MS or BUILD_MS_CLOSED)
	local ok, list, waiting, less = coroutine.resume(building)
	if not ok then
		building = nil
		builder:Hide()
		ns.ReportError(list)
		return true
	end
	if coroutine.status(building) ~= "dead" then return false end
	building = nil
	builder:Hide()
	all, unnamed, order = list, waiting, less
	searched = nil
	Built()
	if stale then Rebuild() end
	return true
end
builder:SetScript("OnUpdate", Step)

-- Builds the list again, from now on - or once the one being built is
-- done (so changes coming often can't keep it from ever finishing). clear:
-- drop the old one meanwhile (another sort or auction house's).
local listView -- the auction house the list is for
function Rebuild(clear)
	if View() ~= listView then clear = true end
	if building and not clear then
		stale = true
		return
	end
	stale, listView = false, View()
	if clear then all, unnamed, order, searched = nil, nil, nil, nil end
	building = coroutine.create(MakeList)
	builder:Show()
	Step()
end

-- A favorite changed: its entry moves (rather than building it all again).
local function MoveEntry(id)
	if not (all and order) then return false end
	for i, e in ipairs(all) do
		if e.id == id then
			table.remove(all, i)
			e.fav = IsFavorite(id)
			local lo, hi = 1, #all + 1
			while lo < hi do
				local mid = math.floor((lo + hi) / 2)
				if order(all[mid], e) then lo = mid + 1 else hi = mid end
			end
			table.insert(all, lo, e)
			searched = nil
			return true
		end
	end
	return false
end

-- Names that have arrived since: merged into the list in order. Whether any did.
local function NamesArrived()
	if not (all and unnamed and order and #unnamed > 0) then return false end
	local still, named = {}, {}
	for _, e in ipairs(unnamed) do
		local name = ns.Data.Name(e.id, e.rec)
		if name then
			e.name, e.lower = name, name:lower()
			named[#named + 1] = e
		else
			still[#still + 1] = e
		end
	end
	unnamed = still
	if #named == 0 then return false end
	table.sort(named, order)
	local merged, i, j = {}, 1, 1
	while i <= #all or j <= #named do
		if j > #named or (i <= #all and not order(named[j], all[i])) then
			merged[#merged + 1], i = all[i], i + 1
		else
			merged[#merged + 1], j = named[j], j + 1
		end
	end
	all = merged
	searched = nil -- (a newly named one may match the search now)
	return true
end

-- The rows: what matches the search, from the list - or, when the search
-- only got longer, from the rows it had (nothing else can match).
local function BuildResults()
	local query = search and strtrim(search:GetText() or ""):lower() or ""
	local from = all
	if all and searchedIn == all and searched and searched ~= "" and query:sub(1, #searched) == searched then
		from = {}
		for i = 1, #results do from[i] = results[i] end
	end
	searched, searchedIn = query, all
	wipe(results)
	if not all then return end
	if query == "" then
		for i = 1, #all do results[i] = all[i] end
		for _, e in ipairs(unnamed or {}) do results[#results + 1] = e end
		return
	end
	for _, e in ipairs(from) do
		if e.lower and e.lower:find(query, 1, true) then results[#results + 1] = e end
	end
end

local function UpdateRows()
	local maxOffset = math.max(0, #results - ROWS)
	offset = math.max(0, math.min(offset, maxOffset))
	for i = 1, ROWS do
		local row, entry = rows[i], results[offset + i]
		if entry then
			row.entry = entry
			row.icon:SetTexture(ItemIcon(entry.id))
			row.name:SetText(entry.name)
			row.name:SetTextColor(QualityColor(entry.id))
			row.star:SetShown(entry.fav)
			local color = entry.alert and ALERT_COLORS[entry.alert]
			if color then
				row.alertBg:SetColorTexture(color[1], color[2], color[3], 0.14)
				row.alertBar:SetColorTexture(color[1], color[2], color[3], 0.9)
			end
			row.alertBg:SetShown(color ~= nil)
			row.alertBar:SetShown(color ~= nil)
			if color then
				-- At its alert price: the price is what matters, whatever the sort.
				row.value:SetText(("|cff%02x%02x%02x%s|r"):format(color[1] * 255, color[2] * 255, color[3] * 255,
					ns.Money(ns.Data.Market(entry.rec))))
			elseif entry.score then
				row.value:SetText(ns.Money(entry.score))
			elseif entry.pct then
				row.value:SetText(ns.Percent(entry.pct))
			elseif (entry.rec.q or 0) > 0 then
				row.value:SetText(ns.Money(ns.Data.Market(entry.rec)))
			else
				row.value:SetText("|cff999999none listed|r")
			end
			row.selected:SetShown(entry.id == selected)
			row:Show()
		else
			row.entry = nil
			row:Hide()
		end
	end
	local realm = ns.Realm(View())
	local t, synced = ns.LastScan(realm)
	local scanned = t > 0 and (" - " .. (synced and "synced " or "scanned ") .. ns.TimeAgo(t)) or ""
	if #results == 0 then
		local empty = not realm or next(realm.items) == nil
		if not all and building then
			countText:SetText("Loading prices...")
		elseif empty then
			countText:SetText("No prices yet - scan at the auction house.")
		elseif SORTS[sortIndex].key == "flip" then
			countText:SetText(ns.Flip.Working(View()) and "Working out flips..."
				or "No flips yet - it needs scans from a few days.")
		elseif SORTS[sortIndex].key == "alerts" then
			countText:SetText("No alerts - pick an item, then Set alert.")
		elseif SORTS[sortIndex].empty then
			countText:SetText(SORTS[sortIndex].empty .. scanned)
		else
			countText:SetText("No matches." .. scanned)
		end
	elseif #results > ROWS then
		countText:SetText(("%d-%d of %d items%s"):format(offset + 1, math.min(offset + ROWS, #results), #results, scanned))
	else
		countText:SetText(("%d items%s"):format(#results, scanned))
	end
end

---------------------------------------------------------------------------
-- Graph
---------------------------------------------------------------------------
local graph
local lines, dots, bars, gridLabels = {}, {}, {}, {}
local nLines, nDots, nBars = 0, 0, 0
local LISTED_COLOR = { 0.6, 0.65, 0.75 }
local SOLD_COLOR = { 0.4, 0.85, 0.45 }
local LISTED_SHARE = 0.3 -- of the graph's height, for the tallest day's bar

-- A day's listings (or sales): a bar up from the bottom.
local function Bar(x, width, height, color)
	nBars = nBars + 1
	local t = bars[nBars]
	if not t then
		t = graph:CreateTexture(nil, "BORDER")
		bars[nBars] = t
	end
	t:SetColorTexture(color[1], color[2], color[3], 0.35)
	t:ClearAllPoints()
	t:SetPoint("BOTTOMLEFT", graph, "BOTTOMLEFT", x - width / 2, 0)
	t:SetSize(width, math.max(1, height))
	t:Show()
end

local function Line(r, g, b, a, thickness)
	nLines = nLines + 1
	local l = lines[nLines]
	if not l then
		l = graph:CreateLine(nil, "ARTWORK")
		lines[nLines] = l
	end
	l:SetThickness(thickness or 2)
	l:SetColorTexture(r, g, b, a or 1)
	l:Show()
	return l
end

local function Dot(x, y, r, g, b)
	nDots = nDots + 1
	local d = dots[nDots]
	if not d then
		d = graph:CreateTexture(nil, "OVERLAY")
		d:SetSize(5, 5)
		dots[nDots] = d
	end
	d:SetColorTexture(r, g, b, 1)
	d:ClearAllPoints()
	d:SetPoint("CENTER", graph, "BOTTOMLEFT", x, y)
	d:Show()
end

local function ClearGraph()
	for i = 1, #lines do lines[i]:Hide() end
	for i = 1, #dots do dots[i]:Hide() end
	for i = 1, #bars do bars[i]:Hide() end
	nLines, nDots, nBars = 0, 0, 0
	graph.points, graph.trend, graph.hovered = nil, nil, nil
	graph.marker:Hide()
end

local function ShortDate(day)
	return date("%b %d", ns.Data.DayTime(day))
end

local function DrawGraph(rec)
	ClearGraph()
	local history = ns.Data.History(rec)
	if #history == 0 then
		graph.empty:Show()
		for _, l in ipairs(gridLabels) do l:SetText("") end
		return
	end
	graph.empty:Hide()

	local today = ns.Data.Today()
	local first = math.min(history[1][1], today)
	-- The trend covers the days it has prices for, and projects as far ahead.
	local _, projected, slope, now, trendDays = ns.Data.Trend(rec)
	local last = slope and (today + trendDays) or today
	if last == first then first = first - 1 end

	local low, high = math.huge, 0
	for _, h in ipairs(history) do
		local pl, ph = ns.Data.Range(rec, h[1])
		low, high = math.min(low, h[2], pl or h[2]), math.max(high, h[2], ph or h[2])
	end
	if slope then
		local start = now - slope * trendDays
		low = math.min(low, start, projected)
		high = math.max(high, start, projected)
	end
	if high == low then high, low = high * 1.1 + 1, low * 0.9 end
	local pad = (high - low) * 0.08
	high, low = high + pad, math.max(0, low - pad)

	local w, h = graph:GetWidth(), graph:GetHeight()
	local function X(day) return (day - first) / (last - first) * w end
	local function Y(price) return (price - low) / (high - low) * h end

	-- Grid: three lines with prices, dates underneath.
	for i = 0, 2 do
		local price = low + (high - low) * i / 2
		local l = Line(1, 1, 1, 0.08, 1)
		l:SetStartPoint("BOTTOMLEFT", graph, 0, Y(price))
		l:SetEndPoint("BOTTOMLEFT", graph, w, Y(price))
		gridLabels[i + 1]:SetText(ns.Money(price))
		gridLabels[i + 1]:ClearAllPoints()
		gridLabels[i + 1]:SetPoint("BOTTOMRIGHT", graph, "BOTTOMLEFT", -4, Y(price) - 5)
	end
	graph.firstDate:SetText(ShortDate(first))
	graph.lastDate:SetText(slope and ("+%d days"):format(trendDays) or "Today")
	if slope then
		local todayLine = Line(1, 1, 1, 0.2, 1)
		todayLine:SetStartPoint("BOTTOMLEFT", graph, X(today), 0)
		todayLine:SetEndPoint("BOTTOMLEFT", graph, X(today), h)
		graph.todayLabel:ClearAllPoints()
		graph.todayLabel:SetPoint("TOP", graph, "BOTTOMLEFT", X(today), -4)
		graph.todayLabel:Show()
	else
		graph.todayLabel:Hide()
	end

	-- The trend: back over the trend period, and on into the projection.
	if slope then
		local l = Line(TREND_COLOR[1], TREND_COLOR[2], TREND_COLOR[3], 0.7, 2)
		l:SetStartPoint("BOTTOMLEFT", graph, X(today - trendDays), Y(now - slope * trendDays))
		if now + slope * trendDays < 0 then
			-- It reaches nothing before the end: down to 0, then along it.
			local zero = today - now / slope
			l:SetEndPoint("BOTTOMLEFT", graph, X(zero), Y(0))
			local flat = Line(TREND_COLOR[1], TREND_COLOR[2], TREND_COLOR[3], 0.7, 2)
			flat:SetStartPoint("BOTTOMLEFT", graph, X(zero), Y(0))
			flat:SetEndPoint("BOTTOMLEFT", graph, X(today + trendDays), Y(0))
		else
			l:SetEndPoint("BOTTOMLEFT", graph, X(today + trendDays), Y(projected))
		end
		-- For hovering the projection: each day ahead's price on the line.
		graph.trend = {
			today = today, last = today + trendDays, X = X, Y = Y,
			Day = function(x) return first + x / w * (last - first) end,
			Price = function(day) return math.max(0, now + slope * (day - today)) end,
		}
	end

	-- How many were listed each day, and about how many sold (Volume.lua):
	-- bars side by side along the bottom, on one scale, under the prices.
	local house = View()
	local most, sold, cover = 0, {}, {}
	for _, p in ipairs(history) do
		if ns.Volume then sold[p[1]], cover[p[1]] = ns.Volume.Day(rec, house, p[1]) end
		most = math.max(most, ns.Data.Listed(rec, p[1]) or 0, sold[p[1]] or 0)
	end
	if most > 0 then
		local width = math.max(2, math.min(7, w / math.max(1, last - first) * 0.3))
		for _, p in ipairs(history) do
			local listed, s = ns.Data.Listed(rec, p[1]), sold[p[1]]
			if listed then Bar(X(p[1]) - width / 2, width, listed / most * h * LISTED_SHARE, LISTED_COLOR) end
			if s and s > 0 then Bar(X(p[1]) + width / 2, width, s / most * h * LISTED_SHARE, SOLD_COLOR) end
		end
	end

	-- Each day's range, lowest to highest price: a bar behind the line.
	local rangeWidth = math.max(2, math.min(6, w / math.max(1, last - first) * 0.25))
	for _, p in ipairs(history) do
		local pl, ph = ns.Data.Range(rec, p[1])
		if pl and ph and ph > pl then
			local l = Line(PRICE_COLOR[1], PRICE_COLOR[2], PRICE_COLOR[3], 0.35, rangeWidth)
			l:SetStartPoint("BOTTOMLEFT", graph, X(p[1]), Y(pl))
			l:SetEndPoint("BOTTOMLEFT", graph, X(p[1]), Y(ph))
		end
	end

	-- The prices.
	local points = {}
	for i, p in ipairs(history) do
		local x, y = X(p[1]), Y(p[2])
		local pl, ph, ql, qh = ns.Data.Range(rec, p[1])
		points[i] = { x = x, y = y, day = p[1], price = p[2], listed = ns.Data.Listed(rec, p[1]),
			sold = sold[p[1]], cover = cover[p[1]], pl = pl, ph = ph, ql = ql, qh = qh }
		if i > 1 then
			local l = Line(PRICE_COLOR[1], PRICE_COLOR[2], PRICE_COLOR[3], 1, 2)
			l:SetStartPoint("BOTTOMLEFT", graph, points[i - 1].x, points[i - 1].y)
			l:SetEndPoint("BOTTOMLEFT", graph, x, y)
		end
		Dot(x, y, PRICE_COLOR[1], PRICE_COLOR[2], PRICE_COLOR[3])
	end
	graph.points = points
end

-- Hovering the graph shows the nearest day's price; past today, the trend
-- line's projected price for the day under the mouse.
local function GraphHover(self)
	local points = self.points
	if not points then return end
	local cx = GetCursorPosition() / self:GetEffectiveScale()
	local x = cx - self:GetLeft()
	local best
	for _, p in ipairs(points) do
		if not best or math.abs(p.x - x) < math.abs(best.x - x) then best = p end
	end
	local t = self.trend
	if t then
		local day = math.min(t.last, math.floor(t.Day(x) + 0.5))
		if day > t.today and (not best or math.abs(t.X(day) - x) < math.abs(best.x - x)) then
			local key = "projected " .. day
			if key == self.hovered then return end
			self.hovered = key
			local price = t.Price(day)
			self.marker:ClearAllPoints()
			self.marker:SetPoint("CENTER", self, "BOTTOMLEFT", t.X(day), t.Y(price))
			self.marker:Show()
			local ahead = day - t.today
			GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
			GameTooltip:SetText(date("%A, %B %d", ns.Data.DayTime(day)), 1, 1, 1)
			GameTooltip:AddLine(("Projected: %s"):format(ns.Money(price)), TREND_COLOR[1], TREND_COLOR[2], TREND_COLOR[3])
			GameTooltip:AddLine(ahead == 1 and "Tomorrow" or ("In %d days"):format(ahead), 0.6, 0.6, 0.6)
			GameTooltip:Show()
			return
		end
	end
	if best and best ~= self.hovered then
		self.hovered = best
		self.marker:ClearAllPoints()
		self.marker:SetPoint("CENTER", self, "BOTTOMLEFT", best.x, best.y)
		self.marker:Show()
		GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
		GameTooltip:SetText(date("%A, %B %d", ns.Data.DayTime(best.day)), 1, 1, 1)
		GameTooltip:AddLine(ns.Money(best.price), 1, 1, 1)
		if best.pl and best.ph and best.ph > best.pl then
			GameTooltip:AddLine(("Range: %s - %s"):format(ns.Money(best.pl), ns.Money(best.ph)),
				PRICE_COLOR[1], PRICE_COLOR[2], PRICE_COLOR[3])
		end
		if best.listed then
			local range = best.ql and best.qh and best.qh > best.ql and ("  |cff999999(%d - %d)|r"):format(best.ql, best.qh) or ""
			GameTooltip:AddLine(("%d listed"):format(best.listed) .. range, LISTED_COLOR[1], LISTED_COLOR[2], LISTED_COLOR[3])
		end
		if best.sold then
			GameTooltip:AddLine(("~%d sold  |cff999999(estimate from %d min of scans)|r"):format(best.sold, best.cover),
				SOLD_COLOR[1], SOLD_COLOR[2], SOLD_COLOR[3])
		end
		GameTooltip:Show()
	end
end

---------------------------------------------------------------------------
-- Listings: a panel beside the window with every auction from the latest
-- scan, opened with "See all listings".
---------------------------------------------------------------------------
local LIST_ROWS, LIST_ROW_H = 19, 18
local listPanel, listRows, listOffset, listData = nil, {}, 0, {}

local function ListingTooltip(row)
	local l = row.listing
	if not l then return end
	GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
	if l.items then
		GameTooltip:SetText(("%d at %s each%s"):format(l.items, ns.Money(l.unit), l.bidOnly and " (bid only)" or ""), 1, 1, 1)
		GameTooltip:AddDoubleLine("Total", ns.Money(l.items * l.unit), 1, 0.82, 0, 1, 1, 1)
		GameTooltip:AddLine(l.count == 1 and "1 auction" or ("%d auctions"):format(l.count), 0.7, 0.7, 0.7)
		GameTooltip:Show()
		return
	end
	if l.buyout > 0 then
		GameTooltip:SetText(("%d x %d"):format(l.count, l.stack), 1, 1, 1)
		GameTooltip:AddDoubleLine("Buyout per item", ns.Money(l.unit), 1, 0.82, 0, 1, 1, 1)
		GameTooltip:AddDoubleLine("Buyout per stack", ns.Money(l.buyout), 1, 0.82, 0, 1, 1, 1)
	else
		GameTooltip:SetText(("%d x %d (bid only)"):format(l.count, l.stack), 1, 1, 1)
		GameTooltip:AddDoubleLine("Bid per item", ns.Money(l.unit), 1, 0.82, 0, 1, 1, 1)
		GameTooltip:AddDoubleLine("Bid per stack", ns.Money(l.bid), 1, 0.82, 0, 1, 1, 1)
	end
	if l.count > 1 then
		GameTooltip:AddLine(("%d auctions just like this one"):format(l.count), 0.7, 0.7, 0.7)
	end
	GameTooltip:Show()
end

local function UpdateListRows()
	local maxOffset = math.max(0, #listData - LIST_ROWS)
	listOffset = math.max(0, math.min(listOffset, maxOffset))
	for i = 1, LIST_ROWS do
		local row, l = listRows[i], listData[listOffset + i]
		row.listing = l
		if l then
			if l.buyout > 0 then
				row.price:SetText(ns.Money(l.unit))
			else
				row.price:SetText("|cff999999bid|r " .. ns.Money(l.unit))
			end
			if l.items then
				row.stack:SetText(tostring(l.items))
			else
				row.stack:SetText(l.count > 1 and ("%d |cff999999x%d|r"):format(l.stack, l.count) or tostring(l.stack))
			end
			row:Show()
		else
			row:Hide()
		end
	end
end

-- Stackable items (cloth, herbs...) are sold by the each like commodities:
-- the stacks they were listed in don't matter.
local function Stackable(key, list)
	local id = ns.Data.ItemID(key)
	local max = C_Item and C_Item.GetItemMaxStackSizeByID and C_Item.GetItemMaxStackSizeByID(id)
	if not max and GetItemInfo then max = select(8, GetItemInfo(id)) end
	if max then return max > 1 end
	for _, l in ipairs(list) do
		if l.stack > 1 then return true end
	end
	return false
end

-- One row per price: how many there are in all, from how many auctions.
local function ByPrice(list)
	local out, last = {}, nil
	for _, l in ipairs(list) do
		local bidOnly = l.buyout <= 0
		local unit = math.floor(l.unit + 0.5)
		if last and last.unit == unit and last.bidOnly == bidOnly then
			last.count, last.items = last.count + l.count, last.items + l.count * l.stack
		else
			last = { unit = unit, bidOnly = bidOnly, buyout = l.buyout, bid = l.bid, count = l.count,
				items = l.count * l.stack, stack = l.stack }
			out[#out + 1] = last
		end
	end
	return out
end

local function UpdateListPanel()
	if not (listPanel and listPanel:IsShown()) then return end
	local rec = selected and ns.Data.Get(selected, View())
	listData = ns.Data.Listings(rec)
	local byPrice = selected and Stackable(selected, listData)
	if byPrice then listData = ByPrice(listData) end
	listPanel.stackHeader:SetText(byPrice and "Quantity" or "Stack")
	listOffset = 0
	listPanel.title:SetText(rec and (ns.Data.Name(selected, rec) or ("item " .. selected)) or "Listings")
	if #listData == 0 then
		listPanel.footer:SetText(rec and "None listed in the latest scan." or "")
	else
		local auctions, items = 0, 0
		for _, l in ipairs(listData) do
			auctions, items = auctions + l.count, items + (l.items or l.count * l.stack)
		end
		listPanel.footer:SetText(("%d auctions, %d items - scanned %s"):format(auctions, items, ns.TimeAgo(rec.s)))
	end
	UpdateListRows()
end

local function BuildListPanel()
	local ok, p = pcall(CreateFrame, "Frame", "FireAuctionListings", frame, "BasicFrameTemplateWithInset")
	if not ok then
		p = CreateFrame("Frame", "FireAuctionListings", frame, "BackdropTemplate")
		p:SetBackdrop({
			bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
			edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
			tile = true, tileSize = 32, edgeSize = 32,
			insets = { left = 11, right = 12, top = 12, bottom = 11 },
		})
		local close = CreateFrame("Button", nil, p, "UIPanelCloseButton")
		close:SetPoint("TOPRIGHT", -4, -4)
	end
	p:SetSize(230, HEIGHT)
	p:SetPoint("TOPLEFT", frame, "TOPRIGHT", -2, 0)
	p:EnableMouse(true)
	p:Hide()

	local title = type(p.TitleText) == "table" and p.TitleText or nil
	if not title then
		title = p:CreateFontString(nil, "OVERLAY", "GameFontNormal")
		title:SetPoint("TOP", 0, -6)
	end
	title:SetWidth(170)
	title:SetWordWrap(false)
	p.title = title

	local function Header(text, x, width, justify)
		local h = p:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
		h:SetPoint("TOPLEFT", x, -34)
		h:SetWidth(width)
		h:SetJustifyH(justify)
		h:SetText(text)
		return h
	end
	Header("Price each", 14, 120, "RIGHT")
	p.stackHeader = Header("Stack", 144, 66, "RIGHT")

	local area = CreateFrame("Frame", nil, p)
	area:SetPoint("TOPLEFT", 10, -50)
	area:SetSize(210, LIST_ROWS * LIST_ROW_H)
	area:EnableMouseWheel(true)
	area:SetScript("OnMouseWheel", function(_, delta)
		listOffset = listOffset - delta * 3
		UpdateListRows()
	end)
	for i = 1, LIST_ROWS do
		local row = CreateFrame("Frame", nil, area)
		row:SetSize(210, LIST_ROW_H)
		row:SetPoint("TOPLEFT", 0, -(i - 1) * LIST_ROW_H)
		row:EnableMouse(true)
		if i % 2 == 0 then
			local stripe = row:CreateTexture(nil, "BACKGROUND")
			stripe:SetAllPoints()
			stripe:SetColorTexture(1, 1, 1, 0.04)
		end
		local hl = row:CreateTexture(nil, "HIGHLIGHT")
		hl:SetAllPoints()
		hl:SetColorTexture(1, 0.82, 0, 0.12)
		row.price = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
		row.price:SetPoint("LEFT", 4, 0)
		row.price:SetWidth(120)
		row.price:SetJustifyH("RIGHT")
		row.stack = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
		row.stack:SetPoint("LEFT", 134, 0)
		row.stack:SetWidth(66)
		row.stack:SetJustifyH("RIGHT")
		row:SetScript("OnEnter", ListingTooltip)
		row:SetScript("OnLeave", function() GameTooltip:Hide() end)
		listRows[i] = row
	end
	p.footer = p:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
	p.footer:SetPoint("BOTTOMLEFT", 14, 14)
	p.footer:SetPoint("BOTTOMRIGHT", -14, 14)
	p.footer:SetJustifyH("LEFT")

	p:SetScript("OnShow", function()
		ns.SafeCall(UpdateListPanel)
		if detail.more then detail.more:Update() end
	end)
	p:SetScript("OnHide", function()
		if detail.more then detail.more:Update() end
	end)
	listPanel = p
end

local function ToggleListPanel()
	if not listPanel then BuildListPanel() end
	listPanel:SetShown(not listPanel:IsShown())
end

---------------------------------------------------------------------------
-- Details of the selected item
---------------------------------------------------------------------------
local function UpdateDetail()
	local rec = selected and ns.Data.Get(selected, View())
	detail.star:Update()
	if not rec then
		detail.icon:Hide()
		detail.name:SetText("")
		detail.text:SetText(next(results) and "Pick an item on the left." or "")
		graph:Hide()
		detail.more:Hide()
		detail.alert:Hide()
		ns.Alerts.CloseEditor()
		return
	end
	detail.icon:SetTexture(ItemIcon(selected))
	detail.icon:Show()
	detail.name:SetText(ns.Data.Name(selected, rec) or ("item " .. selected))
	detail.name:SetTextColor(QualityColor(selected))

	local info = {}
	-- Prices saved before market prices only have the lowest buyout.
	local market = ns.Data.Market(rec)
	local label = rec.m and "Market" or "Lowest buyout"
	if (rec.q or 0) > 0 then
		if rec.m and rec.m ~= rec.p then
			info[#info + 1] = ("Market: %s   Lowest: %s  |cff999999(%d listed)|r"):format(ns.Money(market),
				ns.Money(rec.p), rec.q)
		else
			info[#info + 1] = ("%s: %s  |cff999999(%d listed)|r"):format(label, ns.Money(market), rec.q)
		end
	else
		info[#info + 1] = ("%s: |cff999999none listed (was|r %s|cff999999)|r"):format(label, ns.Money(market))
	end
	local seen = ns.Data.LastSeen(rec)
	if seen then info[#info + 1] = "|cff999999Seen " .. ns.TimeAgo(seen) .. "|r" end
	local alert = ns.Alerts.Text(ns.Alerts.Get(selected, View()))
	if alert then info[#info + 1] = "|cffffd200Alert:|r " .. alert end
	local pct, projected, _, _, days = ns.Data.Trend(rec)
	if pct then
		local span = days == 1 and "day" or (days .. " days")
		info[#info + 1] = ("Last %s: %s   Projected in %s: %s"):format(span, ns.Percent(pct), span, ns.Money(projected))
	else
		info[#info + 1] = "|cff999999No trend yet - it needs prices from at least two days.|r"
	end
	local flip = ns.Flip.Get(selected, View())
	if flip then
		info[#info + 1] = ("Flip: buy at %s, list at %s  |cff999999(sold %d of %d days)|r"):format(
			ns.Money(flip.buy), ns.Money(flip.list), flip.sold, flip.days)
	end
	for _, s in ipairs(SORTS) do
		if s.detail then
			local ok, line = ns.SafeCall(s.detail, selected, View())
			if ok and type(line) == "string" then info[#info + 1] = line end
		end
	end
	local low, high
	for _, price in pairs(rec.d) do
		low, high = math.min(low or price, price), math.max(high or price, price)
	end
	if low then
		info[#info + 1] = ("Lowest / highest day: %s / %s"):format(ns.Money(low), ns.Money(high))
	end
	-- About how fast it sells (Volume.lua), and how long what's listed would last at that.
	local perDay, days
	if ns.Volume then perDay, days = ns.Volume.PerDay(rec, View()) end
	if perDay then
		local text = ("Sells ~%d/day"):format(math.floor(perDay + 0.5))
		if (rec.q or 0) > 0 and perDay > 0 then
			local supply = math.floor(rec.q / perDay + 0.5)
			text = text .. (supply < 1 and "   <1 day of supply" or ("   %d day%s of supply"):format(supply, supply == 1 and "" or "s"))
		end
		info[#info + 1] = text .. ("  |cff999999(estimate, %d day%s)|r"):format(days, days == 1 and "" or "s")
	end
	detail.text:SetText(table.concat(info, "\n"))
	detail.more:Show()
	detail.more:Update()
	detail.alert:SetText(alert and "Edit alert" or "Set alert")
	detail.alert:Show()
	ns.SafeCall(UpdateListPanel)
	graph:Show()
	DrawGraph(rec)
end

function Window.Select(itemID)
	if itemID ~= selected then ns.Alerts.CloseEditor() end
	selected = itemID
	UpdateRows()
	UpdateDetail()
end

function Window.ToggleFavorite(itemID)
	if not itemID then return end
	ns.db.favorites[itemID] = not IsFavorite(itemID) or nil
	if not MoveEntry(itemID) then Rebuild() end
	ns.SafeCall(BuildResults)
	UpdateRows()
	if detail.star then detail.star:Update() end
end

---------------------------------------------------------------------------
-- Building the window
---------------------------------------------------------------------------
local function SavePoint()
	local point, _, rel, x, y = frame:GetPoint()
	ns.db.windowPoint = { point, rel, x, y }
end

local function Build()
	local ok, f = pcall(CreateFrame, "Frame", "FireAuctionFrame", UIParent, "BasicFrameTemplateWithInset")
	if not ok then
		f = CreateFrame("Frame", "FireAuctionFrame", UIParent, "BackdropTemplate")
		f:SetBackdrop({
			bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
			edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
			tile = true, tileSize = 32, edgeSize = 32,
			insets = { left = 11, right = 12, top = 12, bottom = 11 },
		})
		local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
		close:SetPoint("TOPRIGHT", -4, -4)
	end
	frame = f
	f:SetSize(WIDTH, HEIGHT)
	f:SetFrameStrata("HIGH")
	f:SetToplevel(true)
	f:SetClampedToScreen(true)
	f:SetMovable(true)
	f:EnableMouse(true)
	f:RegisterForDrag("LeftButton")
	f:SetScript("OnDragStart", f.StartMoving)
	f:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		SavePoint()
	end)
	local p = ns.db.windowPoint or { "CENTER", "CENTER", 0, 40 }
	f:SetPoint(p[1], UIParent, p[2], p[3], p[4])
	f:Hide()
	table.insert(UISpecialFrames, "FireAuctionFrame")

	local title = type(f.TitleText) == "table" and f.TitleText or nil
	if not title then
		title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
		title:SetPoint("TOP", 0, -6)
	end
	titleText = title

	-- The Prices tab's contents (the Profit tab's are Profit.lua's).
	prices = CreateFrame("Frame", nil, f)
	prices:SetAllPoints()

	-- Switch between your faction's auction house and the neutral one.
	houseButton = CreateFrame("Button", nil, prices, "UIPanelButtonTemplate")
	houseButton:SetSize(150, 22)
	houseButton:SetPoint("BOTTOMLEFT", 14, 12)
	houseButton:SetScript("OnClick", function(self)
		view = View() == "neutral" and "faction" or "neutral"
		Window.Refresh()
		if GameTooltip:IsOwned(self) then self:GetScript("OnEnter")(self) end
	end)
	ns.ClickSound(houseButton)
	houseButton:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:SetText("Auction house", 1, 1, 1)
		GameTooltip:AddLine(("Showing prices from the %s auction house. Click for the %s one."):format(
			View() == "neutral" and "neutral" or ns.HouseName("faction"),
			View() == "neutral" and ns.HouseName("faction") or "neutral (Booty Bay, Gadgetzan, Everlook)"),
			nil, nil, nil, true)
		GameTooltip:AddLine("Each auction house has its own prices; scans are saved to the one you're at.",
			0.6, 0.6, 0.6, true)
		GameTooltip:Show()
	end)
	houseButton:SetScript("OnLeave", function() GameTooltip:Hide() end)

	-- Search and sort
	local okSearch, box = pcall(CreateFrame, "EditBox", nil, prices, "SearchBoxTemplate")
	if not okSearch then box = CreateFrame("EditBox", nil, prices, "InputBoxTemplate") end
	box:SetSize(LIST_W - 96, 20)
	box:SetPoint("TOPLEFT", 18, -32)
	box:SetAutoFocus(false)
	-- (Once typing pauses, not on every letter.)
	local typed = 0
	box:HookScript("OnTextChanged", function()
		typed = typed + 1
		local mine = typed
		C_Timer.After(SEARCH_DELAY, function()
			if mine ~= typed then return end
			offset = 0
			ns.SafeCall(BuildResults)
			UpdateRows()
		end)
	end)
	box:HookScript("OnEnterPressed", function(self)
		self:ClearFocus()
		if results[1] then Window.Select(results[1].id) end
	end)
	box:HookScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:SetText("Search", 1, 1, 1)
		GameTooltip:AddLine("Type part of a name, or shift-click an item while typing here.", nil, nil, nil, true)
		GameTooltip:Show()
	end)
	box:HookScript("OnLeave", function() GameTooltip:Hide() end)
	search = box

	local function SetSort(i)
		sortIndex = i
		offset = 0
		Rebuild(true)
		ns.SafeCall(BuildResults)
		UpdateRows()
	end
	-- A dropdown of the sorts (a button that steps through them on clients
	-- without the dropdown template).
	local okDropdown, dd = pcall(CreateFrame, "DropdownButton", nil, prices, "WowStyle1DropdownTemplate")
	if okDropdown and dd and dd.SetupMenu then
		sortButton = dd
		dd:SetWidth(86)
		dd:SetupMenu(function(_, root)
			for i, s in ipairs(SORTS) do
				root:CreateRadio(s.label, function() return sortIndex == i end, function() SetSort(i) end)
			end
		end)
	else
		sortButton = CreateFrame("Button", nil, prices, "UIPanelButtonTemplate")
		sortButton:SetSize(86, 22)
		sortButton:SetText(SORTS[sortIndex].label)
		sortButton:SetScript("OnClick", function(self)
			SetSort(sortIndex % #SORTS + 1)
			self:SetText(SORTS[sortIndex].label)
		end)
		ns.ClickSound(sortButton)
	end
	sortButton:SetPoint("LEFT", box, "RIGHT", 6, 0)
	sortButton:HookScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:SetText("Sort by", 1, 1, 1)
		GameTooltip:AddLine("Name, price, the biggest price rises / falls over the trend period, flips (items that dip and come back up within a day), or items with an alert.", nil, nil, nil, true)
		for _, s in ipairs(SORTS) do
			if s.help then GameTooltip:AddLine(s.label .. ": " .. s.help, nil, nil, nil, true) end
		end
		GameTooltip:Show()
	end)
	sortButton:HookScript("OnLeave", function() GameTooltip:Hide() end)

	-- Result rows
	local list = CreateFrame("Frame", nil, prices)
	list:SetPoint("TOPLEFT", 12, -58)
	list:SetSize(LIST_W, ROWS * ROW_H)
	list:EnableMouseWheel(true)
	list:SetScript("OnMouseWheel", function(_, delta)
		offset = offset - delta * 3
		UpdateRows()
	end)
	for i = 1, ROWS do
		local row = CreateFrame("Button", nil, list)
		row:SetSize(LIST_W, ROW_H)
		row:SetPoint("TOPLEFT", 0, -(i - 1) * ROW_H)
		row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
		row.selected = row:CreateTexture(nil, "BACKGROUND")
		row.selected:SetAllPoints()
		row.selected:SetColorTexture(1, 0.82, 0, 0.18)
		-- At its alert price: a tint and a bar down the left edge.
		row.alertBg = row:CreateTexture(nil, "BACKGROUND", nil, -1)
		row.alertBg:SetAllPoints()
		row.alertBg:Hide()
		row.alertBar = row:CreateTexture(nil, "ARTWORK")
		row.alertBar:SetWidth(2)
		row.alertBar:SetPoint("TOPLEFT")
		row.alertBar:SetPoint("BOTTOMLEFT")
		row.alertBar:Hide()
		row.icon = row:CreateTexture(nil, "ARTWORK")
		row.icon:SetSize(ROW_H - 4, ROW_H - 4)
		row.icon:SetPoint("LEFT", 4, 0)
		row.value = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
		row.value:SetPoint("RIGHT", -4, 0)
		row.value:SetJustifyH("RIGHT")
		row.name = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
		row.name:SetPoint("LEFT", row.icon, "RIGHT", 4, 0)
		row.name:SetPoint("RIGHT", row.value, "LEFT", -4, 0)
		row.name:SetJustifyH("LEFT")
		row.name:SetWordWrap(false)
		-- A small star on the icon's corner for favorites.
		row.star = row:CreateTexture(nil, "OVERLAY")
		row.star:SetSize(12, 12)
		row.star:SetPoint("CENTER", row.icon, "TOPLEFT", 1, -1)
		SetStar(row.star, true)
		row.star:Hide()
		row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
		row:SetScript("OnClick", function(self, button)
			if not self.entry then return end
			if button == "RightButton" then
				Window.ToggleFavorite(self.entry.id)
			else
				Window.Select(self.entry.id)
			end
		end)
		row:SetScript("OnEnter", function(self)
			if not self.entry then return end
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			ns.Data.SetTooltip(GameTooltip, self.entry.id, self.entry.rec)
			if self.entry.alert then
				local a = ns.Alerts.Get(self.entry.id, View())
				local limit = self.entry.alert == "below" and a and a.below or a and a.above
				local color = ALERT_COLORS[self.entry.alert]
				GameTooltip:AddLine(("%s your alert: %s"):format(
					self.entry.alert == "below" and "At or below" or "At or above", ns.Money(limit)),
					color[1], color[2], color[3])
			end
			GameTooltip:AddLine(IsFavorite(self.entry.id) and "Right-click to unfavorite" or "Right-click to favorite (pin to the top)",
				0.6, 0.6, 0.6)
			GameTooltip:Show()
		end)
		row:SetScript("OnLeave", function() GameTooltip:Hide() end)
		rows[i] = row
	end
	countText = prices:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
	countText:SetPoint("TOPLEFT", list, "BOTTOMLEFT", 4, -6)

	local divider = prices:CreateTexture(nil, "ARTWORK")
	divider:SetColorTexture(1, 1, 1, 0.12)
	divider:SetWidth(1)
	divider:SetPoint("TOPLEFT", list, "TOPRIGHT", 8, 24)
	divider:SetPoint("BOTTOM", f, "BOTTOM", 0, 12)

	-- Details
	local right = CreateFrame("Frame", nil, prices)
	right:SetPoint("TOPLEFT", list, "TOPRIGHT", 18, 24)
	right:SetPoint("BOTTOMRIGHT", -14, 12)
	detail.icon = right:CreateTexture(nil, "ARTWORK")
	detail.icon:SetSize(32, 32)
	detail.icon:SetPoint("TOPLEFT", 0, 0)
	-- Favorite star, top right of the details.
	local star = CreateFrame("Button", nil, right)
	star:SetSize(22, 22)
	star:SetPoint("RIGHT", right, "TOPRIGHT", -2, -16)
	star.tex = star:CreateTexture(nil, "ARTWORK")
	star.tex:SetAllPoints()
	local starHighlight = star:CreateTexture(nil, "HIGHLIGHT")
	starHighlight:SetAllPoints()
	SetStar(starHighlight, true)
	starHighlight:SetAlpha(0.35)
	function star:Update()
		self:SetShown(selected ~= nil and ns.Data.Get(selected, View()) ~= nil)
		SetStar(self.tex, selected and IsFavorite(selected))
	end
	star:SetScript("OnClick", function(self)
		Window.ToggleFavorite(selected)
		if GameTooltip:IsOwned(self) then self:GetScript("OnEnter")(self) end
	end)
	ns.ClickSound(star)
	star:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_LEFT")
		if selected and IsFavorite(selected) then
			GameTooltip:SetText("Favorite", 1, 1, 1)
			GameTooltip:AddLine("Pinned to the top of the list. Click to unpin.", nil, nil, nil, true)
		else
			GameTooltip:SetText("Favorite", 1, 1, 1)
			GameTooltip:AddLine("Pin to the top of the list.",
				nil, nil, nil, true)
		end
		GameTooltip:Show()
	end)
	star:SetScript("OnLeave", function() GameTooltip:Hide() end)
	detail.star = star

	detail.name = right:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
	detail.name:SetPoint("LEFT", detail.icon, "RIGHT", 8, 0)
	detail.name:SetPoint("RIGHT", star, "LEFT", -6, 0)
	detail.name:SetJustifyH("LEFT")
	detail.name:SetWordWrap(false)
	detail.text = right:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	detail.text:SetPoint("TOPLEFT", detail.icon, "BOTTOMLEFT", 0, -10)
	detail.text:SetPoint("RIGHT", 0, 0)
	detail.text:SetJustifyH("LEFT")
	detail.text:SetSpacing(4)

	-- Hovering the item's icon shows its tooltip; shift-click links it.
	local titleHover = CreateFrame("Button", nil, right)
	titleHover:SetAllPoints(detail.icon)
	titleHover:SetScript("OnEnter", function(self)
		if not selected then return end
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		ns.Data.SetTooltip(GameTooltip, selected, ns.Data.Get(selected, View()))
		GameTooltip:Show()
	end)
	titleHover:SetScript("OnLeave", function() GameTooltip:Hide() end)
	titleHover:SetScript("OnClick", function()
		if not (selected and IsModifiedClick and IsModifiedClick()) then return end
		local link = ns.Data.Link(selected, ns.Data.Get(selected, View()))
		if link and HandleModifiedItemClick then HandleModifiedItemClick(link) end
	end)

	-- "See all listings": opens the listings panel beside the window.
	local more = CreateFrame("Button", nil, right, "UIPanelButtonTemplate")
	more:SetSize(170, 22)
	more:SetPoint("TOPLEFT", detail.text, "BOTTOMLEFT", 0, -10)
	more:SetScript("OnClick", function() ns.SafeCall(ToggleListPanel) end)
	ns.ClickSound(more)
	function more:Update()
		local rec = selected and ns.Data.Get(selected, View())
		local n = 0
		for _, l in ipairs(ns.Data.Listings(rec)) do n = n + l.count end
		if listPanel and listPanel:IsShown() then
			self:SetText("Hide listings")
			self:Enable()
		elseif n > 0 then
			self:SetText(("See all %d listing%s"):format(n, n == 1 and "" or "s"))
			self:Enable()
		else
			self:SetText("No listings")
			self:Disable()
		end
	end
	detail.more = more

	-- "Set alert": tells you when the market price goes past what you set (Alerts.lua).
	local alertButton = CreateFrame("Button", nil, right, "UIPanelButtonTemplate")
	alertButton:SetSize(100, 22)
	alertButton:SetPoint("LEFT", more, "RIGHT", 6, 0)
	alertButton:SetScript("OnClick", function(self)
		if selected then ns.Alerts.Edit(selected, View(), self) end
	end)
	ns.ClickSound(alertButton)
	alertButton:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:SetText("Price alert", 1, 1, 1)
		GameTooltip:AddLine("Tells you when a scan or a guild sync has this item's market price at or below / at or above your price.", nil, nil, nil, true)
		GameTooltip:Show()
	end)
	alertButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
	detail.alert = alertButton

	-- Graph (room on the left for price labels, below for dates)
	graph = CreateFrame("Frame", nil, right)
	graph:SetPoint("BOTTOMLEFT", 64, 20)
	graph:SetPoint("BOTTOMRIGHT", -4, 20)
	graph:SetHeight(GRAPH_H)
	local bg = graph:CreateTexture(nil, "BACKGROUND")
	bg:SetAllPoints()
	bg:SetColorTexture(0, 0, 0, 0.35)
	for i = 1, 3 do
		gridLabels[i] = graph:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	end
	graph.firstDate = graph:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
	graph.firstDate:SetPoint("TOPLEFT", graph, "BOTTOMLEFT", 0, -4)
	graph.lastDate = graph:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
	graph.lastDate:SetPoint("TOPRIGHT", graph, "BOTTOMRIGHT", 0, -4)
	graph.todayLabel = graph:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
	graph.todayLabel:SetText("Today")
	graph.empty = graph:CreateFontString(nil, "ARTWORK", "GameFontDisable")
	graph.empty:SetPoint("CENTER")
	graph.empty:SetText("No history yet.")
	graph.marker = graph:CreateTexture(nil, "OVERLAY", nil, 7)
	graph.marker:SetSize(9, 9)
	graph.marker:SetColorTexture(1, 1, 1, 1)
	graph.marker:Hide()
	graph:EnableMouse(true)
	graph:SetScript("OnEnter", function(self) self:SetScript("OnUpdate", GraphHover) end)
	graph:SetScript("OnLeave", function(self)
		self:SetScript("OnUpdate", nil)
		self.hovered = nil
		self.marker:Hide()
		GameTooltip:Hide()
	end)
	if not graph.CreateLine then
		-- Very old clients: no lines, just the dots.
		function graph.CreateLine()
			local t = graph:CreateTexture(nil, "ARTWORK")
			t.SetThickness, t.SetStartPoint, t.SetEndPoint = function() end, function() end, function() end
			t:Hide()
			return t
		end
	end

	-- Redraw when the window is resized by the scale or first shown.
	graph:SetScript("OnSizeChanged", function()
		if graph:IsVisible() then ns.SafeCall(UpdateDetail) end
	end)
	f:SetScript("OnShow", function()
		UpdateHouse()
		if stale or not (all or building) or View() ~= listView then Rebuild() end
		ns.SafeCall(BuildResults)
		UpdateRows()
		ns.SafeCall(UpdateDetail)
	end)
	prices:HookScript("OnHide", function() ns.Alerts.CloseEditor() end) -- (also when the window closes)

	-- Tabs along the bottom: Prices, Profit.
	profit = ns.Profit.Build(f)
	local names = { "Prices", "Profit" }
	local tabs = {}
	for i, label in ipairs(names) do
		local ok, t = pcall(CreateFrame, "Button", "FireAuctionFrameTab" .. i, f, "PanelTabButtonTemplate")
		if not ok then
			-- Without the game's tabs: plain buttons, the selected one lit.
			t = CreateFrame("Button", "FireAuctionFrameTab" .. i, f, "UIPanelButtonTemplate")
			t:SetSize(90, 22)
		end
		t:SetID(i)
		t:SetText(label)
		t:SetScript("OnClick", function(self)
			Window.SetTab(self:GetID())
			if PlaySound and SOUNDKIT then PlaySound(SOUNDKIT.IG_CHARACTER_INFO_TAB) end
		end)
		tabs[i] = t
	end
	tabs[1]:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 11, 2)
	if PanelTemplates_SetNumTabs and tabs[1].Left then
		PanelTemplates_SetNumTabs(f, #tabs)
	else
		tabs[2]:SetPoint("LEFT", tabs[1], "RIGHT", 4, 0)
	end
	f.fireTabs = tabs
	Window.SetTab(tab)
end

-- Show the Prices (1) or Profit (2) tab.
function Window.SetTab(i)
	if not frame then return end
	tab = i
	prices:SetShown(i == 1)
	profit:SetShown(i == 2)
	if i ~= 1 and listPanel then listPanel:Hide() end
	if i == 1 then
		if stale and not building then Rebuild() end
		ns.SafeCall(BuildResults)
		UpdateRows()
	end
	local tabs = frame.fireTabs
	if PanelTemplates_SetTab and tabs[1].Left then
		PanelTemplates_SetTab(frame, i)
	else
		for n, t in ipairs(tabs) do
			if n == i then t:LockHighlight() else t:UnlockHighlight() end
		end
	end
	UpdateHouse()
end

function UpdateHouse() -- (declared at the top)
	if tab == 2 then
		titleText:SetText("FireAuction - Profit")
		return
	end
	local name = ns.HouseName(View())
	titleText:SetText("FireAuction - " .. name .. " Prices")
	houseButton:SetText("Show " .. ns.HouseName(View() == "neutral" and "faction" or "neutral") .. " prices")
end

function Window.Refresh()
	if ListShown() then
		UpdateHouse()
		Rebuild()
		ns.SafeCall(BuildResults)
		UpdateRows()
		ns.SafeCall(UpdateDetail)
	elseif all or building then
		Rebuild() -- (kept up to date while closed, so it opens at once)
	else
		stale = true
	end
end

-- A new list is done: onto the rows, if they show.
function Built()
	if not ListShown() then return end
	ns.SafeCall(BuildResults)
	UpdateRows()
end

-- Built a while after logging in, so the first opening is quick too.
ns.On("PLAYER_LOGIN", function()
	C_Timer.After(10, function()
		if not (all or building) then ns.SafeCall(Rebuild) end
	end)
end)

-- Opening or leaving an auction house: show that one's prices again.
function Window.HouseChanged()
	view = nil
	Window.Refresh()
end

-- toAlerts: opening, show the prices at their alert price (the minimap button's
-- count) - the other auction house's, if only it has any.
function Window.Toggle(toAlerts)
	if not frame then Build() end
	if frame:IsShown() or not toAlerts then
		frame:SetShown(not frame:IsShown())
		return
	end
	local other = View() == "neutral" and "faction" or "neutral"
	if ns.Alerts.Count(View()) == 0 and ns.Alerts.Count(other) > 0 then view = other end
	offset = 0
	frame:Show()
	Window.SetTab(1)
	Window.Refresh()
end

function Window.Show(itemID)
	if not frame then Build() end
	frame:Show()
	if itemID then
		Window.SetTab(1)
		Window.Select(itemID)
	end
end

-- The Profit tab (/fah profit).
function Window.ShowProfit()
	if not frame then Build() end
	frame:Show()
	Window.SetTab(2)
end

-- /fah <name or item link>: search, and pick the item if there's one match.
function Window.Search(text, itemID)
	Window.Show()
	Window.SetTab(1)
	search:SetText(text or "")
	ns.SafeCall(BuildResults)
	UpdateRows()
	if itemID and ns.Data.Get(itemID, View()) then
		Window.Select(itemID)
	elseif #results == 1 then
		Window.Select(results[1].id)
	end
end

-- Shift-clicking an item while typing in the search box searches for it.
-- Forever sends item shift-clicks through ChatFrameUtil.InsertLink (older
-- clients through ChatEdit_InsertLink); all of them pass HandleModifiedItemClick.
-- Hook every one that exists - one click may reach several, so it's handled once.
local lastLink, lastTime
local function OnLinkClicked(link)
	if not (search and search:HasFocus() and type(link) == "string") then return end
	local id = ns.Data.KeyFromLink(link)
	if not id then return end
	local now = GetTime()
	if link == lastLink and now == lastTime then return end
	lastLink, lastTime = link, now
	local name = link:match("%[(.-)%]")
	if name then search:SetText(name) end
	Window.Select(id)
end

ns.On("PLAYER_LOGIN", function()
	if ChatFrameUtil and type(ChatFrameUtil.InsertLink) == "function" then
		hooksecurefunc(ChatFrameUtil, "InsertLink", function(link) ns.SafeCall(OnLinkClicked, link) end)
	end
	if type(ChatEdit_InsertLink) == "function" then
		hooksecurefunc("ChatEdit_InsertLink", function(link) ns.SafeCall(OnLinkClicked, link) end)
	end
	if type(HandleModifiedItemClick) == "function" then
		hooksecurefunc("HandleModifiedItemClick", function(link)
			if IsModifiedClick("CHATLINK") then ns.SafeCall(OnLinkClicked, link) end
		end)
	end
end)

-- Item names (and icons) arrive from the server a moment after they're
-- first asked for: only the entries waiting for one are looked at again.
local namesPending = false
ns.On("GET_ITEM_INFO_RECEIVED", function()
	if namesPending or not (frame and frame:IsShown()) then return end
	namesPending = true
	C_Timer.After(0.5, function()
		namesPending = false
		if not (frame and frame:IsShown() and tab == 1) then return end
		local ok, changed = ns.SafeCall(NamesArrived)
		if ok and changed then ns.SafeCall(BuildResults) end
		UpdateRows()
		ns.SafeCall(UpdateDetail)
	end)
end)

-- For the key binding (Bindings.xml).
BINDING_HEADER_FIREAUCTION = "FireAuction"
BINDING_NAME_FIREAUCTION_TOGGLE = "Show/hide the price window"
function FireAuction_Toggle()
	Window.Toggle()
end
