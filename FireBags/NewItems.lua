-- Tracks which bag slots hold newly gained items, for the new-item glow.
--
-- An item counts as new when your total of it goes up (looted, bought, mailed,
-- traded, taken from the bank...). Moving items around, including sorting,
-- doesn't make them new. Hovering one marks it seen (its glow stops); it stays
-- new (in the Recent list) till your bags are closed - then the seen ones stop
-- being new, and any you didn't look at stay new.
local _, ns = ...
local API = ns.API

local NI = {}
ns.NewItems = NI

local baseline        -- itemID -> total count; nil until the first full scan
local lastSlots = {}  -- "bag:slot" -> itemID from the previous scan
local newSlots = {}   -- "bag:slot" -> itemID currently marked new
local seen = {}       -- "bag:slot" -> true: new, and hovered since

local function SlotKey(bag, slot) return bag .. ":" .. slot end

local function Scan()
	local totals, slots = {}, {}
	for _, section in ipairs(ns.GetInventorySections()) do
		for _, entry in ipairs(section.bags) do
			for slot = 1, entry.numSlots do
				local info = API.GetSlotInfo(entry.bag, slot)
				if info and info.itemID then
					totals[info.itemID] = (totals[info.itemID] or 0) + (info.stackCount or 1)
					slots[SlotKey(entry.bag, slot)] = info.itemID
				end
			end
		end
	end
	return totals, slots
end

function NI.Update()
	if not ns.db then return end
	local totals, slots = Scan()
	if not baseline then
		-- Not ready yet (we wait a moment after login so the bags have loaded).
		return
	end

	-- Items that moved (e.g. by sorting) keep their glow at the new slot.
	-- (Collected first: adding to newSlots while looping over it is an error.)
	local moved = {}
	for key, itemID in pairs(newSlots) do
		if slots[key] ~= itemID then moved[#moved + 1] = key end
	end
	for _, key in ipairs(moved) do
		local itemID, wasSeen = newSlots[key], seen[key]
		newSlots[key], seen[key] = nil, nil
		if itemID then
			for otherKey, otherID in pairs(slots) do
				if otherID == itemID and lastSlots[otherKey] ~= itemID and not newSlots[otherKey] then
					newSlots[otherKey], seen[otherKey] = itemID, wasSeen
					break
				end
			end
		end
	end

	-- Totals that went up: mark the slots holding that item which changed.
	for itemID, count in pairs(totals) do
		if count > (baseline[itemID] or 0) then
			for key, id in pairs(slots) do
				if id == itemID and lastSlots[key] ~= itemID then
					newSlots[key], seen[key] = itemID, nil
				end
			end
			-- If it only grew an existing stack, mark that stack.
			local marked = false
			for _, id in pairs(newSlots) do
				if id == itemID then marked = true break end
			end
			if not marked then
				for key, id in pairs(slots) do
					if id == itemID then newSlots[key], seen[key] = itemID, nil break end
				end
			end
		end
	end

	baseline = totals
	lastSlots = slots
end

function NI.IsNew(bag, slot)
	return newSlots[SlotKey(bag, slot)] ~= nil
end

-- New and not hovered yet: glows.
function NI.Glows(bag, slot)
	local key = SlotKey(bag, slot)
	return newSlots[key] ~= nil and not seen[key]
end

-- Hovered: true if it was new and unseen.
function NI.MarkSeen(bag, slot)
	local key = SlotKey(bag, slot)
	if not newSlots[key] or seen[key] then return false end
	seen[key] = true
	return true
end

-- Bags closed: the seen ones aren't new any more.
function NI.ClearSeen()
	for key in pairs(seen) do newSlots[key] = nil end
	wipe(seen)
end

local function TakeBaseline()
	baseline, lastSlots = Scan()
end

ns.On("PLAYER_LOGIN", function()
	-- Give the client a few seconds to load bag contents so everything you
	-- logged in with doesn't count as new.
	C_Timer.After(3, TakeBaseline)
end)

-- (Not mid-sort: nothing's gained, and the window catches up once it's done.)
ns.On("BAG_UPDATE_DELAYED", function()
	if not ns.IsSorting() then NI.Update() end
end)
