-- FireGathering: hovering a herb or vein in the world shows what it gives
-- and what that sells for (Tooltip.lua). What each node gives starts from
-- the Classic tables (Nodes.lua) and follows your own gathering (Learn.lua).
--   FireGatheringDB = {
--     nodes  = { [name] = { n = nodes, loots = loots, hits = { [itemID] = nodes that gave it }, totals = { [itemID] = count } } },
--     log    = { "time name guid id:count,...", ... },
--     objects = { [objectID] = name },     -- node names by game object, for loot seen without a cast
--   }
local ADDON, ns = ...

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
		if not ok then ns.Error(err) end
	end
end)

function ns.Print(msg)
	print("|cff40c040FireGathering|r: " .. msg)
end

-- An error, said once (tooltip code runs every frame).
local said = {}
function ns.Error(err)
	err = tostring(err)
	if said[err] then return end
	said[err] = true
	ns.Print("|cffff4040error:|r " .. err)
end

function ns.IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v) and true or false
end

ns.version = 0 -- goes up whenever what nodes give changes (loaded, a gather recorded)

ns.On("ADDON_LOADED", function(name)
	if name ~= ADDON then return end
	FireGatheringDB = FireGatheringDB or {}
	local db = FireGatheringDB
	db.nodes = db.nodes or {}
	db.log = db.log or {}
	db.objects = db.objects or {}
	db.colors, db.probe = nil, nil -- (minimap dot colors: not possible on Forever)
	ns.db = db
	ns.version = ns.version + 1
end)

---------------------------------------------------------------------------
-- Prices (FireAuction's, when it's installed)
---------------------------------------------------------------------------
function ns.Price(itemID)
	if not (FireAuction and FireAuction.Price) then return nil end
	local ok, market = pcall(FireAuction.Price, itemID)
	return ok and market or nil
end

-- What's left of a sale after the auction house's cut.
function ns.AfterCut()
	local ok, cut = pcall(function() return FireAuction.Cut() end)
	return 1 - (ok and type(cut) == "number" and cut or 0.05)
end

function ns.HasPrices()
	return FireAuction ~= nil and FireAuction.Price ~= nil
end

function ns.Money(copper)
	if FireAuction and FireAuction.Money then return FireAuction.Money(copper) end
	copper = math.floor(copper + 0.5)
	local g, s, c = math.floor(copper / 10000), math.floor(copper / 100) % 100, copper % 100
	if g > 0 then return ("%dg %02ds"):format(g, s) end
	if s > 0 then return ("%ds %02dc"):format(s, c) end
	return ("%dc"):format(c)
end

---------------------------------------------------------------------------
-- Node names: as the game writes them, matched without case.
---------------------------------------------------------------------------
-- The plain text of a tooltip line: no colors, icons or links.
function ns.PlainText(s)
	if type(s) ~= "string" or ns.IsSecret(s) then return nil end
	s = s:gsub("|T.-|t", ""):gsub("|A.-|a", ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
	s = s:gsub("|H.-|h(.-)|h", "%1")
	return strtrim and strtrim(s) or s:match("^%s*(.-)%s*$")
end

-- The node's name as the tables have it, or nil if it isn't a node we know.
function ns.NodeName(text)
	text = ns.PlainText(text)
	if not text or text == "" then return nil end
	local key = text:lower()
	local seeded = ns.NODE_BY_KEY[key]
	if seeded then return seeded.name end
	if ns.db then
		for name in pairs(ns.db.nodes) do
			if name:lower() == key then return name end
		end
	end
	return nil
end

-- Every node name: the tables' and any you've gathered that they don't
-- have, mining first, by skill.
function ns.AllNodes()
	local list, seen = {}, {}
	for _, node in ipairs(ns.NODES) do
		list[#list + 1] = { name = node.name, kind = node.kind, skill = node.skill or 0 }
		seen[node.name] = true
	end
	if ns.db then
		for name, rec in pairs(ns.db.nodes) do
			if not seen[name] then list[#list + 1] = { name = name, kind = rec.kind or "mining", skill = rec.skill or 999 } end
		end
	end
	table.sort(list, function(a, b)
		if a.kind ~= b.kind then return a.kind == "mining" end
		if a.skill ~= b.skill then return a.skill < b.skill end
		return a.name < b.name
	end)
	return list
end

---------------------------------------------------------------------------
-- /fg
---------------------------------------------------------------------------
SLASH_FIREGATHERING1 = "/fg"
SLASH_FIREGATHERING2 = "/firegathering"
SlashCmdList.FIREGATHERING = function(msg)
	msg = (msg or ""):lower():match("^%s*(.-)%s*$")
	if msg == "debug" then
		ns.debug = not ns.debug
		ns.Print("debug " .. (ns.debug and "on: world tooltip text and gathers go to chat." or "off."))
	else
		ns.Report()
	end
end
