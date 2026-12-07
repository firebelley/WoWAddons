-- Scanning: a full copy of the auction house (C_AuctionHouse.ReplicateItems),
-- read a chunk per frame so the game doesn't freeze, then saved as prices.
--
-- The game only answers a full scan every ~15 minutes; asking sooner gets no
-- answer, which is reported after a while.
--
-- Also the small bar above the auction house window: status, Scan, Prices.
local _, ns = ...
local AH = C_AuctionHouse

local Scan = { state = "idle" } -- idle, waiting (asked), settling (data arriving), reading
ns.Scan = Scan

-- Reading takes part of each frame, however many auctions that is: the
-- auction house can't be used until the scan is done anyway (the server
-- holds it), so the sooner the better - but all at once would freeze the
-- game for seconds. Frames are kept to about FRAME_MS, reading at least
-- BUDGET_MIN and at most BUDGET_MAX of each.
local BUDGET_MIN = 20 -- milliseconds of reading a frame
local BUDGET_MAX = 50
local FRAME_MS = 60
local SETTLE = 0.2   -- seconds to wait after the last "data arrived" before reading (more arriving later is read too)
local TIMEOUT = 30   -- seconds without an answer before giving up
-- A listing whose item hasn't loaded yet may come without its name, so which
-- suffix it is ("of Shadow Wrath") may not be told: its item is asked for,
-- and its listings read again once it has loaded (looked at every
-- RETRY_EVERY seconds). Whatever hasn't loaded when nothing more has for
-- RETRY_IDLE seconds, or after RETRY_MAX, is taken as it is. (Nothing is read
-- while waiting: the auction house can be used.)
local RETRY_EVERY = 0.25
local RETRY_IDLE = 2
local RETRY_MAX = 10
local REQUESTS_PER_FRAME = 50 -- items asked for a frame

ns.atAH = false
local token = 0      -- invalidates timers from an older scan
local bar
local SetHouse, DetectHouse -- which auction house you're at (further down)

local function UpdateBar()
	if bar and bar:IsShown() then ns.SafeCall(bar.Update, bar) end
end

function Scan.CooldownLeft()
	local realm = ns.Realm()
	if not realm then return 0 end
	return math.max(0, (realm.lastRequest or 0) + ns.SCAN_COOLDOWN - ns.Now())
end

function Scan.Busy()
	return Scan.state ~= "idle"
end

---------------------------------------------------------------------------
-- How long each part of a scan takes, to find what holds the auction house
-- up: the last few in FireAuctionDB.scanTimings (and said with /fah debug).
-- ms: debugprofilestop() times; ready: whether the auction house would take
-- a request (a search, a purchase) then.
---------------------------------------------------------------------------
local TIMINGS_KEPT = 10
local timing -- this scan's, or nil

local function Ready()
	if not AH.IsThrottledMessageSystemReady then return "?" end
	local ok, ready = pcall(AH.IsThrottledMessageSystemReady)
	return ok and (ready and "yes" or "no") or "?"
end

-- Your auction house actions during the scan, by its phase: how many, and
-- the slowest to be answered ("2 while reading (slowest 0.4s)").
local function You(t)
	local parts = {}
	for phase, y in pairs(t.you or {}) do
		parts[#parts + 1] = ("%d while %s (slowest %.1fs)"):format(y.n, phase, y.worst / 1000)
	end
	table.sort(parts)
	return #parts > 0 and table.concat(parts, ", ") or "nothing"
end

local function SaveTiming(result)
	local t = timing
	timing = nil
	if not (t and ns.db) then return end
	local function S(a, b) return (a and b) and ("%.1fs"):format((b - a) / 1000) or "-" end
	local function M(a, b) return (a and b) and ("%.0fms"):format(b - a) or "-" end
	local text = ("%s %s: answer %s, data %s (%d updates), read %s of %s (%d frames, busy %.0fms, worst frame %.0fms, AH busy in %d),"
		.. " names late %d (%d never, %d left out, waited %s, %d items asked for), you: %s, lists %s, save %s, volume %s, archive %s, refresh %s; ready at ask %s, at reading %s, ready again after %s; %s")
		:format(date("%m-%d %H:%M:%S"), t.auto and "auto" or "manual",
			S(t.asked, t.first), S(t.first, t.last), t.updates or 0,
			S(t.readStart, t.readEnd), tostring(t.total or "-"), t.frames or 0, t.busy or 0, t.worst or 0, t.notReady or 0,
			t.late or 0, t.never or 0, t.leftOut or 0, S(t.mainEnd, t.readEnd), t.requests or 0, You(t),
			M(t.readEnd, t.lists), M(t.lists, t.saved), M(t.saved, t.volume), M(t.volume, t.archive), M(t.archive, t.refreshed),
			t.ready0 or "?", t.readyRead or "?", S(t.asked, t.readyAt), result or "")
	ns.Debug("scan timing: " .. text)
	local list = ns.db.scanTimings or {}
	ns.db.scanTimings = list
	list[#list + 1] = text
	while #list > TIMINGS_KEPT do table.remove(list, 1) end
end

ns.On("AUCTION_HOUSE_THROTTLED_SYSTEM_READY", function()
	if timing and not timing.readyAt then timing.readyAt = debugprofilestop() end
end)

local function Finish(msg)
	Scan.state = "idle"
	Scan.reader:Hide()
	token = token + 1
	if msg then ns.Print(msg) end
	if timing and not timing.lists then SaveTiming(msg or "stopped") end
	UpdateBar()
end

---------------------------------------------------------------------------
-- Reading the results
---------------------------------------------------------------------------
local reader = CreateFrame("Frame")
reader:Hide()
Scan.reader = reader

-- One listing: "buyout,stack,bid" (bid only for bid-only auctions). Identical
-- auctions share a key and are counted together.
local function ListingKey(buyout, count, bid)
	return ("%.0f,%d,%.0f"):format(buyout, count, bid)
end

-- Items to ask the game for (their data, for names), in order; how many
-- have been asked for so far. And this scan's keys by listing name, and
-- suffix codes by item string (0: unknown suffix, -1: none) - the same few
-- thousand of each come up hundreds of thousands of times.
local toAsk, askedFor = {}, 0
local byName, byString = {}, {}

-- Which key a listing is priced under (Data.lua, "Random-suffix items"):
-- its item ID, or for a suffix ("of the Monkey") that suffix's key - by the
-- listing's name when it has one, else by the suffix's bonus ID in its link.
-- Returns the key; for a suffix also the item's own name (true if not
-- known); and the item string if the link was looked at.
-- nil: one of an item with suffixes listed without one - left out rather
-- than mixed in. false: can't tell yet (no name, and no suffix known for
-- what its link shows).
-- names: this scan's { [itemID] = the item's own name, or false }.
local function PriceKey(i, itemID, name, names)
	local Data = ns.Data
	local random = Data.IsRandom(itemID)
	if name and name ~= "" then
		local key = byName[name]
		if key ~= nil and (key == false or key % Data.VARIANT == itemID) then
			if key then return key, key >= Data.VARIANT and names[itemID] or nil end
		else
			local own = names[itemID]
			if own == nil then
				own = Data.OwnName(itemID) or false
				names[itemID] = own
			end
			if own then
				key = Data.KeyFromName(itemID, name, own)
				if key ~= itemID then
					byName[name] = key
					return key, own
				end
				if not random then
					byName[name] = itemID
					return itemID
				end
				byName[name] = false
			end
		end
	elseif not random then
		-- (No name, and not an item with suffixes: priced as it is - no
		-- link to look at, nothing to wait for.)
		return itemID
	end
	-- By the suffix's bonus ID in the link.
	local ok, link = pcall(AH.GetReplicateItemLink, i)
	local itemString = ok and Data.ItemStringOf(link)
	if not itemString then return false end
	local found = byString[itemString]
	if found == nil then
		local code, bonuses = Data.SuffixCode(itemString)
		found = code or (bonuses and 0) or -1
		byString[itemString] = found
	end
	if found > 0 then return itemID + found * Data.VARIANT, names[itemID] or true, itemString end
	if found == 0 then return false, nil, itemString end
	if random then return nil end
	return itemID, nil, itemString
end


-- groups: for Volume.lua, { [key] = { [gkey] = { count, shortest time-left band } } },
-- gkey "seller|unit price" - or just the unit price when the seller isn't
-- given (always, on Forever): a number, no new string for every auction.
-- Listings are counted as { [buyout] = { [stack] = auctions } } while
-- reading, and made into ListingKey's keys once at the end (one string per
-- different listing, not per auction).
-- Everything is by PriceKey's key; random: { [itemID] = its own name, or
-- true } for the items found to have suffixes; unsure: { [itemID] = true }
-- for items with suffixes some listings of which were left out (how many).
-- waiting: { [itemID] = { indices } } - put off there when PriceKey can't
-- tell yet, asking for its item the first time; nil: take it as it is.
local function ReadOne(i, prices, bidOnly, groups, names, random, unsure, waiting)
	local ok, name, _, count, _, _, _, _, minBid, _, buyout, bidAmount, _, _, owner, _, _, itemID =
		pcall(AH.GetReplicateItemInfo, i)
	if not (ok and type(itemID) == "number" and itemID > 0) then return false end
	if not (count and count > 0) then return true end
	local key, own, itemString = PriceKey(i, itemID, name, names)
	if key == false and waiting then
		local list = waiting[itemID]
		if not list then
			list = {}
			waiting[itemID] = list
			toAsk[#toAsk + 1] = itemID
		end
		list[#list + 1] = i
		return true
	end
	if key == false and not (random[itemID] or ns.Data.IsRandom(itemID)) then key = itemID end
	if not key then
		unsure[itemID] = (unsure[itemID] or 0) + 1
		return true
	end
	if own then random[itemID] = own end
	if buyout and buyout > 0 then
		local unit = buyout / count
		local p = prices[key]
		if not p then
			p = { low = unit, qty = 0, counts = {} }
			prices[key] = p
			-- A suffix's bonus ID: learned (which suffix it is), and kept
			-- for its tooltip (once per suffix).
			if own then
				if not itemString then
					local okLink, link = pcall(AH.GetReplicateItemLink, i)
					itemString = okLink and ns.Data.ItemStringOf(link) or nil
				end
				ns.Data.LearnSuffix(itemString, key)
				p.b = itemString and select(3, ns.Data.SuffixCode(itemString))
			end
		elseif unit < p.low then
			p.low = unit
		end
		p.qty = p.qty + count
		-- (Not a suffix's under the item's own name.)
		if name and name ~= "" and (key == itemID or name ~= own) then p.name = name end
		local stacks = p.counts[buyout]
		if not stacks then
			stacks = {}
			p.counts[buyout] = stacks
		end
		stacks[count] = (stacks[count] or 0) + 1
		local g = groups[key]
		if not g then
			g = {}
			groups[key] = g
		end
		local gkey = math.floor(unit + 0.5)
		if type(owner) == "string" then gkey = owner .. "|" .. gkey end
		local e = g[gkey]
		if not e then
			e = { 0, 9 }
			g[gkey] = e
		end
		e[1] = e[1] + count
		-- (0 is the shortest: no need to ask again.)
		if e[2] > 0 and AH.GetReplicateItemTimeLeft then
			local okBand, band = pcall(AH.GetReplicateItemTimeLeft, i)
			if okBand and type(band) == "number" and band < e[2] then e[2] = band end
		end
	else
		-- Bid-only: no buyout, so not part of the price, but still a listing.
		local bid = (bidAmount and bidAmount > 0) and bidAmount or minBid or 0
		local list = bidOnly[key]
		if not list then
			list = {}
			bidOnly[key] = list
		end
		local key = ListingKey(0, count, bid)
		list[key] = (list[key] or 0) + 1
	end
	return true
end

-- One frame's share of the reading. (A named function: a new one each frame
-- would be garbage for the whole scan.)
-- Whether the game has an item's data (its name) now.
local function Loaded(itemID)
	local GetName = C_Item and C_Item.GetItemNameByID
	local ok, name = pcall(GetName, itemID)
	return ok and type(name) == "string" and name ~= ""
end

-- Asks for the next few items. (Still asking isn't idle: no giving up yet.)
local function AskSome(self)
	local Request = C_Item and C_Item.RequestLoadItemDataByID
	local n = 0
	while askedFor < #toAsk and n < REQUESTS_PER_FRAME do
		askedFor, n = askedFor + 1, n + 1
		if Request then pcall(Request, toAsk[askedFor]) end
	end
	if n > 0 then
		if self.lastLoaded then self.lastLoaded = GetTime() end
		if timing then timing.requests = askedFor end
	end
end

-- After a pass: wait for what was put off (self.waiting), or done.
local function Passed(self)
	local t = timing
	if not self.again and t then
		local n = 0
		for _, list in pairs(self.waiting) do n = n + #list end
		t.late, t.mainEnd = n, debugprofilestop()
	end
	if next(self.waiting) == nil then
		self.done = true
		return
	end
	local now = GetTime()
	self.again = self.again or {}
	self.lastLoaded = self.lastLoaded or now
	self.giveUp = self.giveUp or now + RETRY_MAX
	self.waitUntil = now + RETRY_EVERY
end

-- Waiting: the listings of items that have loaded since, to read again -
-- or everything left, when it's time to stop waiting.
local function Loads(self)
	local now = GetTime()
	local again, names = {}, self.names
	local last = now >= self.giveUp or now - self.lastLoaded >= RETRY_IDLE
	for itemID, list in pairs(self.waiting) do
		if last or Loaded(itemID) then
			for _, i in ipairs(list) do again[#again + 1] = i end
			self.waiting[itemID] = nil
			names[itemID] = nil -- (its own name may have loaded too)
		end
	end
	if last and timing then timing.never = #again end
	if #again > 0 then self.lastLoaded = now end
	self.again, self.index, self.total = again, 1, #again
	if #again == 0 then self.waitUntil = now + RETRY_EVERY end
end

-- One frame's share of the reading: every listing, or (self.again) those of
-- items that have loaded since they were put off - taken as they are then.
local function ReadChunk(self, budget)
	local began = debugprofilestop()
	local stop = began + budget
	local i, total = self.index, self.total
	local prices, bidOnly, groups = self.prices, self.bidOnly, self.groups
	local names, random, unsure = self.names, self.random, self.unsure
	local again, waiting = self.again, self.waiting
	local read = self.read
	while i <= total do
		if again then
			ReadOne(again[i], prices, bidOnly, groups, names, random, unsure, nil)
		elseif ReadOne(i, prices, bidOnly, groups, names, random, unsure, waiting) then
			read = read + 1
		end
		i = i + 1
		if i % 64 == 0 and debugprofilestop() > stop then break end
	end
	self.index, self.read = i, read
	local ms = debugprofilestop() - began
	self.lastBusy = ms
	local t = timing
	if t then
		t.frames, t.busy = (t.frames or 0) + 1, (t.busy or 0) + ms
		if ms > (t.worst or 0) then t.worst = ms end
		if Ready() == "no" then t.notReady = (t.notReady or 0) + 1 end
	end
	if self.index > self.total then
		if not again then
			-- More may have arrived while reading.
			local more = AH.GetNumReplicateItems() or 0
			if more > self.total then
				self.total = more
				return
			end
		end
		Passed(self)
	end
end

---------------------------------------------------------------------------
-- What you do at the auction house during a scan, and how long it took to
-- be answered, by the scan's phase: for the timings.
---------------------------------------------------------------------------
local yourAsk, yourPhase -- debugprofilestop() of your unanswered action, and the scan's phase then

local function Phase()
	if Scan.state == "reading" then return reader.again and "loading names" or "reading" end
	return Scan.state == "settling" and "receiving" or "waiting for the answer"
end

local function YouAsked()
	if not Scan.Busy() then return end
	yourAsk, yourPhase = debugprofilestop(), Phase()
end

local function YouAnswered()
	if not yourAsk then return end
	local t = timing
	if t then
		t.you = t.you or {}
		local y = t.you[yourPhase] or { n = 0, worst = 0 }
		t.you[yourPhase] = y
		y.n = y.n + 1
		y.worst = math.max(y.worst, debugprofilestop() - yourAsk)
	end
	yourAsk = nil
end

for _, name in ipairs({ "SendBrowseQuery", "RequestMoreBrowseResults", "SendSearchQuery", "SendSellSearchQuery",
	"SearchForFavorites", "SearchForItemKeys", "RefreshItemSearchResults", "RefreshCommoditySearchResults",
	"RequestMoreItemSearchResults", "RequestMoreCommoditySearchResults", "PostItem", "PostCommodity", "PlaceBid",
	"StartCommoditiesPurchase", "ConfirmCommoditiesPurchase", "CancelAuction" }) do
	if AH and type(AH[name]) == "function" then hooksecurefunc(AH, name, YouAsked) end
end
for _, event in ipairs({ "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", "AUCTION_HOUSE_BROWSE_RESULTS_ADDED",
	"ITEM_SEARCH_RESULTS_UPDATED", "ITEM_SEARCH_RESULTS_ADDED", "COMMODITY_SEARCH_RESULTS_UPDATED",
	"COMMODITY_SEARCH_RESULTS_ADDED", "AUCTION_HOUSE_AUCTION_CREATED", "AUCTION_CANCELED", "BID_PLACED",
	"COMMODITY_PRICE_UPDATED", "COMMODITY_PURCHASE_SUCCEEDED", "COMMODITY_PURCHASE_FAILED",
	"AUCTION_HOUSE_SHOW_ERROR", "AUCTION_HOUSE_SHOW_NOTIFICATION" }) do
	ns.On(event, YouAnswered)
end

reader:SetScript("OnUpdate", function(self, elapsed)
	ns.SafeCall(AskSome, self)
	if self.waitUntil then
		self.lastBusy = 0
		if GetTime() < self.waitUntil then return end
		self.waitUntil = nil
		local ok, err = pcall(Loads, self)
		if not ok then
			ns.ReportError(err)
			Finish("scan failed.")
			return
		end
		UpdateBar()
		if self.waitUntil then return end
	end
	-- What the last frame spent on everything else.
	local other = (elapsed or 0) * 1000 - (self.lastBusy or 0)
	local budget = math.max(BUDGET_MIN, math.min(BUDGET_MAX, FRAME_MS - other))
	local ok, err = pcall(ReadChunk, self, budget)
	if not ok then
		ns.ReportError(err)
		Finish("scan failed.")
		return
	end
	if self.done then
		-- Items found to have suffixes in this scan: what was read before as
		-- the plain item (no name yet) can't be told apart - left out.
		for itemID in pairs(self.random) do
			local p = self.prices[itemID]
			if p or self.groups[itemID] then
				self.unsure[itemID] = (self.unsure[itemID] or 0) + (p and p.qty or 1)
				self.prices[itemID], self.groups[itemID], self.bidOnly[itemID] = nil, nil, nil
			end
		end
		local t = timing
		if t then
			t.readEnd, t.leftOut = debugprofilestop(), 0
			for _, n in pairs(self.unsure) do t.leftOut = t.leftOut + n end
		end
		-- Each item's listings as ListingKey's keys (see ReadOne).
		local items = 0
		for _, p in pairs(self.prices) do
			local list = {}
			for buyout, stacks in pairs(p.counts) do
				for count, n in pairs(stacks) do list[ListingKey(buyout, count, 0)] = n end
			end
			p.list, p.counts = list, nil
			items = items + 1
		end
		-- Bid-only listings go with items that have a price.
		for id, list in pairs(self.bidOnly) do
			local p = self.prices[id]
			if p then
				for key, n in pairs(list) do p.list[key] = (p.list[key] or 0) + n end
			end
		end
		if t then t.lists = debugprofilestop() end
		ns.Data.CommitScan(self.prices, true, self.house, self.random, self.unsure)
		if t then t.saved = debugprofilestop() end
		local gone, gap
		if ns.Volume then
			local ok, g, s = pcall(ns.Volume.Scanned, self.house, self.groups, self.unsure)
			if ok then gone, gap = g, s else ns.ReportError(g) end
		end
		if t then t.volume = debugprofilestop() end
		if ns.Archive then ns.SafeCall(ns.Archive.Scanned, self.house, gone, gap) end
		if t then t.archive = debugprofilestop() end
		Finish(("scanned %d auctions: prices for %d items saved."):format(self.read, items))
		if ns.Sync then ns.Sync.ScanDone(self.house) end
		if ns.Window then ns.Window.Refresh() end
		if ns.BagIcons then ns.BagIcons.Refresh() end
		if ns.Crafting then ns.Crafting.Refresh() end
		if t then
			t.refreshed = debugprofilestop()
			timing = t
			SaveTiming(("%d items"):format(items))
		end
	else
		UpdateBar()
	end
end)

local function StartReading()
	local total = AH.GetNumReplicateItems() or 0
	ns.Debug("reading " .. total .. " auctions")
	if total == 0 then
		Finish("no auctions received - try again in a few minutes.")
		return
	end
	Scan.state = "reading"
	if timing then
		timing.readStart, timing.total, timing.readyRead = debugprofilestop(), total, Ready()
	end
	-- Indices start at 0; reading one past each end costs nothing and works
	-- either way.
	reader.index, reader.total, reader.read, reader.done = 0, total, 0, false
	reader.lastBusy = 0
	reader.prices, reader.bidOnly, reader.groups = {}, {}, {}
	reader.names, reader.random, reader.unsure = {}, {}, {}
	reader.waiting, reader.again = {}, nil
	toAsk, askedFor = {}, 0
	byName, byString = {}, {}
	reader.lastLoaded, reader.giveUp, reader.waitUntil = nil, nil, nil
	reader.house = ns.house or "faction"
	reader:Show()
	UpdateBar()
end

ns.On("REPLICATE_ITEM_LIST_UPDATE", function()
	if Scan.state ~= "waiting" and Scan.state ~= "settling" then return end
	if timing then
		local now = debugprofilestop()
		timing.first = timing.first or now
		timing.last, timing.updates = now, (timing.updates or 0) + 1
	end
	Scan.state = "settling"
	token = token + 1
	local mine = token
	C_Timer.After(SETTLE, function()
		if token == mine and Scan.state == "settling" then ns.SafeCall(StartReading) end
	end)
	UpdateBar()
end)

---------------------------------------------------------------------------
-- Asking
---------------------------------------------------------------------------
function Scan.Start(auto)
	if Scan.Busy() then return end
	if not (AH and AH.ReplicateItems) then
		ns.Print("this client can't scan the whole auction house.")
		return
	end
	if not ns.atAH then
		ns.Print("open the auction house to scan.")
		return
	end
	-- Check again: the auctioneer may not have been known yet when the window opened.
	SetHouse(DetectHouse())
	local realm = ns.Realm()
	if not realm then return end

	Scan.state = "waiting"
	realm.lastRequest = ns.Now()
	token = token + 1
	local mine = token
	timing = { auto = auto, asked = debugprofilestop(), ready0 = Ready() }
	AH.ReplicateItems()
	ns.Debug("asked for a full scan" .. (auto and " (auto)" or ""))
	UpdateBar()

	C_Timer.After(TIMEOUT, function()
		if token == mine and Scan.state == "waiting" then
			Finish("no answer from the auction house - try again later.")
		end
	end)
end

---------------------------------------------------------------------------
-- The bar above the auction house window
---------------------------------------------------------------------------
local MIN_BAR_WIDTH = 330

local function CreateBar()
	local parent = AuctionHouseFrame or AuctionFrame
	if not parent then return nil end
	local f = CreateFrame("Frame", "FireAuctionBar", parent, "BackdropTemplate")
	f:SetSize(MIN_BAR_WIDTH, 28)
	f:SetPoint("BOTTOMRIGHT", parent, "TOPRIGHT", 0, 2)
	if f.SetBackdrop then
		f:SetBackdrop({
			bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
			edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
			tile = true, tileSize = 16, edgeSize = 12,
			insets = { left = 3, right = 3, top = 3, bottom = 3 },
		})
		f:SetBackdropColor(0, 0, 0, 0.8)
	end

	local prices = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
	prices:SetSize(60, 20)
	prices:SetPoint("RIGHT", -5, 0)
	prices:SetText("Prices")
	prices:SetScript("OnClick", function() ns.Window.Toggle() end)
	ns.ClickSound(prices)

	local scan = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
	scan:SetSize(60, 20)
	scan:SetPoint("RIGHT", prices, "LEFT", -4, 0)
	scan:SetText("Scan")
	scan:SetScript("OnClick", function() Scan.Start(false) end)
	ns.ClickSound(scan)
	scan:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:SetText("Scan the auction house", 1, 1, 1)
		GameTooltip:AddLine("Saves today's price of everything listed. The game allows this about every 15 minutes.",
			nil, nil, nil, true)
		GameTooltip:Show()
	end)
	scan:SetScript("OnLeave", function() GameTooltip:Hide() end)

	local status = f:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	status:SetPoint("LEFT", 10, 0)
	status:SetPoint("RIGHT", scan, "LEFT", -6, 0)
	status:SetJustifyH("LEFT")
	status:SetWordWrap(false)

	function f:Update()
		local text
		if Scan.state == "waiting" then
			text = "Asking the auction house..."
		elseif Scan.state == "settling" then
			text = "Receiving auctions..."
		elseif Scan.state == "reading" and reader.again then
			local n = 0
			for _ in pairs(reader.waiting) do n = n + 1 end
			text = ("Loading %d items' names..."):format(n)
		elseif Scan.state == "reading" then
			text = ("Reading auctions... %d%%"):format(math.floor(reader.index / math.max(1, reader.total) * 100))
		else
			text = ns.LastScanText(ns.Realm()) or "Not scanned yet"
			if ns.house == "neutral" then text = "|cffffd100Neutral:|r " .. text end
			local left = Scan.CooldownLeft()
			if left > 0 then
				text = text .. ("  |cff999999(next in %d min)|r"):format(math.ceil(left / 60))
			end
		end
		status:SetText(text)
		-- Grow (leftwards) to fit the text: its margins plus the two buttons.
		-- In steps of 20 so it doesn't twitch as the text changes.
		local textWidth = status.GetUnboundedStringWidth and status:GetUnboundedStringWidth() or status:GetStringWidth()
		local width = math.max(MIN_BAR_WIDTH, math.ceil((textWidth + 16 + 129) / 20) * 20)
		if math.abs(self:GetWidth() - width) > 1 then self:SetWidth(width) end
		scan:SetEnabled(not Scan.Busy())
	end

	local elapsed = 0
	f:SetScript("OnUpdate", function(self, dt)
		elapsed = elapsed + dt
		if elapsed >= 1 then
			elapsed = 0
			self:Update()
		end
	end)
	f:SetScript("OnShow", f.Update)
	return f
end

---------------------------------------------------------------------------
-- Which auction house, in order of trust:
--   1. the town: Booty Bay, Gadgetzan and Everlook have the neutral ones
--   2. the auctioneer: the goblin ones belong to neither faction
--   3. the zone (Stranglethorn, Tanaris, Winterspring): no faction auction
--      houses there
---------------------------------------------------------------------------
local NEUTRAL_TOWNS = { ["Booty Bay"] = true, ["Gadgetzan"] = true, ["Everlook"] = true }
local NEUTRAL_MAPS = {
	[1434] = true, [1446] = true, [1452] = true, -- classic map IDs
	[224] = true, [210] = true, [71] = true, [83] = true, -- modern map IDs
}

-- The player's map and the maps it sits in.
local function MapChain()
	local chain = {}
	local map = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
	while map and #chain < 6 do
		chain[#chain + 1] = map
		local info = C_Map.GetMapInfo and C_Map.GetMapInfo(map)
		map = info and info.parentMapID
		if map == 0 then map = nil end
	end
	return chain
end

local function InNeutralTown()
	local sub = GetSubZoneText and GetSubZoneText() or ""
	local mini = GetMinimapZoneText and GetMinimapZoneText() or ""
	return NEUTRAL_TOWNS[sub] or NEUTRAL_TOWNS[mini] or false
end

function DetectHouse() -- (declared at the top)
	if InNeutralTown() then return "neutral" end
	if UnitExists("npc") then
		local faction = UnitFactionGroup("npc")
		if faction == "Alliance" or faction == "Horde" then return nil end
		return "neutral"
	end
	for _, map in ipairs(MapChain()) do
		if NEUTRAL_MAPS[map] then return "neutral" end
	end
	return nil
end

-- For /fah debug: what the detection sees.
function Scan.HouseDebug()
	local npc = UnitExists("npc") and ((UnitName("npc") or "?") .. " (" .. tostring(UnitFactionGroup("npc")) .. ")") or "none"
	return ("auction house %s; town %q / %q; auctioneer %s; maps %s; detected %s"):format(
		ns.atAH and "open" or "closed", GetSubZoneText and GetSubZoneText() or "", GetMinimapZoneText and GetMinimapZoneText() or "",
		npc, table.concat(MapChain(), " > "), ns.atAH and ns.HouseName(DetectHouse() or "faction") or "-")
end

-- Tooltips, bag coins and crafting profit follow the auction house you're at.
function SetHouse(house) -- (declared at the top)
	if ns.house == house then return end
	ns.house = house
	ns.Debug("auction house: " .. ns.HouseName())
	if ns.Window then ns.Window.HouseChanged() end
	if ns.BagIcons then ns.BagIcons.Refresh() end
	if ns.Crafting then ns.Crafting.Refresh() end
end

local function OnOpen()
	if ns.atAH then return end
	ns.atAH = true
	SetHouse(DetectHouse())
	C_Timer.After(0, function()
		bar = bar or CreateBar()
		UpdateBar()
	end)
	if ns.db.autoScan and Scan.CooldownLeft() == 0 then
		C_Timer.After(1, function()
			if ns.atAH and not Scan.Busy() then Scan.Start(true) end
		end)
	end
end

local function OnClose()
	if not ns.atAH then return end
	ns.atAH = false
	if Scan.Busy() then
		-- The copy of the auction house goes away with the window.
		local wasReading = Scan.state == "reading"
		Finish(wasReading and "scan stopped: the auction house was closed before it was read." or nil)
	end
	SetHouse(nil)
end

local AUCTIONEER = Enum and Enum.PlayerInteractionType and Enum.PlayerInteractionType.Auctioneer
ns.On("AUCTION_HOUSE_SHOW", OnOpen)
ns.On("AUCTION_HOUSE_CLOSED", OnClose)
ns.On("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", function(kind)
	if AUCTIONEER and kind == AUCTIONEER then OnOpen() end
end)
ns.On("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", function(kind)
	if AUCTIONEER and kind == AUCTIONEER then OnClose() end
end)
