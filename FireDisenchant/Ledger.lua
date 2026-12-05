-- Your disenchants and the gear you bought for them: what you paid on the
-- auction house, and what the materials are worth (FireAuction's market price
-- now, after the auction house's cut). Every disenchant counts; one of gear
-- you bought costs what you paid for it, the rest (drops, crafts) nothing.
--   FireDisenchantDB.buys = { "time itemID price", ... } every buyout of gear
--   FireDisenchantDB.held = { [itemID] = { n, cost } } bought, not disenchanted yet
--   FireDisenchantDB.flips = { "time itemID cost id:count,...", ... } every disenchant
--     (cost 0: not bought; itemID 0: the item couldn't be told)
local _, ns = ...

local Ledger = {}
ns.Ledger = Ledger

local LOG_MAX = 20000

-- flips once held only bought gear: the other disenchants (Learn.lua's log)
-- go in too, once.
local function AddUnbought(db)
	local have = {}
	for _, line in ipairs(db.flips) do
		local t, id = line:match("^(%d+) (%d+)")
		if t then have[t .. " " .. id] = (have[t .. " " .. id] or 0) + 1 end
	end
	for _, line in ipairs(db.log or {}) do
		local t, id, out = line:match("^(%d+) (%d+) %d+ %d+ %S+ ?(.*)$")
		if t then
			local key = t .. " " .. id
			if (have[key] or 0) > 0 then
				have[key] = have[key] - 1
			else
				table.insert(db.flips, ("%s %s 0 %s"):format(t, id, out))
			end
		end
	end
	table.sort(db.flips, function(a, b) return tonumber(a:match("^%d+")) < tonumber(b:match("^%d+")) end)
end

local function DB()
	local db = ns.db
	if not db then return nil end
	db.buys = db.buys or {}
	db.held = db.held or {}
	db.flips = db.flips or {}
	if (db.ledger or 1) < 2 then
		AddUnbought(db)
		db.ledger = 2
	end
	return db
end

local function Trim(log)
	while #log > LOG_MAX do table.remove(log, 1) end
end

---------------------------------------------------------------------------
-- Buying: a buyout on the auction house (Blizzard's buy page calls PlaceBid
-- with the buyout, then the game says the purchase went through).
---------------------------------------------------------------------------
local bids = {} -- auctionID -> { itemID, amount, buyout }

local function AuctionItem(auctionID)
	local ok, info = pcall(C_AuctionHouse.GetAuctionInfoByID, auctionID)
	if not ok or type(info) ~= "table" then return nil end
	local id = info.itemKey and info.itemKey.itemID
	if not id and type(info.itemLink) == "string" then id = tonumber(info.itemLink:match("item:(%d+)")) end
	return id, info.buyoutAmount
end

if C_AuctionHouse and C_AuctionHouse.PlaceBid and hooksecurefunc then
	hooksecurefunc(C_AuctionHouse, "PlaceBid", function(auctionID, amount)
		if type(auctionID) ~= "number" then return end
		local id, buyout = AuctionItem(auctionID)
		bids[auctionID] = { itemID = id, amount = tonumber(amount), buyout = buyout }
	end)
end

function Ledger.Bought(itemID, price)
	local db = DB()
	if not (db and itemID and price and price > 0) then return end
	table.insert(db.buys, ("%d %d %d"):format(time(), itemID, price))
	Trim(db.buys)
	local h = db.held[itemID] or { 0, 0 }
	h[1], h[2] = h[1] + 1, h[2] + price
	db.held[itemID] = h
	Ledger.Changed()
end

ns.On("AUCTION_HOUSE_PURCHASE_COMPLETED", function(auctionID)
	local b = bids[auctionID]
	bids[auctionID] = nil
	if not (b and b.amount) then return end
	if b.buyout and b.amount < b.buyout then return end -- a bid: not yours yet
	local id = b.itemID or AuctionItem(auctionID)
	if id and ns.Kind(id) then Ledger.Bought(id, b.amount) end
end)

---------------------------------------------------------------------------
-- A disenchant (Learn.lua calls this with what it gave; itemID nil if it
-- couldn't tell). Gear you bought costs what you paid; the rest nothing.
---------------------------------------------------------------------------
function Ledger.Disenchanted(itemID, out)
	local db = DB()
	if not db then return end
	local h = itemID and db.held[itemID]
	local cost = 0
	if h and h[1] > 0 then
		cost = h[2] / h[1]
		h[1], h[2] = h[1] - 1, h[2] - cost
		if h[1] <= 0 then db.held[itemID] = nil end
	end
	local parts = {}
	for id, count in pairs(out) do parts[#parts + 1] = id .. ":" .. count end
	table.insert(db.flips, ("%d %d %d %s"):format(time(), itemID or 0, math.floor(cost + 0.5), table.concat(parts, ",")))
	Trim(db.flips)
	Ledger.Changed()
end

---------------------------------------------------------------------------
-- Totals since a time: { bought, spent, opened, cost, mats = { [itemID] =
-- count }, value, heldN, heldCost }. value: the materials at market price
-- now, after the cut (materials without a price add nothing). heldN: gear
-- bought since then not disenchanted yet (all of it for since 0).
---------------------------------------------------------------------------
function Ledger.Summary(since)
	local s = { bought = 0, spent = 0, opened = 0, cost = 0, mats = {}, value = 0, heldN = 0, heldCost = 0, unpriced = {} }
	local db = DB()
	if not db then return s end
	local boughtIn = {} -- itemID -> how many bought since
	for _, line in ipairs(db.buys) do
		local t, id, price = line:match("^(%d+) (%d+) (%d+)")
		if t and tonumber(t) >= since then
			s.bought, s.spent = s.bought + 1, s.spent + tonumber(price)
			id = tonumber(id)
			boughtIn[id] = (boughtIn[id] or 0) + 1
		end
	end
	for _, line in ipairs(db.flips) do
		local t, _, cost, out = line:match("^(%d+) (%d+) (%d+) ?(.*)$")
		if t and tonumber(t) >= since then
			s.opened, s.cost = s.opened + 1, s.cost + tonumber(cost)
			for id, count in out:gmatch("(%d+):(%d+)") do
				id = tonumber(id)
				s.mats[id] = (s.mats[id] or 0) + tonumber(count)
			end
		end
	end
	local cut = 1 - FireAuction.Cut()
	for id, count in pairs(s.mats) do
		local market = FireAuction.Price(id)
		if market then s.value = s.value + market * count * cut else s.unpriced[id] = true end
	end
	-- Left to disenchant: of what's held, only as many as were bought since.
	for id, h in pairs(db.held) do
		local n = since > 0 and math.min(h[1], boughtIn[id] or 0) or h[1]
		if n > 0 then
			s.heldN, s.heldCost = s.heldN + n, s.heldCost + h[2] / h[1] * n
		end
	end
	return s
end

-- Something was bought or disenchanted: the window shows it.
function Ledger.Changed()
	if ns.Window and ns.Window.Refresh then ns.Window.Refresh() end
end
