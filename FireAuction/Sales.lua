-- Your auction sales: a big announcement when one sells (wherever you are),
-- and what's owed to you until you take the money from the mailbox.
--
--   Your listings: remembered whenever the auction house lists them for you
--   (FireAuction asks when you open it and after you post), so a sale can be
--   matched to its price.
--   A sale: the game's "auction sold" notice (with the auction's ID), or its
--   "A buyer has been found for your auction of ..." chat message.
--   The mailbox: each sale's mail says exactly what it pays out (price, minus
--   the auction house's cut, plus your deposit back). A sale whose mail was in
--   the mailbox and no longer is has been claimed, and is dropped.
--
-- Kept per character (FireAuctionDB.chars["Name - Realm"]): { owned, sales }.
local _, ns = ...
local AH = C_AuctionHouse

local Sales = {}
ns.Sales = Sales

-- A sale's mail is sent an hour after it sells; one with no mail (or "sale
-- pending" notice) at the mailbox this long after has been collected.
local DELIVERY_GRACE = 75 * 60
local SOLD = Enum and Enum.AuctionHouseNotification and Enum.AuctionHouseNotification.AuctionSold or 4
local EXPIRED = Enum and Enum.AuctionHouseNotification and Enum.AuctionHouseNotification.AuctionExpired or 5
local AUCTIONEER = Enum and Enum.PlayerInteractionType and Enum.PlayerInteractionType.Auctioneer

local function Char()
	if not ns.db then return nil end
	local name = UnitName("player")
	if not name then return nil end
	local key = name .. " - " .. ns.RealmName()
	ns.db.chars = ns.db.chars or {}
	local c = ns.db.chars[key]
	if not c then
		c = { owned = {}, sales = {}, unitPrices = true }
		ns.db.chars[key] = c
	end
	if not c.unitPrices then
		-- Sales of several items used to be priced as if the auction house gave
		-- the whole listing's price; it gives the price of one.
		for _, s in ipairs(c.sales) do
			local qty = s.qty or 1
			if not s.exact and qty > 1 then
				if s.net then s.net = s.net * qty end
				if s.gross then s.gross = s.gross * qty end
			end
		end
		c.unitPrices = true
	end
	if not c.partialSales then
		-- A sale from a stack used to count the whole stack as sold; only the
		-- mail says how many were. Until it comes: the price of one, count unknown.
		for _, s in ipairs(c.sales) do
			if not s.exact and (s.qty or 1) > 1 then
				if s.gross then s.unit = math.floor(s.gross / s.qty + 0.5) end
				s.qty, s.gross, s.net, s.part = nil, nil, nil, true
			end
		end
		c.partialSales = true
	end
	return c
end
Sales.Char = Char

-- The auction house gives a listing's price per item; this is the whole
-- listing's (buyout, or the bid when there's no buyout). nil if unknown.
local function UnitPrice(a)
	return (a.buyout and a.buyout > 0 and a.buyout) or a.bid
end
local function ListingPrice(a)
	local unit = UnitPrice(a)
	return unit and unit * (a.qty or 1)
end

local function ItemName(id)
	local name = id and C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id) or nil
	if name == "" then name = nil end
	if not name and id and C_Item and C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, id) end
	return name
end

-- The item's name from a link, else its ID. A link made before the game has
-- the item's details reads "[]": no name from that.
local function NameOf(link, id)
	local name = link and link:match("%[(.-)%]")
	if name == "" then name = nil end
	return name or ItemName(id)
end

-- A link worth showing (not "[]").
local function GoodLink(link)
	return link and not link:find("%[%]") and link or nil
end

---------------------------------------------------------------------------
-- Deposits: each listing's, per item, as what comes back when it sells (its
-- share, with the sale's mail). The game's, from when you post it; one you
-- didn't post here: what the game would ask for it, at the shortest time it
-- can have been listed for. c.deposits[auctionID] = { each, at }.
---------------------------------------------------------------------------
local DEPOSIT_KEEP = 4 * 86400
local COMMODITY = Enum and Enum.ItemCommodityStatus and Enum.ItemCommodityStatus.Commodity or 2

local function NoteDeposit(c, auctionID, each)
	if not (auctionID and type(each) == "number") then return end
	c.deposits = c.deposits or {}
	c.deposits[auctionID] = { each = each, at = ns.Now() }
end

-- What comes back with qty of it sold; nil if unknown.
local function Back(c, auctionID, qty)
	local d = c.deposits and auctionID and c.deposits[auctionID]
	if not (d and qty) then return nil end
	return math.floor(d.each * qty + 0.5)
end

local function GuessEach(id, qty, left)
	if not (id and qty and qty > 0 and AH and AH.CalculateCommodityDeposit) then return nil end
	if AH.GetItemCommodityStatus then
		local ok, status = pcall(AH.GetItemCommodityStatus, id)
		if not (ok and status == COMMODITY) then return nil end
	elseif qty < 2 then
		return nil
	end
	local index = 1
	while left and index < 3 and ns.DurationSeconds(index) < left do index = index + 1 end
	local ok, d = pcall(AH.CalculateCommodityDeposit, id, index, qty)
	return ok and type(d) == "number" and d / qty or nil
end

---------------------------------------------------------------------------
-- Your listings
---------------------------------------------------------------------------
local STATUS_SOLD = Enum and Enum.AuctionStatus and Enum.AuctionStatus.Sold or 1
-- When the game only gives a band for the time left: [band] = { at least, at most } seconds.
local BANDS = { [0] = { 0, 1800 }, [1] = { 1800, 7200 }, [2] = { 7200, 43200 }, [3] = { 43200, 172800 } }

-- Sold auctions wait in your list until their mail is sent, each with how many
-- sold and what they sold for in all (before the cut; a listing still for sale
-- gives the price of one instead). That fills in sales whose count wasn't known (part of a
-- stack), and adds ones FireAuction didn't see. Each row is used once.
local function ReadSold(c, rows, now, house)
	for _, r in ipairs(rows) do
		local used
		for _, s in ipairs(c.sales) do
			if s.soldKey == r.key then used = s break end
		end
		if used then
			-- Read before its deposit was known.
			local back = not used.exact and used.net and not used.back and Back(c, r.auction, r.qty)
			if back then used.back, used.net = back, used.net + back end
		else
			-- The sale it belongs to: one with the count unknown at that price,
			-- then the same count, then any with the count unknown.
			local match
			for pass = 1, 3 do
				for _, s in ipairs(c.sales) do
					if not s.soldKey and not s.inMail and ((r.name and s.name == r.name) or (r.id and s.id == r.id))
						and ((pass == 1 and s.part and s.unit and r.total and s.unit * r.qty == r.total)
							or (pass == 2 and s.qty == r.qty)
							or (pass == 3 and s.part)) then
						match = s
						break
					end
				end
				if match then break end
			end
			local s = match or { name = r.name, t = now, fromRow = true }
			if not match then c.sales[#c.sales + 1] = s end
			s.name, s.link, s.id = s.name or r.name, GoodLink(s.link) or r.link, s.id or r.id
			s.qty, s.part, s.soldKey, s.house = r.qty, nil, r.key, house
			if r.total and r.total > 0 then
				s.unit = math.floor(r.total / r.qty + 0.5)
				s.gross = r.total
				s.back = Back(c, r.auction, r.qty)
				s.net = math.floor(r.total * (1 - ns.Cut(house))) + (s.back or 0)
			end
			ns.Debug(("sold row: %s x%s %s"):format(tostring(r.name or ("item " .. tostring(r.id))), tostring(r.qty),
				match and "(filled in a sale)" or "(new sale)"))
		end
	end
end

local function ReadOwned()
	local c = Char()
	if not (c and AH and AH.GetNumOwnedAuctions and AH.GetOwnedAuctionInfo) then return end
	local house = ns.house or "faction"
	local now = ns.Now()
	local fresh, sold = {}, {}
	for i = 1, AH.GetNumOwnedAuctions() or 0 do
		local ok, a = pcall(AH.GetOwnedAuctionInfo, i)
		if ok and a and a.auctionID and a.status == STATUS_SOLD then
			local id = a.itemKey and a.itemKey.itemID
			local link = a.itemLink
			local qty = a.quantity or 1
			if not Back(c, a.auctionID, qty) then NoteDeposit(c, a.auctionID, GuessEach(id, qty)) end
			sold[#sold + 1] = {
				key = a.auctionID .. ":" .. qty, qty = qty, id = id, link = link, auction = a.auctionID,
				name = NameOf(link, id),
				total = (a.buyoutAmount and a.buyoutAmount > 0 and a.buyoutAmount) or a.bidAmount,
			}
		elseif ok and a and a.auctionID then
			local id = a.itemKey and a.itemKey.itemID
			local link = a.itemLink
			local entry = {
				name = NameOf(link, id),
				link = link, id = id, qty = a.quantity or 1,
				buyout = a.buyoutAmount, bid = a.bidAmount,
				hasBid = a.bidder ~= nil or nil, house = house, seen = now,
			}
			local band = BANDS[a.timeLeft]
			if a.timeLeftSeconds then
				entry.ends = now + a.timeLeftSeconds
			elseif band then
				entry.endsMin, entry.endsMax = now + band[1], now + band[2]
			end
			if not Back(c, a.auctionID, 1) then
				NoteDeposit(c, a.auctionID, GuessEach(id, entry.qty, a.timeLeftSeconds or (band and band[1])))
			end
			fresh[a.auctionID] = entry
		end
	end
	-- A partial list only adds; a full one replaces this auction house's
	-- listings (cancelled ones go). The other house's are kept.
	local full = not AH.HasFullOwnedAuctionResults or AH.HasFullOwnedAuctionResults()
	if full then
		for k, v in pairs(c.owned) do
			if (v.house or "faction") == house then c.owned[k] = nil end
		end
	end
	for k, v in pairs(fresh) do c.owned[k] = v end
	for k, d in pairs(c.deposits or {}) do
		if now - (d.at or 0) > DEPOSIT_KEEP then c.deposits[k] = nil end
	end
	ReadSold(c, sold, now, house)
	-- A sale from here with no Sold row left: its mail has been sent.
	if full then
		local rows = {}
		for _, r in ipairs(sold) do rows[r.key] = true end
		for _, s in ipairs(c.sales) do
			if (s.house == house or (not s.house and s.soldKey)) and not s.inMail and not s.delivered and now - (s.t or now) > 60
				and not (s.soldKey and rows[s.soldKey]) then
				s.delivered = true
			end
		end
	end
	local n = 0
	for _ in pairs(c.owned) do n = n + 1 end
	ns.Debug(("your auctions: %d listed"):format(n))
end
ns.On("OWNED_AUCTIONS_UPDATED", ReadOwned)

-- urgent: needed now (a seed's ID, for Cancel); otherwise it waits until
-- you're off a Quick buy page, so it can't hold up a purchase.
local queryPending, queryUrgent = false, false
local function QueryOwned(delay, urgent)
	if urgent then queryUrgent = true end
	if queryPending or not (AH and AH.QueryOwnedAuctions) then return end
	queryPending = true
	C_Timer.After(delay, function()
		queryPending = false
		local QB = ns.QuickBuy
		-- Never while a quick buy goes through: it could crowd out the purchase.
		if QB and ((QB.Busy and QB.Busy()) or (not queryUrgent and QB.Item and QB.Item())) then return QueryOwned(1) end
		queryUrgent = false
		if ns.atAH then pcall(AH.QueryOwnedAuctions, {}) end
	end)
end
Sales.QueryOwned = QueryOwned
ns.On("AUCTION_HOUSE_SHOW", function() QueryOwned(2) end)
ns.On("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", function(kind)
	if AUCTIONEER and kind == AUCTIONEER then QueryOwned(2) end
end)
-- What you just posted, so a listing is remembered even if you close the
-- auction house before it's listed for you again.
local lastPost
local function Posted(item, duration, quantity, unit, commodity)
	lastPost = nil
	local ok, id, link = pcall(function()
		return C_Item.GetItemID(item), C_Item.GetItemLink(item)
	end)
	if not (ok and id and quantity and unit) then return end
	local okD, deposit
	if commodity then
		okD, deposit = pcall(AH.CalculateCommodityDeposit, id, duration, quantity)
	elseif AH.CalculateItemDeposit then
		okD, deposit = pcall(AH.CalculateItemDeposit, item, duration, quantity)
	end
	if ns.Archive then ns.SafeCall(ns.Archive.Event, "post", id, quantity, unit, ns.house, ns.DurationSeconds(duration)) end
	lastPost = { id = id, link = link, qty = quantity, buyout = unit, length = ns.DurationSeconds(duration), at = ns.Now(),
		each = okD and type(deposit) == "number" and quantity > 0 and deposit / quantity or nil }
end
if AH and hooksecurefunc then
	if AH.PostCommodity then
		hooksecurefunc(AH, "PostCommodity", function(item, duration, quantity, unitPrice)
			Posted(item, duration, quantity, unitPrice, true)
			-- Read your auctions again shortly: the game doesn't always say
			-- the auction was created (AUCTION_HOUSE_AUCTION_CREATED, below).
			QueryOwned(2)
		end)
	end
	if AH.ConfirmPostCommodity then
		hooksecurefunc(AH, "ConfirmPostCommodity", function() QueryOwned(2) end)
	end
	if AH.PostItem then
		hooksecurefunc(AH, "PostItem", function(item, duration, quantity, bid, buyout)
			Posted(item, duration, quantity, (buyout and buyout > 0 and buyout) or bid)
			QueryOwned(2)
		end)
	end
end

ns.On("AUCTION_HOUSE_AUCTION_CREATED", function(auctionID)
	local c, p = Char(), lastPost
	lastPost = nil
	if c and auctionID and p and ns.Now() - p.at < 60 then NoteDeposit(c, auctionID, p.each) end
	if c and auctionID and p and not c.owned[auctionID] and ns.Now() - p.at < 60 then
		local now = ns.Now()
		c.owned[auctionID] = {
			name = NameOf(p.link, p.id), link = p.link, id = p.id,
			qty = p.qty, buyout = p.buyout, house = ns.house or "faction", seen = now,
			ends = p.length and now + p.length,
		}
	end
	QueryOwned(1)
end)
-- What sold and what you cancelled, when and how many (Volume.lua checks its
-- estimate against these): c.soldLog / c.cancelLog = { { t, qty, name }, ... },
-- the last two weeks.
local LOG_KEEP = 14 * 86400
function Sales.Log(c, which, t, qty, name)
	if not (t and qty and qty > 0 and name) then return end
	local log = c[which] or {}
	c[which] = log
	local now = ns.Now()
	for i = #log, 1, -1 do
		if now - log[i][1] > LOG_KEEP then table.remove(log, i) end
	end
	log[#log + 1] = { t, qty, name }
end

ns.On("AUCTION_CANCELED", function(auctionID)
	local c = Char()
	local a = c and auctionID and c.owned[auctionID]
	-- Only yours: the game says "cancelled" when part of a listing sells, too.
	if a and ns.YouCancelled(auctionID) and not a.cancelLogged then
		a.cancelLogged = true
		Sales.Log(c, "cancelLog", ns.Now(), a.qty or 1, a.name)
		if ns.Archive then ns.SafeCall(ns.Archive.Event, "cancel", a.id or a.name, a.qty or 1, UnitPrice(a), a.house) end
	end
	QueryOwned(1)
end)

-- One of your listings by item name (for the chat message, which has no ID).
local function OwnedByName(c, name)
	local bestID, best
	for auctionID, a in pairs(c.owned) do
		if a.name == name then
			-- Buyers usually take the cheapest first.
			local price = (a.buyout and a.buyout > 0 and a.buyout) or math.huge
			local bestPrice = best and ((best.buyout and best.buyout > 0 and best.buyout) or math.huge)
			if not best or price < bestPrice then bestID, best = auctionID, a end
		end
	end
	return bestID, best
end

-- Seconds until it ends (at most, when only a band is known), and whether that's exact.
local function EndsIn(a, now)
	if a.ends then return a.ends - now, true end
	if a.endsMax then return a.endsMax - now, false end
	return nil
end

-- Your listings still for sale, soonest to end first. Ones past their end
-- have expired (back to you by mail) and are forgotten. Returns the list,
-- what they bring in if they sell (each after its auction house's cut), when
-- the auction house last showed them, and the deposits that come back.
function Sales.Listings()
	local c = Char()
	local list, total, seen, back = {}, 0, nil, 0
	if not c then return list, 0, nil, 0 end
	local now = ns.Now()
	for auctionID, a in pairs(c.owned) do
		local left = EndsIn(a, now)
		if left and left <= 0 then
			c.owned[auctionID] = nil
		else
			list[#list + 1] = a
			total = total + math.floor((ListingPrice(a) or 0) * (1 - ns.Cut(a.house or "faction")))
			back = back + (Back(c, auctionID, a.qty or 1) or 0)
			if a.seen and (not seen or a.seen < seen) then seen = a.seen end
		end
	end
	table.sort(list, function(a, b)
		local la, lb = EndsIn(a, now) or math.huge, EndsIn(b, now) or math.huge
		if la ~= lb then return la < lb end
		return (a.name or "") < (b.name or "")
	end)
	return list, total, seen, back
end

local function Duration(sec)
	if sec >= 3600 then
		local h = math.floor(sec / 3600)
		if h >= 10 then return h .. "h" end
		return ("%dh %dm"):format(h, math.floor(sec % 3600 / 60))
	elseif sec >= 60 then
		return math.floor(sec / 60) .. "m"
	end
	return "<1m"
end

local function ListingText(a)
	if (not a.name or a.name == "") and a.id then a.name = ItemName(a.id) end
	local text = GoodLink(a.link) or a.name or "?"
	if (a.qty or 1) > 1 then text = text .. " x" .. a.qty end
	if a.partSold then text = text .. " |cff999999(some sold)|r" end
	if a.house == "neutral" then text = text .. " |cff999999(" .. ns.HouseName("neutral") .. ")|r" end
	return text
end

local function ListingRight(a, now)
	local price = ListingPrice(a)
	local right = price and ns.Money(price) or "?"
	if a.hasBid then right = "|cff40ff40bid|r " .. right end
	local left, exact = EndsIn(a, now)
	if left then
		right = right .. " |cff999999" .. (exact and "" or "<") .. Duration(left) .. "|r"
	end
	return right
end

-- Returns what they'd bring in if all sold (after the cut, deposits back), or nil if nothing's listed.
function Sales.AddListings(tooltip, max)
	local list, total, _, back = Sales.Listings()
	local n = #list
	if n == 0 then return nil end
	local now = ns.Now()
	local net = total + back
	local partSold = false
	for _, a in ipairs(list) do if a.partSold then partSold = true end end
	tooltip:AddLine(" ")
	tooltip:AddDoubleLine(("Listed (%d)"):format(n), "time left", 1, 0.82, 0, 0.6, 0.6, 0.6)
	for i = 1, math.min(n, max or 10) do
		tooltip:AddDoubleLine("  " .. ListingText(list[i]), ListingRight(list[i], now), 1, 1, 1, 1, 1, 1)
	end
	if n > (max or 10) then tooltip:AddLine(("  ...and %d more (/fah auctions)"):format(n - (max or 10)), 0.7, 0.7, 0.7) end
	tooltip:AddDoubleLine("Total", (partSold and "up to " or "") .. ns.Money(net), 1, 0.82, 0, 1, 1, 1)
	return net
end

function Sales.PrintListings()
	local list, total, seen, back = Sales.Listings()
	if #list == 0 then
		ns.Print("you have nothing listed (as of your last visit to the auction house).")
		return
	end
	local now = ns.Now()
	ns.Print(("%d auction%s listed, %s if all sell%s:"):format(#list, #list == 1 and "" or "s",
		ns.Money(total + back),
		seen and (" |cff999999(as of the auction house " .. ns.TimeAgo(seen) .. ")|r") or ""))
	for _, a in ipairs(list) do
		print("  " .. ListingText(a) .. " - " .. ListingRight(a, now))
	end
end

---------------------------------------------------------------------------
-- What's owed
---------------------------------------------------------------------------
-- Returns the total copper owed (counting estimates), how many sales, whether
-- any price is unknown, and the sales (newest first).
function Sales.Owed()
	local c = Char()
	local list, total, unknown = {}, 0, false
	if not c then return 0, 0, false, list end
	for _, s in ipairs(c.sales) do
		list[#list + 1] = s
		if s.net then total = total + s.net else unknown = true end
	end
	table.sort(list, function(a, b) return (a.t or 0) > (b.t or 0) end)
	return total, #list, unknown, list
end

-- s.part: part of a stack sold, and only the mail will say how many ("x?").
-- A group (several sales) shows what's known: "x350+".
-- One saved with an empty name (a "[]" link, before the game had the item)
-- or none: named from its ID.
local function Rename(s)
	if (not s.name or s.name == "") and s.id then s.name = ItemName(s.id) end
end

local function SaleText(s)
	Rename(s)
	local text = GoodLink(s.link) or s.name or "?"
	if s.part then
		text = text .. ((s.qty or 0) > 0 and (" x" .. s.qty .. "+") or " x?")
	elseif (s.qty or 1) > 1 then
		text = text .. " x" .. s.qty
	end
	return text
end

-- What a sale's money column says: exact, estimated, or the price of one.
local function SaleMoney(s)
	if s.net then return (s.exact and "" or "~") .. ns.Money(s.net) end
	if s.unit then return ns.Money(s.unit) .. " each" end
	return "?"
end

-- Lines for a tooltip (or chat): each sale, then the total.
-- Sales of the same item as one line: the amounts added up (newest first).
local function Grouped(list)
	local groups, byName = {}, {}
	for _, s in ipairs(list) do
		Rename(s)
		local key = s.name or (s.id and ("item:" .. s.id)) or "?"
		local g = byName[key]
		if not g then
			g = { name = s.name, link = s.link, qty = 0, net = 0, known = true, exact = true, mailed = 0, sales = 0 }
			byName[key] = g
			groups[#groups + 1] = g
		end
		g.link = g.link or GoodLink(s.link)
		if s.part then
			g.part = true
			g.unit = g.unit or s.unit
		else
			g.qty = g.qty + (s.qty or 1)
		end
		g.sales = g.sales + 1
		if s.net then g.net = g.net + s.net else g.known = false end
		if not s.exact then g.exact = false end
		if s.inMail or s.delivered then g.mailed = g.mailed + 1 end
	end
	return groups
end

-- Returns the money owed and whether some of it is unknown, or nil if nothing's sold.
function Sales.AddLines(tooltip, max)
	local total, n, unknown, list = Sales.Owed()
	if n == 0 then return nil end
	local groups = Grouped(list)
	tooltip:AddLine(" ")
	tooltip:AddLine(("Sold (%d)"):format(n), 1, 0.82, 0)
	n = #groups
	for i = 1, math.min(n, max or 10) do
		local g = groups[i]
		local right
		if g.known then
			right = (g.exact and "" or "~") .. ns.Money(g.net)
		elseif g.net > 0 then
			right = "at least " .. ns.Money(g.net)
		elseif g.unit then
			right = ns.Money(g.unit) .. " each"
		else
			right = "?"
		end
		if g.mailed == 0 then
			right = "|cff999999(on its way)|r " .. right
		elseif g.mailed < g.sales then
			right = "|cff999999(some on its way)|r " .. right
		end
		tooltip:AddDoubleLine("  " .. SaleText(g), right, 1, 1, 1, 1, 1, 1)
	end
	if n > (max or 10) then tooltip:AddLine(("  ...and %d more"):format(n - (max or 10)), 0.7, 0.7, 0.7) end
	tooltip:AddDoubleLine("Total", (unknown and "at least " or "") .. ns.Money(total), 1, 0.82, 0, 1, 1, 1)
	return total, unknown
end

---------------------------------------------------------------------------
-- A sale
---------------------------------------------------------------------------
local function PlayCoin()
	pcall(PlaySound, SOUNDKIT and SOUNDKIT.LOOT_WINDOW_COIN_SOUND or 120, "Master")
end

local function Announce(s, test)
	if not (ns.db.announceSales or test) then return end
	local price = s.gross and ns.Money(s.gross) or s.unit and (ns.Money(s.unit) .. " each") or "an unknown price"
	local name = s.name or "?"
	local q = s.id and C_Item and C_Item.GetItemQualityByID and C_Item.GetItemQualityByID(s.id)
	local c = q and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
	if c and c.hex then name = c.hex .. name .. "|r" end
	if (s.qty or 1) > 1 then name = name .. " x" .. s.qty end
	local big = ("Sold: %s for %s"):format(name, price)
	if RaidNotice_AddMessage and RaidWarningFrame then
		RaidNotice_AddMessage(RaidWarningFrame, big, { r = 1, g = 0.82, b = 0 })
	elseif UIErrorsFrame then
		UIErrorsFrame:AddMessage(big, 1, 0.82, 0)
	end
	PlayCoin()
	if test then
		ns.Print(("|cff40ff40Sold|r %s for %s. |cff999999(a test - nothing was recorded)|r"):format(SaleText(s), price))
		return
	end
	local total, _, unknown = Sales.Owed()
	ns.Print(("|cff40ff40Sold|r %s for %s. Owed to you in all: %s%s"):format(SaleText(s), price,
		unknown and "at least " or "", ns.Money(total)))
end

-- A stack can sell a few at a time, and neither the notice nor the chat
-- message says how many: the sale gets the price of one (the mail fills in
-- the rest), and the listing is kept for the next part.
local function Sold(name, auctionID, auction)
	-- A seed (Seed.lua) counts toward its purchase session.
	if ns.Seed and ns.Seed.Sold then ns.SafeCall(ns.Seed.Sold, (auction and auction.name) or name, auctionID) end
	local c = Char()
	if not c then return end
	local s = { name = name, t = ns.Now() }
	local unit = auction and UnitPrice(auction)
	local stack = auction and (auction.qty or 1) > 1
	if auction then s.name = auction.name or name end
	-- Its Sold row may have been read first (the listing is gone by then):
	-- that's this sale, not another.
	for _, r in ipairs(c.sales) do
		Rename(r)
		local same = r.name == s.name or (auction and auction.id and r.id == auction.id)
		if r.fromRow and not r.noticed and same and s.t - (r.t or 0) < 600
			and (not auction or (stack and r.unit == unit) or (not stack and r.qty == 1)) then
			r.noticed = true
			if stack then auction.partSold = true elseif auctionID then c.owned[auctionID] = nil end
			Announce(r)
			return
		end
	end
	if auction then
		s.link, s.id, s.house = auction.link, auction.id, auction.house
		if stack then
			s.part, s.auction = true, auctionID
			if unit and unit > 0 then s.unit = unit end
			auction.partSold = true
		else
			if auctionID then c.owned[auctionID] = nil end
			s.qty = 1
			if unit and unit > 0 then
				s.gross = unit
				s.back = Back(c, auctionID, 1)
				s.net = math.floor(unit * (1 - ns.Cut(s.house or "faction"))) + (s.back or 0)
			end
		end
	end
	c.sales[#c.sales + 1] = s
	Announce(s)
end

-- The notice with the auction's ID; the chat message waits a moment to see
-- whether one came (both arrive for the same sale).
local noticed = {} -- [name] = notices not yet paired with a chat message

ns.On("AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION", function(kind, text, auctionID)
	local c = Char()
	if not c then return end
	if kind == EXPIRED then
		local a = auctionID and c.owned[auctionID]
		if a and ns.Archive then ns.SafeCall(ns.Archive.Event, "expire", a.id or a.name, a.qty or 1, UnitPrice(a), a.house) end
		if auctionID then c.owned[auctionID] = nil end
		return
	end
	if kind ~= SOLD then return end
	local a = auctionID and c.owned[auctionID]
	local name = (a and a.name) or text
	noticed[name] = (noticed[name] or 0) + 1
	if text and text ~= name then noticed[text] = (noticed[text] or 0) + 1 end
	ns.Debug(("sold notice: %s (auction %s, %s)"):format(tostring(text), tostring(auctionID), a and "price known" or "price unknown"))
	Sold(name, a and auctionID, a)
end)

local soldPattern
if ERR_AUCTION_SOLD_S then
	soldPattern = "^" .. ERR_AUCTION_SOLD_S:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1"):gsub("%%%%s", "(.+)") .. "$"
end

ns.On("CHAT_MSG_SYSTEM", function(msg)
	if not (soldPattern and type(msg) == "string") then return end
	local name = msg:match(soldPattern)
	if not name then return end
	C_Timer.After(1, function()
		if (noticed[name] or 0) > 0 then
			noticed[name] = noticed[name] - 1
			return
		end
		local c = Char()
		if not c then return end
		local auctionID, a = OwnedByName(c, name)
		ns.Debug("sold message: " .. name .. (a and " (price known)" or " (price unknown)"))
		ns.SafeCall(Sold, name, auctionID, a)
	end)
end)

---------------------------------------------------------------------------
-- The mailbox
---------------------------------------------------------------------------
local atMailbox = false

-- Once the mail says how many of a stack sold, that many come off its listing
-- (unless the auction house has listed it for you since, already without them).
local function Shrink(c, s)
	if s.shrunk or not s.qty then return end
	local auctionID, a = s.auction, s.auction and c.owned[s.auction]
	if not a then
		for k, o in pairs(c.owned) do
			if o.partSold and o.name == s.name and UnitPrice(o) == s.unit then auctionID, a = k, o break end
		end
	end
	if not a or (s.t or 0) <= (a.seen or 0) then return end
	s.shrunk = true
	a.qty = (a.qty or 1) - s.qty
	if a.qty <= 0 then c.owned[auctionID] = nil end
end

-- The first unused entry for this sale: same item, and the same amount (or,
-- for part of a stack, the same price each) when known.
local function Take(list, s)
	local fallback
	for _, m in ipairs(list) do
		if not m.used and m.name == s.name then
			local same
			if s.qty and m.qty then
				same = m.qty == s.qty
			elseif s.part and s.unit and m.gross and (m.qty or 0) > 0 then
				same = m.gross == s.unit * m.qty
			else
				same = true
			end
			if same then
				m.used = true
				return m
			end
			fallback = fallback or m
		end
	end
	if fallback then fallback.used = true end
	return fallback
end

-- A mail subject pattern from a global like "Auction successful: %s": the
-- item, and its count if it ends in " (20)".
local function SubjectPattern(global, fallback)
	local text = type(global) == "string" and global or fallback
	return "^" .. text:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1"):gsub("%%%%s", "(.+)") .. "$"
end
local SOLD_SUBJECT = SubjectPattern(AUCTION_SOLD_MAIL_SUBJECT, "Auction successful: %s")
local PENDING_SUBJECT = SubjectPattern(AUCTION_INVOICE_MAIL_SUBJECT, "Sale Pending: %s")
local function SubjectItem(subject, pattern)
	local item = type(subject) == "string" and subject:match(pattern)
	if not item then return nil end
	local name, count = item:match("^(.-) %((%d+)%)$")
	if name then return name, tonumber(count) end
	return item, nil
end

-- The sale mails: the invoice when the game gives one (only once a mail has
-- been opened, it seems), else the subject ("Auction successful: Silk Cloth
-- (20)") and the money attached.
local function ReadInbox()
	local c = Char()
	if not (c and GetInboxNumItems and GetInboxHeaderInfo) then return end
	local shown, total = GetInboxNumItems()
	shown = shown or 0
	local complete = (total or shown) <= shown -- every mail is shown (no more than 50)
	local mails, pending = {}, {}
	for i = 1, shown do
		local _, _, _, subject, money = GetInboxHeaderInfo(i)
		local kind, itemName, bid, count
		if GetInboxInvoiceInfo then
			local ok, k, n, _, b, _, _, _, _, _, _, q = pcall(GetInboxInvoiceInfo, i)
			if ok then kind, itemName, bid, count = k, n, b, q end
		end
		if not itemName then
			local name, q = SubjectItem(subject, SOLD_SUBJECT)
			if name then
				kind, itemName, count = "seller", name, q
			else
				name, q = SubjectItem(subject, PENDING_SUBJECT)
				if name then kind, itemName, count = "seller_temp_invoice", name, q end
			end
		end
		ns.Debug(("mail %d: %s - %s, %s"):format(i, tostring(subject), tostring(kind), tostring(money)))
		if kind == "seller" and itemName then
			if money and money > 0 then
				mails[#mails + 1] = { name = itemName, money = money, gross = bid, qty = count }
			end
		elseif kind == "seller_temp_invoice" and itemName then
			pending[#pending + 1] = { name = itemName, qty = count }
		end
	end

	local keep, now = {}, ns.Now()
	for _, s in ipairs(c.sales) do
		local m = Take(mails, s)
		if m then
			s.net, s.exact, s.inMail = m.money, true, true
			if m.gross and m.gross > 0 then s.gross = m.gross end
			if m.qty and m.qty > 0 then
				local part = s.part
				s.qty, s.part = m.qty, nil
				if part then Shrink(c, s) end
			end
			if s.qty and s.t and not s.logged then
				s.logged = true
				Sales.Log(c, "soldLog", s.t, s.qty, s.name)
				if ns.Archive then
					ns.SafeCall(ns.Archive.Event, "sold", s.id or s.name, s.qty, s.gross and s.gross / s.qty, s.house, nil, s.t)
				end
			end
			keep[#keep + 1] = s
		elseif s.inMail or s.delivered then
			-- It was here (or was sent), and now it's gone: you took the money.
			if not complete then
				keep[#keep + 1] = s
			elseif s.qty and s.t and not s.part and not s.logged then
				-- Its mail was never read here: the sale still goes in the logs.
				s.logged = true
				Sales.Log(c, "soldLog", s.t, s.qty, s.name)
				if ns.Archive then
					ns.SafeCall(ns.Archive.Event, "sold", s.id or s.name, s.qty, s.gross and s.gross / s.qty, s.house, nil, s.t)
				end
			end
		elseif Take(pending, s) or now - (s.t or 0) < DELIVERY_GRACE or not complete then
			keep[#keep + 1] = s -- not delivered yet
		end
	end
	-- Sales FireAuction didn't see (sold while you were offline).
	for _, m in ipairs(mails) do
		if not m.used then
			keep[#keep + 1] = { name = m.name, qty = m.qty, gross = m.gross, net = m.money,
				exact = true, inMail = true, t = now, logged = true }
			if m.qty and m.qty > 0 then
				Sales.Log(c, "soldLog", now, m.qty, m.name)
				if ns.Archive then
					ns.SafeCall(ns.Archive.Event, "sold", m.name, m.qty, m.gross and m.gross / m.qty, nil, nil, now)
				end
			end
		end
	end
	ns.Debug(("inbox: %d shown of %s, sales %d -> %d"):format(shown, tostring(total), #c.sales, #keep))
	c.sales = keep
end

local inboxPending = false
ns.On("MAIL_INBOX_UPDATE", function()
	if not atMailbox or inboxPending then return end
	inboxPending = true
	C_Timer.After(0.2, function()
		inboxPending = false
		if atMailbox then ns.SafeCall(ReadInbox) end
	end)
end)
-- Read once the mail has loaded (MAIL_INBOX_UPDATE), not on opening: the
-- list can still be empty then.
local function MailOpened() atMailbox = true end
local function MailClosed()
	if atMailbox then ns.SafeCall(ReadInbox) end
	atMailbox = false
end
ns.On("MAIL_SHOW", MailOpened)
ns.On("MAIL_CLOSED", MailClosed)
-- The newer way the game says it (in case the old events don't come).
local MAILBOX = Enum and Enum.PlayerInteractionType and Enum.PlayerInteractionType.MailInfo
if MAILBOX then
	ns.On("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", function(kind) if kind == MAILBOX then MailOpened() end end)
	ns.On("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", function(kind) if kind == MAILBOX then MailClosed() end end)
end

---------------------------------------------------------------------------
-- /fah testsale: what the announcement looks like (nothing is recorded)
---------------------------------------------------------------------------
function Sales.Test()
	local id = 4306 -- Silk Cloth
	local name = ItemName(id) or "Silk Cloth"
	local GetInfo = C_Item and C_Item.GetItemInfo or GetItemInfo
	local link = GetInfo and select(2, GetInfo(id))
	Announce({ name = name, link = link, id = id, qty = 20, gross = 40000 }, true)
end

---------------------------------------------------------------------------
-- /fah sales
---------------------------------------------------------------------------
function Sales.Print()
	local total, n, unknown, list = Sales.Owed()
	if n == 0 then
		ns.Print("no money owed to you from sales.")
		return
	end
	ns.Print(("%d sale%s to collect from the mailbox, %s%s:"):format(n, n == 1 and "" or "s",
		unknown and "at least " or "", ns.Money(total)))
	for _, s in ipairs(list) do
		print(("  %s - %s%s%s"):format(SaleText(s), SaleMoney(s),
			(s.inMail or s.delivered) and "" or " (on its way)", " |cff999999" .. ns.TimeAgo(s.t) .. "|r"))
	end
end
