-- For other addons (FireDisenchant), next to Crafting.lua's ItemCost/Money.
-- house: "faction" or "neutral"; nil = the auction house you're at (your
-- faction's when you aren't at one).
--   FireAuction.Price(item, house) - market price (copper each), lowest
--     buyout, how many were listed at the last scan, when it was last seen;
--     nil without a price. item: an item link (a random-suffix item's
--     suffix has its own price: "of the Monkey"), an itemID, or a key from
--     the price window (AddSort's value/detail get those)
--   FireAuction.ItemID(key) - the item ID of a price window key
--   FireAuction.Cut(house) - the auction house's cut of a sale (0.05, 0.15)
--   FireAuction.AddSort(sort) - a sort for the price window (Window.AddSort)
local _, ns = ...

FireAuction = FireAuction or {}

function FireAuction.Price(item, house)
	if type(item) == "string" then item = ns.Data.KeyFromLink(item) end
	local rec = ns.db and type(item) == "number" and ns.Data.Get(item, house)
	local market = ns.Data.Market(rec)
	if not market then return nil end
	return market, rec.p or market, rec.q or 0, rec.s
end

function FireAuction.ItemID(key)
	return type(key) == "number" and ns.Data.ItemID(key) or key
end

function FireAuction.Cut(house)
	return ns.Cut(house)
end

function FireAuction.AddSort(sort)
	ns.Window.AddSort(sort)
end
