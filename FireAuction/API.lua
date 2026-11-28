-- For other addons (FireDisenchant), next to Crafting.lua's ItemCost/Money.
-- house: "faction" or "neutral"; nil = the auction house you're at (your
-- faction's when you aren't at one).
--   FireAuction.Price(itemID, house) - market price (copper each), lowest
--     buyout, how many were listed at the last scan, when it was last seen;
--     nil without a price
--   FireAuction.Cut(house) - the auction house's cut of a sale (0.05, 0.15)
--   FireAuction.AddSort(sort) - a sort for the price window (Window.AddSort)
local _, ns = ...

FireAuction = FireAuction or {}

function FireAuction.Price(itemID, house)
	local rec = ns.db and itemID and ns.Data.Get(itemID, house)
	local market = ns.Data.Market(rec)
	if not market then return nil end
	return market, rec.p or market, rec.q or 0, rec.s
end

function FireAuction.Cut(house)
	return ns.Cut(house)
end

function FireAuction.AddSort(sort)
	ns.Window.AddSort(sort)
end
