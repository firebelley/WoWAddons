-- Hovering a herb or vein in the world: what it sells for, then each thing
-- it gives - chance, how many, and what that sells for.
--   Rich Thorium Vein
--   Sells for                 60s
--      100%  Thorium Ore       28s
--       40%  2 Dense Stone      9s
--        3%  Arcane Crystal  9g 50s
-- (Not on the minimap: Forever keeps the minimap's hover text secret from
-- addons, so they can't tell which node a dot is.)
local _, ns = ...

local function Chance(p)
	local pct = p * 100
	local whole = math.floor(pct + 0.5)
	if pct < 9.95 and math.abs(pct - whole) > 0.05 then return ("%.1f%%"):format(pct) end -- 0.5%, 2.4%
	return ("%d%%"):format(whole)
end

local function Count(c)
	local rounded = math.floor(c * 10 + 0.5) / 10
	if rounded <= 1 then return "" end
	if rounded == math.floor(rounded) then return ("%d "):format(rounded) end
	return ("%.1f "):format(rounded)
end

local function Colored(id)
	local name = ns.ItemName(id)
	local quality = C_Item and C_Item.GetItemQualityByID and C_Item.GetItemQualityByID(id)
	local c = quality and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality]
	return c and c.hex and (c.hex .. name .. "|r") or name
end

local function AddNode(tooltip, name)
	local d = ns.Drops(name)
	if not d then return false end
	local prices = ns.HasPrices()
	local value = prices and ns.Value(name)
	if value then tooltip:AddDoubleLine("Sells for", ns.Money(value), 1, 0.82, 0, 1, 1, 1) end
	local cut = ns.AfterCut()
	for _, drop in ipairs(d.drops) do
		local right = ""
		if prices then
			local price = ns.Price(drop.id)
			right = price and ns.Money(price * drop.count * cut) or "|cff999999no price|r"
		end
		tooltip:AddDoubleLine(("   |cff999999%s|r  %s%s"):format(Chance(drop.chance), Count(drop.count), Colored(drop.id)),
			right, 0.8, 0.8, 0.8, 0.8, 0.8, 0.8)
	end
	return true
end

-- What the tooltip's first line says, as plain text; "(secret)" when the
-- game hides it from addons.
local function FirstLine(text)
	if ns.IsSecret(text) then return nil, "(secret)" end
	if type(text) ~= "string" then return nil, nil end
	return ns.NodeName(text), text
end

local shown -- /fg debug: the last text said in chat

local function Debug(text)
	if ns.debug and text and text ~= shown then
		shown = text
		ns.Print("world tooltip: " .. text:gsub("|", "||"))
	end
end

local done -- this tooltip already has our lines

local function Add(tooltip, text)
	local name, said = FirstLine(text)
	Debug(said)
	if not name then return end
	done = true
	if AddNode(tooltip, name) then tooltip:Show() end
end

-- The game's tooltip data for a world object.
local function OnPostCall(tooltip, data)
	if tooltip ~= GameTooltip then return end
	local line = data and data.lines and data.lines[1]
	Add(tooltip, line and line.leftText)
end

-- Or after the game sets the world tooltip, read off the tooltip itself.
local function OnSet(tooltip)
	if done then
		done = false
		return
	end
	if tooltip:NumLines() < 1 then return end
	Add(tooltip, GameTooltipTextLeft1:GetText())
	done = false
end

local function Safe(fn)
	return function(...)
		local ok, err = pcall(fn, ...)
		if not ok then ns.Error(err) end
	end
end

if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum.TooltipDataType
	and Enum.TooltipDataType.Object then
	TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Object, Safe(OnPostCall))
end
if GameTooltip.SetWorldCursor then
	hooksecurefunc(GameTooltip, "SetWorldCursor", Safe(OnSet))
end
