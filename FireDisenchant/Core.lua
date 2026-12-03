-- What an item disenchants for: the materials it gives on average (Table.lua,
-- refined by your own disenchants - Learn.lua) at FireAuction's market
-- prices, after the auction house's cut. Shown in item tooltips, and as a
-- "Disenchant" sort in FireAuction's price window: gear listed for less than
-- that, most profit first.
local ADDON, ns = ...

local PRIOR = 50 -- the table counts as this many disenchants against your own (one lucky Nexus Crystal shouldn't swing it)
local MIN_PROFIT = 100 -- 1s: less isn't worth buying for

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
local frame = CreateFrame("Frame")
local handlers = {}
function ns.On(event, fn)
	if not handlers[event] then
		handlers[event] = {}
		pcall(frame.RegisterEvent, frame, event)
	end
	table.insert(handlers[event], fn)
end
frame:SetScript("OnEvent", function(_, event, ...)
	for _, fn in ipairs(handlers[event]) do
		local ok, err = pcall(fn, ...)
		if not ok then ns.Print("|cffff4040error:|r " .. tostring(err)) end
	end
end)

function ns.Print(msg)
	print("|cffa335eeFireDisenchant|r: " .. msg)
end

function ns.Money(copper)
	return FireAuction and FireAuction.Money and FireAuction.Money(copper) or tostring(math.floor(copper + 0.5))
end

---------------------------------------------------------------------------
-- Which items disenchant: green and blue armor and weapons, not shirts or
-- tabards. kind: "armor" / "weapon" for greens, "rare" for blues.
---------------------------------------------------------------------------
local WEAPON = Enum and Enum.ItemClass and Enum.ItemClass.Weapon or 2
local ARMOR = Enum and Enum.ItemClass and Enum.ItemClass.Armor or 4
local SKIP_SLOT = { INVTYPE_BODY = true, INVTYPE_TABARD = true, [""] = true }

local GetItemInfo = C_Item and C_Item.GetItemInfo or GetItemInfo
local GetItemInfoInstant = C_Item and C_Item.GetItemInfoInstant or GetItemInfoInstant

local kinds = {} -- itemID -> { kind, itemLevel, requiredLevel }, or false

-- kind, item level, required level; nil if it doesn't disenchant (or the
-- game hasn't sent the item yet).
function ns.Kind(itemID)
	local k = kinds[itemID]
	if k == nil then
		local _, _, _, slot, _, classID = GetItemInfoInstant(itemID)
		if classID ~= WEAPON and classID ~= ARMOR or SKIP_SLOT[slot or ""] then
			kinds[itemID] = false
			return nil
		end
		local name, _, quality, itemLevel, requiredLevel = GetItemInfo(itemID)
		if not name then return nil end -- asked for; known next time
		local kind = quality == 3 and "rare" or quality == 2 and (classID == WEAPON and "weapon" or "armor") or nil
		k = kind and itemLevel and { kind, itemLevel, requiredLevel or 0 } or false
		kinds[itemID] = k
	end
	if not k then return nil end
	return k[1], k[2], k[3]
end

---------------------------------------------------------------------------
-- What a disenchant gives
---------------------------------------------------------------------------
local expected, expectedFor = {}, nil -- band -> { [itemID] = average count }, for ns.version

-- The table's average count of each output: { [itemID] = count }.
function ns.TableCounts(band)
	local counts = {}
	for _, o in ipairs(band.outputs) do
		counts[o[2]] = (counts[o[2]] or 0) + o[1] * (o[3] + o[4]) / 2
	end
	return counts
end

-- The average count of each output per disenchant: the table's, moved
-- towards what your own disenchants in the band gave. Also how many those were.
function ns.Expected(kind, band)
	if expectedFor ~= ns.version then expected, expectedFor = {}, ns.version end
	local e = expected[band]
	if not e then
		local counts = ns.TableCounts(band)
		local n, totals = ns.Seen(kind, band.low, band.high)
		if n > 0 then
			for id, c in pairs(counts) do counts[id] = c * PRIOR end
			for id, t in pairs(totals) do counts[id] = (counts[id] or 0) + t end
			for id, c in pairs(counts) do counts[id] = c / (PRIOR + n) end
		end
		e = { counts = counts, n = n }
		expected[band] = e
	end
	return e.counts, e.n
end

-- What { [itemID] = count } sells for, after the auction house's cut; nil if
-- none of it has a price.
function ns.Worth(counts, house)
	local total, priced = 0, false
	for id, c in pairs(counts) do
		local market = FireAuction.Price(id, house)
		if market then total, priced = total + market * c, true end
	end
	if not priced then return nil end
	return total * (1 - FireAuction.Cut(house))
end

-- What one of itemID disenchants for (copper), or nil.
function ns.Value(itemID, house)
	local kind, itemLevel = ns.Kind(itemID)
	local band = kind and ns.Band(kind, itemLevel)
	if not band then return nil end
	return ns.Worth((ns.Expected(kind, band)), house)
end

---------------------------------------------------------------------------
-- Tooltips
---------------------------------------------------------------------------
local function DropName(id)
	local name = GetItemInfo(id)
	if not name and C_Item and C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, id) end
	local quality = C_Item and C_Item.GetItemQualityByID and C_Item.GetItemQualityByID(id)
	local c = quality and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality]
	name = name or ("item " .. id)
	return c and c.hex and (c.hex .. name .. "|r") or name
end

local function Chance(p)
	local pct = p * 100
	local whole = math.floor(pct + 0.5)
	if math.abs(pct - whole) > 0.05 then return ("%.1f%%"):format(pct) end -- 0.5%, 99.5%
	return ("%d%%"):format(whole)
end

-- "Disenchant  6g 04s", then each drop the table has: chance, how many,
-- and what that many sells for on average.
local function AddLine(tooltip, itemID)
	if not itemID or not (tooltip == GameTooltip or tooltip == ItemRefTooltip) then return end
	local value = ns.Value(itemID)
	if not value then return end
	tooltip:AddDoubleLine("Disenchant", ns.Money(value), 1, 0.82, 0, 1, 1, 1)
	local kind, itemLevel = ns.Kind(itemID)
	local band = ns.Band(kind, itemLevel)
	local drops = {}
	for _, o in ipairs(band.outputs) do drops[#drops + 1] = o end
	table.sort(drops, function(a, b) return a[1] > b[1] end)
	local cut = 1 - FireAuction.Cut()
	for _, o in ipairs(drops) do
		local chance, id, fewest, most = o[1], o[2], o[3], o[4]
		local count = fewest == most and "" or (fewest .. "-" .. most .. " ")
		if fewest == most and fewest > 1 then count = fewest .. " " end
		local market = FireAuction.Price(id)
		local right = market and ns.Money(market * (fewest + most) / 2 * cut) or "|cff999999no price|r"
		tooltip:AddDoubleLine(("   |cff999999%s|r  %s%s"):format(Chance(chance), count, DropName(id)), right,
			0.8, 0.8, 0.8, 0.8, 0.8, 0.8)
	end
end

local function SafeAddLine(tooltip, itemID)
	local ok, err = pcall(AddLine, tooltip, itemID)
	if not ok then ns.Print("|cffff4040error:|r " .. tostring(err)) end
end

if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum.TooltipDataType then
	TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
		SafeAddLine(tooltip, data and data.id)
	end)
else
	for _, tooltip in ipairs({ GameTooltip, ItemRefTooltip }) do
		tooltip:HookScript("OnTooltipSetItem", function(self)
			local _, link = self:GetItem()
			SafeAddLine(self, link and tonumber(link:match("item:(%d+)")))
		end)
	end
end

---------------------------------------------------------------------------
-- The price window's "Disenchant" sort: gear listed under what it
-- disenchants for, by profit.
---------------------------------------------------------------------------
-- key: the price window's (a random-suffix item's suffix has its own: its
-- price by the key, what it disenchants into by its item ID).
local function ItemID(key)
	return FireAuction.ItemID and FireAuction.ItemID(key) or key
end

local function Profit(key, house)
	local itemID = ItemID(key)
	if not ns.Kind(itemID) then return nil end
	local _, lowest, listed = FireAuction.Price(key, house)
	if not lowest or listed == 0 then return nil end
	local value = ns.Value(itemID, house)
	return value and value - lowest, value
end

if FireAuction and FireAuction.AddSort then
	FireAuction.AddSort({
		key = "disenchant",
		label = "Disenchant",
		help = "gear listed for less than it disenchants for, by profit.",
		empty = "No gear listed under its disenchant value.",
		value = function(key, house)
			local profit = Profit(key, house)
			return profit and profit >= MIN_PROFIT and profit or nil
		end,
		detail = function(key, house)
			local value = ns.Value(ItemID(key), house)
			if not value then return nil end
			local profit = Profit(key, house)
			if profit and profit > 0 then
				return ("Disenchant: %s   Profit: %s"):format(ns.Money(value), ns.Money(profit))
			end
			return "Disenchant: " .. ns.Money(value)
		end,
	})
end
