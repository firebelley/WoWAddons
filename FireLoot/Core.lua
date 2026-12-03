-- Counts what you loot while tracking is on: items from the "You receive
-- loot" chat lines (so rolls you win count; quest rewards, crafts and
-- purchases don't) and coins from "You loot ..." / "Your share ...".
-- Items are stored as counts and valued when shown, at FireAuction's current
-- market price (vendor price when it has none), so new scans update totals.
-- Chat text is secret only in chat lockdown (boss fights, PvP matches); those
-- lines are skipped.
-- Looted items that leave your bags stop counting (destroyed, disenchanted,
-- opened, eaten...): their value is gone, and what they turn into is looted
-- and counted itself. Not at a vendor, mailbox, auction house, bank or trade
-- window, where items leave but keep their value.
local _, ns = ...

ns.Window = {}

function ns.Print(msg) print("|cffff8000FireLoot|r: " .. msg) end

local issecret = issecretvalue or function() return false end
local GetItemInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
local GetItemCount = (C_Item and C_Item.GetItemCount) or GetItemCount

---------------------------------------------------------------------------
-- Chat line patterns, built from the client's own strings
---------------------------------------------------------------------------

-- "You receive loot: %sx%d." -> "^You receive loot: (.+)x(%d+)%.$"
local function ToPattern(fmt)
	fmt = fmt:gsub("%%%d%$", "%%") -- "%1$s" -> "%s"
	fmt = fmt:gsub("([%(%)%.%[%]%*%+%-%?%^%$])", "%%%1")
	fmt = fmt:gsub("%%s", "(.+)")
	fmt = fmt:gsub("%%d", "(%%d+)")
	return "^" .. fmt .. "$"
end

local ITEM_PATTERNS = {} -- { pattern, hasCount }; multiples first
for _, f in ipairs({
	{ LOOT_ITEM_SELF_MULTIPLE, true },
	{ LOOT_ITEM_BONUS_ROLL_SELF_MULTIPLE, true },
	{ LOOT_ITEM_SELF },
	{ LOOT_ITEM_BONUS_ROLL_SELF },
}) do
	if type(f[1]) == "string" then ITEM_PATTERNS[#ITEM_PATTERNS + 1] = { ToPattern(f[1]), f[2] } end
end

-- Guild variants first: the plain ones would match them too. The first
-- capture is always your share.
local MONEY_PATTERNS = {}
for _, f in ipairs({ YOU_LOOT_MONEY_GUILD, LOOT_MONEY_SPLIT_GUILD, YOU_LOOT_MONEY, LOOT_MONEY_SPLIT }) do
	if type(f) == "string" then MONEY_PATTERNS[#MONEY_PATTERNS + 1] = ToPattern(f) end
end

local COINS = {
	{ GOLD_AMOUNT or "%d Gold", "GoldIcon", 10000 },
	{ SILVER_AMOUNT or "%d Silver", "SilverIcon", 100 },
	{ COPPER_AMOUNT or "%d Copper", "CopperIcon", 1 },
}
for _, c in ipairs(COINS) do
	c[1] = c[1]:gsub("%%d", "(%%d+)")
	c[2] = "(%d+)%s*|T[^|]*" .. c[2] -- coin-texture form
end

-- "1 Gold, 3 Silver, 20 Copper" -> 10320
local function ParseMoney(s)
	local total = 0
	for _, c in ipairs(COINS) do
		local n = s:match(c[1]) or s:match(c[2])
		if n then total = total + tonumber(n) * c[3] end
	end
	return total
end

---------------------------------------------------------------------------
-- Items leaving your bags
---------------------------------------------------------------------------

-- Windows where items leave your bags but keep their value.
local KEEP = {}
for _, name in ipairs({ "TradePartner", "Merchant", "MailInfo", "Auctioneer", "Banker", "GuildBanker",
	"CharacterBanker", "AccountBanker", "VoidStorageBanker" }) do
	local v = Enum and Enum.PlayerInteractionType and Enum.PlayerInteractionType[name]
	if v then KEEP[v] = true end
end
local KEEP_GRACE = 2 -- seconds after closing one (bags update a moment late)

local open = {} -- KEEP windows open now
local keepUntil = 0
local have = {} -- itemID -> bag count at the last check

local function Keeping()
	return next(open) ~= nil or GetTime() < keepUntil
end

local function CheckBags()
	local c = ns.char
	if not (c and c.on) then return end
	local keep, changed = Keeping(), false
	for id, it in pairs(c.items) do
		local now = GetItemCount(id) or 0
		local before = have[id]
		if before and now < before and not keep and it.n > 0 then
			local lost = math.min(before - now, it.n)
			it.n = it.n - lost
			it.gone = (it.gone or 0) + lost
			changed = true
		end
		have[id] = now
	end
	if changed then ns.Window.Refresh() end
end

---------------------------------------------------------------------------
-- Session (per character; offline time isn't counted)
---------------------------------------------------------------------------

local startedAt -- time() tracking last turned on this login

function ns.Elapsed()
	local c = ns.char
	return c.elapsed + ((c.on and startedAt) and (time() - startedAt) or 0)
end

function ns.SetOn(on)
	local c = ns.char
	if not on == not c.on then return end
	if on then
		startedAt = time()
		wipe(have) -- what left while stopped doesn't count
	else
		c.elapsed = ns.Elapsed()
		startedAt = nil
	end
	c.on = on and true or false
	if on then ns.Window.Show() end
	ns.Window.Refresh()
end

function ns.Reset()
	local c = ns.char
	c.elapsed, c.copper, c.items = 0, 0, {}
	if c.on then startedAt = time() end
	ns.Window.Refresh()
end

-- Copper each, and whether it's an auction price (false = vendor). link:
-- the looted item's, for a random-suffix item's own price ("of the Monkey").
function ns.UnitValue(itemID, link)
	if FireAuction and FireAuction.Price then
		local ok, market = false, nil
		if link then ok, market = pcall(FireAuction.Price, link) end
		if not (ok and market) then ok, market = pcall(FireAuction.Price, itemID) end
		if ok and market and market > 0 then return market, true end
	end
	local vendor = select(11, GetItemInfo(itemID))
	return vendor or 0, false
end

function ns.Money(copper)
	copper = math.floor((copper or 0) + 0.5)
	if FireAuction and FireAuction.Money then return FireAuction.Money(copper) end
	return GetMoneyString and GetMoneyString(copper, true) or tostring(copper)
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

local function OnLoot(text)
	for _, p in ipairs(ITEM_PATTERNS) do
		local what, count = text:match(p[1])
		if what then
			local id = tonumber(what:match("item:(%d+)"))
			if not id then return end
			local items = ns.char.items
			local it = items[id] or { n = 0 }
			items[id] = it
			it.n = it.n + (p[2] and tonumber(count) or 1)
			it.link = what:match("|c.-|h|r") or what:match("|H.-|h") or it.link
			ns.Window.Refresh()
			return
		end
	end
end

local function OnMoney(text)
	for _, p in ipairs(MONEY_PATTERNS) do
		local share = text:match(p)
		if share then
			ns.char.copper = ns.char.copper + ParseMoney(share)
			ns.Window.Refresh()
			return
		end
	end
end

local f = CreateFrame("Frame")
f:RegisterEvent("ADDON_LOADED")
f:RegisterEvent("PLAYER_LOGIN")
f:RegisterEvent("PLAYER_LOGOUT")
f:RegisterEvent("CHAT_MSG_LOOT")
f:RegisterEvent("CHAT_MSG_MONEY")
f:RegisterEvent("GET_ITEM_INFO_RECEIVED")
f:RegisterEvent("BAG_UPDATE_DELAYED")
f:RegisterEvent("PLAYER_INTERACTION_MANAGER_FRAME_SHOW")
f:RegisterEvent("PLAYER_INTERACTION_MANAGER_FRAME_HIDE")
f:SetScript("OnEvent", function(_, event, arg1)
	if event == "CHAT_MSG_LOOT" or event == "CHAT_MSG_MONEY" then
		if not (ns.char and ns.char.on) or arg1 == nil or issecret(arg1) then return end
		if event == "CHAT_MSG_LOOT" then OnLoot(arg1) else OnMoney(arg1) end
	elseif event == "BAG_UPDATE_DELAYED" then
		CheckBags()
	elseif event == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW" then
		if KEEP[arg1] then open[arg1] = true end
	elseif event == "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" then
		if open[arg1] then
			open[arg1] = nil
			keepUntil = GetTime() + KEEP_GRACE
		end
	elseif event == "GET_ITEM_INFO_RECEIVED" then
		ns.Window.Refresh()
	elseif event == "ADDON_LOADED" and arg1 == "FireLoot" then
		FireLootDB = FireLootDB or {}
		FireLootCharDB = FireLootCharDB or {}
		ns.db, ns.char = FireLootDB, FireLootCharDB
		local c = ns.char
		c.elapsed = c.elapsed or 0
		c.copper = c.copper or 0
		c.items = c.items or {}
	elseif event == "PLAYER_LOGIN" then
		if ns.char.on then startedAt = time() end
		if ns.db.shown then ns.Window.Show() end
	elseif event == "PLAYER_LOGOUT" then
		-- Fold this login's time in; tracking stays on for next login.
		ns.char.elapsed = ns.Elapsed()
		startedAt = nil
	end
end)

SLASH_FIRELOOT1 = "/floot"
SLASH_FIRELOOT2 = "/fireloot"
SlashCmdList.FIRELOOT = function(input)
	local cmd = strtrim(input or ""):lower()
	if cmd == "start" or cmd == "on" then
		ns.SetOn(true)
	elseif cmd == "stop" or cmd == "off" then
		ns.SetOn(false)
	elseif cmd == "reset" then
		ns.Reset()
		ns.Print("reset.")
	elseif cmd == "" then
		ns.Window.Toggle()
	else
		ns.Print("/floot - show or hide the window. /floot start, stop, reset.")
	end
end
