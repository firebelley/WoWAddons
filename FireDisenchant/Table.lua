-- What disenchanting gives, by item level (the Classic tables): per band,
-- { chance, itemID, fewest, most }. Each count from fewest to most is
-- equally likely. Your own disenchants refine these (Learn.lua).
--
-- Sources: warcraft.wiki.gg "Disenchanting tables" (item level, with
-- chances); wow-professions.com's WoW Forever guide has the same outputs
-- banded by required level (about 5 under the item level for greens).
local _, ns = ...

local STRANGE, SOUL, VISION, DREAM, ILLUSION = 10940, 11083, 11137, 11176, 16204
local LMAGIC, GMAGIC, LASTRAL, GASTRAL = 10938, 10939, 10998, 11082
local LMYSTIC, GMYSTIC, LNETHER, GNETHER, LETERNAL, GETERNAL = 11134, 11135, 11174, 11175, 16202, 16203
local SGLIMMER, LGLIMMER, SGLOW, LGLOW = 10978, 11084, 11138, 11139
local SRADIANT, LRADIANT, SBRILLIANT, LBRILLIANT, NEXUS = 11177, 11178, 14343, 14344, 20725

-- Greens: { low, high, dust, fewest, most, essence, fewest, most, shard,
-- armor's dust/essence/shard chances, weapons' }.
local GREEN = {
	{ 5, 15, STRANGE, 1, 2, LMAGIC, 1, 2, nil, { 0.80, 0.20, 0 }, { 0.20, 0.80, 0 } },
	{ 16, 20, STRANGE, 2, 3, GMAGIC, 1, 2, SGLIMMER, { 0.75, 0.20, 0.05 }, { 0.20, 0.75, 0.05 } },
	{ 21, 25, STRANGE, 4, 6, LASTRAL, 1, 2, SGLIMMER, { 0.75, 0.15, 0.10 }, { 0.15, 0.75, 0.10 } },
	{ 26, 30, SOUL, 1, 2, GASTRAL, 1, 2, LGLIMMER, { 0.75, 0.20, 0.05 }, { 0.20, 0.75, 0.05 } },
	{ 31, 35, SOUL, 2, 5, LMYSTIC, 1, 2, SGLOW, { 0.75, 0.20, 0.05 }, { 0.20, 0.75, 0.05 } },
	{ 36, 40, VISION, 1, 2, GMYSTIC, 1, 2, LGLOW, { 0.75, 0.20, 0.05 }, { 0.20, 0.75, 0.05 } },
	{ 41, 45, VISION, 2, 5, LNETHER, 1, 2, SRADIANT, { 0.75, 0.20, 0.05 }, { 0.20, 0.75, 0.05 } },
	{ 46, 50, DREAM, 1, 2, GNETHER, 1, 2, LRADIANT, { 0.75, 0.20, 0.05 }, { 0.20, 0.75, 0.05 } },
	{ 51, 55, DREAM, 2, 5, LETERNAL, 1, 2, SBRILLIANT, { 0.75, 0.20, 0.05 }, { 0.22, 0.75, 0.03 } },
	{ 56, 60, ILLUSION, 1, 2, GETERNAL, 1, 2, LBRILLIANT, { 0.75, 0.20, 0.05 }, { 0.22, 0.75, 0.03 } },
	{ 61, 70, ILLUSION, 2, 5, GETERNAL, 2, 3, LBRILLIANT, { 0.75, 0.20, 0.05 }, { 0.22, 0.75, 0.03 } },
}

-- Blues: { low, high, shard }, the top band sometimes a Nexus Crystal.
local BLUE = {
	{ 1, 25, SGLIMMER },
	{ 26, 30, LGLIMMER },
	{ 31, 35, SGLOW },
	{ 36, 40, LGLOW },
	{ 41, 45, SRADIANT },
	{ 46, 50, LRADIANT },
	{ 51, 55, SBRILLIANT },
	{ 56, 70, LBRILLIANT, NEXUS },
}

-- ns.BANDS[kind] = { { low, high, outputs = { { chance, itemID, fewest, most }, ... } }, ... }
-- kind: "armor" / "weapon" (greens), "rare" (blues).
ns.BANDS = { armor = {}, weapon = {}, rare = {} }

for _, b in ipairs(GREEN) do
	for i, kind in ipairs({ "armor", "weapon" }) do
		local odds = b[9 + i]
		local outputs = {
			{ odds[1], b[3], b[4], b[5] },
			{ odds[2], b[6], b[7], b[8] },
		}
		if b[9] and odds[3] > 0 then outputs[3] = { odds[3], b[9], 1, 1 } end
		table.insert(ns.BANDS[kind], { low = b[1], high = b[2], outputs = outputs })
	end
end

for _, b in ipairs(BLUE) do
	local outputs = { { b[4] and 0.995 or 1, b[3], 1, 1 } }
	if b[4] then outputs[2] = { 0.005, b[4], 1, 1 } end
	table.insert(ns.BANDS.rare, { low = b[1], high = b[2], outputs = outputs })
end

function ns.Band(kind, itemLevel)
	for _, band in ipairs(ns.BANDS[kind] or {}) do
		if itemLevel >= band.low and itemLevel <= band.high then return band end
	end
end
