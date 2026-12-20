-- The unified bag window.
local _, ns = ...
local IB = ns.ItemButtons

-- Special bags whose title shows how much they hold, by bag family; for
-- quivers and ammo pouches, how many more fill them too.
local COUNT_WORDS = { [1] = "arrows", [2] = "bullets", [4] = "shards" }
local AMMO = { [1] = true, [2] = true }

local function MaxStack(id)
	local fn = C_Item and C_Item.GetItemMaxStackSizeByID
	local max = fn and fn(id) or select(8, ns.API.GetItemInfo(id))
	return max and max > 0 and max or nil
end

-- How many of the ammo you use (equipped; else what the bag holds most of) it
-- takes to fill the bag: the rest of its stacks, and a full stack per empty slot.
local function AmmoMissing(section)
	local equipped = GetInventoryItemID and GetInventoryItemID("player", INVSLOT_AMMO or 0)
	local held, most = {}, nil
	for _, entry in ipairs(section.bags) do
		for slot = 1, entry.numSlots do
			local info = ns.API.GetSlotInfo(entry.bag, slot)
			if info and info.itemID then
				held[info.itemID] = (held[info.itemID] or 0) + (info.stackCount or 1)
				if not most or held[info.itemID] > held[most] then most = info.itemID end
			end
		end
	end
	local id = (equipped and (held[equipped] or not most)) and equipped or most
	local max = id and MaxStack(id)
	if not max then return 0 end
	local missing = 0
	for _, entry in ipairs(section.bags) do
		for slot = 1, entry.numSlots do
			local info = ns.API.GetSlotInfo(entry.bag, slot)
			if not info then
				missing = missing + max
			elseif info.itemID == id then
				missing = missing + math.max(0, max - (info.stackCount or 1))
			end
		end
	end
	return missing
end

local function Number(n)
	return BreakUpLargeNumbers and BreakUpLargeNumbers(n) or n
end

local function AddTotals(sections)
	for _, section in ipairs(sections) do
		local word = COUNT_WORDS[section.family]
		if word then
			local total = 0
			for _, entry in ipairs(section.bags) do
				for slot = 1, entry.numSlots do
					local info = ns.API.GetSlotInfo(entry.bag, slot)
					if info then total = total + (info.stackCount or 1) end
				end
			end
			section.extra = Number(total) .. " " .. word
			local missing = AMMO[section.family] and AmmoMissing(section) or 0
			if missing > 0 then
				section.extra = section.extra .. "  " .. Number(missing) .. " missing"
			end
		end
	end
end

---------------------------------------------------------------------------
-- Currencies in the title bar (right side), right to left: each its amount
-- and icon, with its own tooltip.
---------------------------------------------------------------------------
local CURRENCY_NAMES = { "Merchant's Favor", "Tarnished Undermine Real" }
local MAX_CURRENCY_ID = 5000
local CURRENCY_GAP = 10

local function GetCurrencyInfo(id)
	if not (C_CurrencyInfo and C_CurrencyInfo.GetCurrencyInfo) then return nil end
	local ok, info = pcall(C_CurrencyInfo.GetCurrencyInfo, id)
	return ok and info or nil
end

-- Finds the currency's ID by name (once; remembered in saved settings).
local function FindCurrencyID(name)
	local cached = ns.db.currencyIDs and ns.db.currencyIDs[name]
	if cached then return cached end
	if not (C_CurrencyInfo and C_CurrencyInfo.GetCurrencyInfo) then return nil end

	local found
	-- The currency list (what's on the Currency tab) is the quick way...
	if C_CurrencyInfo.GetCurrencyListSize and C_CurrencyInfo.GetCurrencyListLink then
		for i = 1, C_CurrencyInfo.GetCurrencyListSize() do
			local item = C_CurrencyInfo.GetCurrencyListInfo(i)
			if item and item.name == name then
				local link = C_CurrencyInfo.GetCurrencyListLink(i)
				found = link and tonumber(link:match("currency:(%d+)"))
				break
			end
		end
	end
	-- ...but skips collapsed categories, so fall back to checking every ID.
	if not found then
		for id = 1, MAX_CURRENCY_ID do
			local info = GetCurrencyInfo(id)
			if info and info.name == name then
				found = id
				break
			end
		end
	end

	if found then
		ns.db.currencyIDs = ns.db.currencyIDs or {}
		ns.db.currencyIDs[name] = found
	end
	return found
end

-- [name] = currency ID; each searched for once per session (it's slow).
local ids, searched = {}, {}

local function Lookup(name)
	if not ids[name] and not searched[name] then
		searched[name] = true
		ids[name] = FindCurrencyID(name)
	end
	return ids[name]
end

local currencyEntries = {}

local function CurrencyEntry(window, i)
	local e = currencyEntries[i]
	if e then return e end
	e = CreateFrame("Frame", nil, window.titleRight)
	e:SetHeight(16)
	e:EnableMouse(true)
	e.text = e:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	e.text:SetPoint("RIGHT")
	e:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_BOTTOMLEFT")
		if GameTooltip.SetCurrencyByID then
			GameTooltip:SetCurrencyByID(self.id)
		else
			GameTooltip:SetText(self.name)
		end
		GameTooltip:Show()
	end)
	e:SetScript("OnLeave", GameTooltip_Hide)
	currencyEntries[i] = e
	return e
end

local function UpdateCurrency(window)
	local bar = window.titleRight
	local x, n = 0, 0
	for _, name in ipairs(CURRENCY_NAMES) do
		local id = Lookup(name)
		local info = id and GetCurrencyInfo(id)
		if info then
			n = n + 1
			local e = CurrencyEntry(window, n)
			e.id, e.name = id, name
			local amount = info.quantity or 0
			local text = BreakUpLargeNumbers and BreakUpLargeNumbers(amount) or amount
			e.text:SetText(text .. (info.iconFileID and ("|T" .. info.iconFileID .. ":0:0:2:0|t") or ""))
			e:SetWidth(math.max(1, e.text:GetStringWidth()))
			e:ClearAllPoints()
			e:SetPoint("RIGHT", bar, "RIGHT", -x, 0)
			e:Show()
			x = x + e:GetWidth() + CURRENCY_GAP
		end
	end
	for i = n + 1, #currencyEntries do currencyEntries[i]:Hide() end
	bar.text:SetText("")
	bar:SetWidth(math.max(1, x - CURRENCY_GAP))
	bar:SetShown(n > 0)
end

local function Refresh(window)
	UpdateCurrency(window)
	ns.NewItems.Update()
	local sections = ns.GetInventorySections()
	AddTotals(sections)
	local main = sections[1]
	window:SetStatus(("%d/%d free"):format(main.numFree, main.numSlots))
	sections = ns.Categories.View(window, sections, "bags", ns.Categories.LiveItem)
	window:LayoutSections(sections, function(bag, slot, section)
		return IB.AcquireLive(window, bag, slot, section.tag)
	end)
	window:SetTitleInfo(ns.API.FormatMoney(GetMoney()))
end

local window = ns.CreateWindow({
	name = "FireBagsFrame",
	title = "Bags",
	icon = "Interface\\Icons\\INV_Misc_Bag_08",
	key = "inventory",
	anchor = "BOTTOMRIGHT",
	defaultPosition = { x = -60, y = 110 },
	columnsKey = "columns",
	rowsKey = "bagRows",
	openSound = SOUNDKIT and SOUNDKIT.IG_BACKPACK_OPEN or 862,
	closeSound = SOUNDKIT and SOUNDKIT.IG_BACKPACK_CLOSE or 863,
	refresh = Refresh,
})
window.catWhere = "bags"
ns.inventory = window

window:HookScript("OnHide", function()
	-- Keep Blizzard's (hidden) bag state in step with ours.
	ns.CloseBlizzardBags()
	-- What you looked at (hovered) isn't new any more.
	ns.NewItems.ClearSeen()
end)

---------------------------------------------------------------------------
-- Tabs
---------------------------------------------------------------------------
window:AddTab({
	title = "Sort Bags",
	text = "Special bags are sorted within themselves.\nAlt-click an item to lock it in place.\nAlt-right-click an item to mark it as junk.",
	atlas = "bags-button-autosort-up",
	icon = "Interface\\Icons\\INV_Misc_Bag_08",
	onClick = function() ns.SortBags("inventory") end,
})

window.bankTab = window:AddTab({
	title = "Bank",
	text = function()
		return ns.atBank and "Show or hide your bank."
			or "Browse your bank from anywhere, using the snapshot saved on your last visit."
	end,
	icon = "Interface\\Icons\\INV_Box_02",
	onClick = function() ns.ToggleBank() end,
})

-- (Each currency has its own tooltip: CurrencyEntry.)
ns.On("CURRENCY_DISPLAY_UPDATE", function()
	if window:IsShown() then UpdateCurrency(window) end
end)

-- Only shown while a vendor is open; greyed out when there's no junk.
local junkTab = window:AddTab({
	title = "Sell Junk",
	text = function()
		local count, value = ns.Junk.Summary()
		local line = "\nAlt-right-click an item to mark it as junk."
		if count == 0 then return "No junk in your bags." .. line end
		return ("Sell %d junk item%s for %s."):format(count, count == 1 and "" or "s", ns.API.FormatMoney(value)) .. line
	end,
	atlas = "SpellIcon-256x256-SellJunk",
	icon = "Interface\\Icons\\INV_Misc_Coin_02",
	onClick = function() ns.Junk.Sell() end,
})
junkTab:Hide()

function ns.UpdateJunkTab()
	local atMerchant = ns.Junk.atMerchant
	junkTab:SetShown(atMerchant)
	if atMerchant then junkTab:SetEnabledLook(ns.Junk.Summary() > 0) end
end

---------------------------------------------------------------------------
-- Search box, in the strip beside the portrait.
---------------------------------------------------------------------------
-- The settings gear at the right end, the search box beside it.
local gear = ns.Menu.AddGear(window)
gear:SetPoint("TOPRIGHT", window, "TOPRIGHT", -window.metrics.right - 2, window.metrics.statusY + 3)
ns.ItemButtons.AddSearchBox(window, "FireBagsSearchBox", gear)

-- Sort on open (option). After a moment, and after any junk selling (a vendor
-- opens your bags and sells straight away) so the two don't cross.
local function SortOnOpen()
	if not (ns.db.sortOnOpen and window:IsShown()) or InCombatLockdown() or ns.IsSorting() then return end
	if ns.Junk.IsSelling() then return C_Timer.After(0.5, SortOnOpen) end
	ns.SortBags("inventory")
end
window:HookScript("OnShow", function()
	if ns.db.sortOnOpen then C_Timer.After(0.5, SortOnOpen) end
end)

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
local function Relayout() window:RequestRefresh() end
local function UpdateButtons() window:RequestButtonUpdate() end

ns.On("BAG_UPDATE", function(bag)
	if not bag or ns.IsInventoryBag(bag) then Relayout() end
end)
ns.On("BAG_UPDATE_DELAYED", Relayout)
ns.On("BAG_CONTAINER_UPDATE", Relayout)
-- Comes with the slot (nothing for equipped items), so only that button.
ns.On("ITEM_LOCK_CHANGED", function(bag, slot) window:UpdateSlot(bag, slot) end)
ns.On("BAG_UPDATE_COOLDOWN", UpdateButtons)
ns.On("GET_ITEM_INFO_RECEIVED", UpdateButtons)
ns.On("PLAYER_MONEY", function()
	if window:IsShown() then window:SetTitleInfo(ns.API.FormatMoney(GetMoney())) end
end)
