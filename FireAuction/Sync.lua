-- Guild price sharing: everyone in your guild with FireAuction shares their
-- scans, so one person's scan updates everybody's prices and history.
--
-- It only uses the game's addon messages on the guild channel (invisible to
-- players). The game lets each prefix send about one a second, so it sends
-- on three (PREFIXES), about 2.7 a second in all - around 800 characters a
-- second, what ChatThrottleLib (most addons' sender) keeps to - and waits
-- whenever the game says to (boss fights).
--
-- How it works
--   * Each day's history is the average of that day's scans, and every copy
--     keeps which scans those are (Data.lua realm.scans). So two copies can
--     tell exactly who has what: the same scans means the same day.
--   * After you scan, the scan goes out to the guild ("push"): the latest
--     prices, which everyone also adds to the day, just as you did.
--   * A little after you log in, you send a summary for each auction house
--     ("hello"): the scan your latest prices are from, and a checksum of
--     each day's scans. Members who differ answer with which scans they
--     have on those days ("offer"). Then each side gets only what it's
--     missing: you ask for it ("go"), or send yours.
--   * A day from someone else, by its scans against yours: all of yours and
--     more - it replaces yours; none of yours - the two are added together;
--     some of each - the one with more scans wins (both end up the same).
--     Fewer than yours or the same: nothing to do.
--   * The newest full scan's prices win, per item. A full scan newer than
--     everything you have also marks what wasn't in it as not listed.
--
-- Messages (on any of PREFIXES; one stream's can come on several, so data
-- that comes before its stream's start is held a moment, and a stream's end
-- waits a moment for any still on the way) start with their kind and the
-- protocol version,
-- then the sender's session id (3 characters, random per session). Numbers
-- are variable-length: 5 bits per character, with a "more follows" flag, in a
-- 64-character alphabet of letters, digits, "-" and "_". A scan in a day is
-- 3 characters: seconds into the (UTC) day, or 86400 and up for a day kept
-- before version 6 (Data.InitScans).
-- Day prices are 2 characters, on a log scale (within about 0.3%).
--   H house held today K checksum*K           hello (3 characters a day)
--   O house target more held today entry...   offer (entry: days back,
--                                             scans, scan*n; more: 1 if
--                                             another part follows)
--   G house target scan days                  go: send me your latest
--                                             scan (1/0) and these days
--   B stream house S form time items          a scan's stream begins
--   B stream house Y form day scans scan...   a day's stream begins
--   I stream scan...                          the rest of the day's scans
--   D stream seq data                         stream data
--   E stream messages                         the stream is over
--   P part bytes                              to ourselves: can raw bytes go?
-- A stream's data, all its D messages' together: its records, column by
-- column (each column's numbers in turn, as 7-bits-a-byte varints, after
-- the number of records), compressed (Deflate, the game's own), then sent
-- in the stream's form: "R" raw bytes, with 0 and 255 written as 255 1 and
-- 255 2 (a message can't hold a 0); "A" in the 64-character alphabet, when
-- raw bytes don't come through as they were (see Probe) - about half as
-- many messages as the records written out plainly.
-- scan record: id-gap lowest market-lowest listed
-- day record:  id-gap price scans listed low high fewest most
--   (price on a 12-bit log scale; low/high as steps from it on that scale,
--   fewest/most as the difference from listed; 0 for low: no range)
-- A stream is used once it's all there; one with messages missing is
-- dropped and asked for again.
--
-- Version 6 replaced the per-item checksums of 2-5; 7 keeps each suffix of
-- a random-suffix item apart, under its own key (Data.lua): ids can be keys,
-- and the mixed records of before aren't sent or taken. 8 (this) sends on
-- three prefixes (a 7 would miss two thirds of it), streams compressed.
-- Versions don't mix: messages from another version are ignored, and you're
-- told once (per member) that someone needs to update.
local _, ns = ...

local Sync = {}
ns.Sync = Sync

local PREFIXES = { "FireAH", "FireAH2", "FireAH3" }
local VERSION = 8
local MAX_LEN = 250      -- characters per message (the game allows 255)
local MAX_DAYS = 60      -- days of history compared and shared
local HELLO_DELAY = 12   -- seconds after logging in
local OFFER_WAIT = 8     -- how long a hello collects offers
local LATE_OFFERS = 120  -- ...and answers late ones until
local RATE = 1           -- messages per second per prefix, sustained
local BURST = 4          -- ...after a quiet spell
local TOTAL_RATE = 2.7   -- messages per second on all prefixes together
local TOTAL_BURST = 8
local THROTTLED = 0.5    -- seconds a prefix waits when the game says it's sent enough
local BUSY = 1           -- seconds all wait when the game says the channel's busy
local RETRY = 5          -- seconds to wait when the game won't send at all (boss fights)
local END_GRACE = 5      -- seconds a stream's end waits for messages still on the way
local STALE = 180        -- an incoming stream silent this long is over
local LOG_QUIET = 10     -- a member's sync is reported once nothing more comes for this long
local LOG = true         -- for now: say in chat when a sync finishes

local HOUSES = { "faction", "neutral" }
local HOUSE_CHAR = { faction = "F", neutral = "N" }
local CHAR_HOUSE = { F = "faction", N = "neutral" }
local DAY = 86400

local floor, byte = math.floor, string.byte

local function Log(msg)
	if LOG then ns.Print("|cff80c0ffsync:|r " .. msg) end
end

---------------------------------------------------------------------------
-- Encoding
---------------------------------------------------------------------------
local ALPHA = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-_"
local ENC, DEC = {}, {}
for i = 1, 64 do
	local c = ALPHA:sub(i, i)
	ENC[i - 1] = c
	DEC[byte(c)] = i - 1
end

-- A non-negative whole number.
local function Num(n)
	n = floor(n or 0)
	if n < 0 then n = 0 end
	local out = ""
	while n >= 32 do
		local r = n % 32
		out = out .. ENC[32 + r]
		n = (n - r) / 32
	end
	return out .. ENC[n]
end

-- Any whole number, as a non-negative one (0, -1, 1, -2, ... -> 0, 1, 2, 3, ...).
local function Zig(n) return n >= 0 and 2 * n or -2 * n - 1 end
local function Unzig(n) return n % 2 == 0 and n / 2 or -(n + 1) / 2 end

-- 18 bits in 3 characters.
local function Three(v)
	return ENC[floor(v / 4096)] .. ENC[floor(v / 64) % 64] .. ENC[v % 64]
end

-- k on/off flags, 6 per character.
local function Bits(flags, k)
	local out = {}
	for i = 1, k, 6 do
		local v = 0
		for j = 0, 5 do
			if i + j <= k and flags[i + j] then v = v + 2 ^ j end
		end
		out[#out + 1] = ENC[v]
	end
	return table.concat(out)
end

-- A price in 12 bits on a log scale: 1 copper to 2^32.
local LOG_STEP = math.log(2 ^ 32) / 4095
local function Code(p)
	local code = (p and p > 1) and floor(math.log(p) / LOG_STEP + 0.5) or 0
	return code > 4095 and 4095 or code
end

local function Decode(code)
	if code < 0 then code = 0 elseif code > 4095 then code = 4095 end
	return floor(math.exp(code * LOG_STEP) + 0.5)
end

-- Sorted list of days -> first, span, flags.
local function DaysText(days)
	if #days == 0 then return Num(0) .. Num(0) end
	local first = days[1]
	local span = days[#days] - first + 1
	local flags = {}
	for _, d in ipairs(days) do flags[d - first + 1] = true end
	return Num(first) .. Num(span) .. Bits(flags, span)
end

-- A scan in a day, on the wire and back (made-up ones, negative, from 86400).
local function Wire(t, day) return t < 0 and DAY - 1 - t or t - day * DAY end
local function Unwire(v, day) return v >= DAY and DAY - 1 - v or day * DAY + v end

local Reader = {}
Reader.__index = Reader

local function NewReader(text, pos)
	return setmetatable({ s = text, i = pos or 1 }, Reader)
end

function Reader:Done() return self.i > #self.s end

function Reader:Take(n)
	local part = self.s:sub(self.i, self.i + n - 1)
	if #part < n then error("short message") end
	self.i = self.i + n
	return part
end

function Reader:Rest() return self.s:sub(self.i) end

function Reader:Digit()
	local v = DEC[byte(self.s, self.i) or 0]
	if not v then error("bad character") end
	self.i = self.i + 1
	return v
end

function Reader:Num()
	local n, mult = 0, 1
	for _ = 1, 11 do
		local v = self:Digit()
		if v < 32 then return n + v * mult end
		n = n + (v - 32) * mult
		mult = mult * 32
	end
	error("number too long")
end

function Reader:Three()
	return self:Digit() * 4096 + self:Digit() * 64 + self:Digit()
end

function Reader:Bits(k)
	local flags = {}
	for i = 1, k, 6 do
		local v = self:Digit()
		for j = 0, 5 do
			if i + j <= k then flags[i + j] = v % 2 == 1 end
			v = floor(v / 2)
		end
	end
	return flags
end

function Reader:Days()
	local first, span = self:Num(), self:Num()
	if span > 2 * MAX_DAYS then error("too many days") end
	local flags = self:Bits(span)
	local days = {}
	for i = 1, span do
		if flags[i] then days[#days + 1] = first + i - 1 end
	end
	return days
end

---------------------------------------------------------------------------
-- Who we are
---------------------------------------------------------------------------
local node = ENC[math.random(0, 63)] .. ENC[math.random(0, 63)] .. ENC[math.random(0, 63)]

local function IsSecret(v) return issecretvalue ~= nil and issecretvalue(v) and true or false end

local function ShortName(sender)
	if Ambiguate then
		local ok, name = pcall(Ambiguate, sender, "none")
		if ok and name then return name end
	end
	return sender
end

---------------------------------------------------------------------------
-- Background work: anything that reads every item is far too much for one
-- frame with thousands of them (the game hitches). Run in InBackground, it's
-- worked out a few milliseconds per frame instead.
---------------------------------------------------------------------------
local SLICE_MS = 3
local sliceStart = 0

-- Lets the frame go on if this slice has had its time (only in the background).
local function Pause()
	if debugprofilestop() - sliceStart > SLICE_MS and coroutine.running() then coroutine.yield() end
end

local jobs = {}
local worker = CreateFrame("Frame")
worker:Hide()
worker:SetScript("OnUpdate", function()
	local job = jobs[1]
	if not job then
		worker:Hide()
		return
	end
	sliceStart = debugprofilestop()
	local ok, err = coroutine.resume(job)
	if not ok then ns.ReportError(err) end
	if coroutine.status(job) == "dead" then table.remove(jobs, 1) end
end)

-- Runs fn over as many frames as it needs, after the ones queued before it.
-- (One at a time: jobs never overlap each other.)
local function InBackground(fn)
	jobs[#jobs + 1] = coroutine.create(fn)
	worker:Show()
end

---------------------------------------------------------------------------
-- Our data
---------------------------------------------------------------------------
local function Today() return ns.Data.Today() end
local function WindowDays() return math.min(ns.db.historyDays or 30, MAX_DAYS) end
local function Held(realm) return realm.held or 0 end

-- The realm, its scans worked out (in the background: may pause).
local function Ready(house)
	local realm = ns.Realm(house)
	if realm then ns.Data.InitScans(realm, coroutine.running() and Pause or nil) end
	return realm
end

-- A day's scans as one number (18 bits; 0 = none).
local function SetHash(set)
	if not set or #set == 0 then return 0 end
	local h = 0
	for _, t in ipairs(set) do h = (h + (t % 2147483647) * 16807 % 2147483647) % 262143 end
	return h + 1
end

local function Common(a, b)
	local has = {}
	for _, t in ipairs(b) do has[t] = true end
	local n = 0
	for _, t in ipairs(a) do
		if has[t] then n = n + 1 end
	end
	return n
end

-- Of two different days' scans, the one that wins: more scans; as many,
-- the later first different scan. Everyone picks the same.
local function Outranks(a, b)
	if #a ~= #b then return #a > #b end
	for i = 1, #a do
		if a[i] ~= b[i] then return a[i] > b[i] end
	end
	return false
end

-- What a day from someone (theirs: its scans) does to ours (mine): "replace",
-- "add", or nil (we have it all, or ours wins).
local function Outcome(theirs, mine)
	mine = mine or {}
	if not theirs or #theirs == 0 then return nil end
	local common = Common(theirs, mine)
	if common == #theirs then return nil end
	if common == #mine then return "replace" end
	if common == 0 then return "add" end
	return Outranks(theirs, mine) and "replace" or nil
end

-- { held, today, k, hashes = { [day] = hash } }
local function Summary(house)
	local realm = Ready(house)
	if not realm then return nil end
	local today, k = Today(), WindowDays()
	local hashes = {}
	for d = today - k + 1, today do hashes[d] = SetHash(realm.scans[d]) end
	return { held = Held(realm), today = today, k = k, hashes = hashes }
end

local function SummaryText(house, sum)
	local parts = { "H", ENC[VERSION], node, HOUSE_CHAR[house], Num(sum.held), Num(sum.today), Num(sum.k) }
	for d = sum.today - sum.k + 1, sum.today do parts[#parts + 1] = Three(sum.hashes[d] or 0) end
	return table.concat(parts)
end

local function ReadSummary(r)
	local sum = { held = r:Num(), today = r:Num(), k = r:Num(), hashes = {} }
	if sum.k > MAX_DAYS then error("too many days") end
	for d = sum.today - sum.k + 1, sum.today do sum.hashes[d] = r:Three() end
	return sum
end

-- The days both summaries cover, oldest first.
local function SharedDays(a, b)
	local from = math.max(a.today - a.k, b.today - b.k) + 1
	local to = math.min(a.today, b.today)
	local days = {}
	for d = from, to do days[#days + 1] = d end
	return days
end

local function Differs(mine, theirs)
	if mine.held ~= theirs.held then return true end
	for _, d in ipairs(SharedDays(mine, theirs)) do
		if mine.hashes[d] ~= theirs.hashes[d] then return true end
	end
	return false
end

local refreshPending = false
local function DataChanged()
	if refreshPending then return end
	refreshPending = true
	C_Timer.After(2, function()
		refreshPending = false
		if ns.Window then ns.SafeCall(ns.Window.Refresh) end
		if ns.BagIcons then ns.SafeCall(ns.BagIcons.Refresh) end
		if ns.Crafting then ns.SafeCall(ns.Crafting.Refresh) end
	end)
end

---------------------------------------------------------------------------
-- Telling you: one line per member and auction house, once it's all in.
---------------------------------------------------------------------------
local function Parts(n)
	local what = {}
	if n.scan then
		what[#what + 1] = ("the latest scan (%d prices%s)"):format(n.scan,
			(n.gone or 0) > 0 and (", " .. n.gone .. " no longer listed") or "")
	end
	if n.days > 0 then
		what[#what + 1] = ("%d day%s of history (%d prices)"):format(n.days, n.days == 1 and "" or "s", n.prices)
	end
	return table.concat(what, " and ")
end

local heard = {} -- [from .. house] = { from, house, scan, gone, days, prices, started, missed, token }

local function HeardFlush(key, token)
	local n = heard[key]
	if not n or n.token ~= token then return end
	heard[key] = nil
	local what = Parts(n)
	if what == "" and not n.missed then return end
	Log(("from %s (%s auction house): %s, in %ds%s."):format(n.from, ns.HouseName(n.house),
		what ~= "" and what or "nothing new", floor(GetTime() - n.started + 0.5),
		n.missed and (" - " .. n.missed) or ""))
end

-- A stream from them began (started) or was used (else).
local function Heard(st, started)
	local key = st.from .. st.house
	local n = heard[key]
	if not n then
		n = { from = st.from, house = st.house, days = 0, prices = 0, started = st.started, token = 0 }
		heard[key] = n
	end
	n.token = n.token + 1
	if started then return end
	if st.kind == "scan" and ((st.updated or 0) > 0 or (st.gone or 0) > 0) then
		n.scan, n.gone = (n.scan or 0) + st.updated, (n.gone or 0) + (st.gone or 0)
	elseif st.kind == "day" and st.used then
		n.days, n.prices = n.days + 1, n.prices + st.used
	end
	if st.missed then n.missed = st.missed end
	local token = n.token
	C_Timer.After(LOG_QUIET, function() HeardFlush(key, token) end)
end

local sent = {} -- [house] = { scan, days, prices, started }

local function Sent(s)
	local n = sent[s.house] or { days = 0, prices = 0, started = s.started or GetTime() }
	sent[s.house] = n
	if s.kind == "scan" then n.scan = s.count else n.days, n.prices = n.days + 1, n.prices + s.count end
end

local function SentFlush(house, streams)
	for _, s in ipairs(streams) do
		if s.house == house then return end -- more to come
	end
	local n = sent[house]
	sent[house] = nil
	if not n then return end
	Log(("sent %s (%s auction house) to your guild in %ds."):format(Parts(n), ns.HouseName(house),
		floor(GetTime() - n.started + 0.5)))
end

---------------------------------------------------------------------------
-- Sending: small messages first, then streams one at a time, paced.
---------------------------------------------------------------------------
local control, streams = {}, {}
local lanes = {} -- one per prefix: { prefix, tokens, waitUntil }
for i, prefix in ipairs(PREFIXES) do lanes[i] = { prefix = prefix, tokens = BURST, waitUntil = 0 } end
local lastLane = 0
local tokens, waitUntil = TOTAL_BURST, 0
local streamCount = 0
local pump = CreateFrame("Frame")
pump:Hide()

-- "sent", "throttled" (this prefix: try another), "busy", "retry" (wait),
-- "drop" (this message) or "stop" (not in a guild)
local function SendNow(prefix, text)
	local send = (C_ChatInfo and C_ChatInfo.SendAddonMessage) or SendAddonMessage
	if not send then return "stop" end
	local ok, result = pcall(send, prefix, text, "GUILD")
	if not ok then return "drop" end
	if result == nil or result == true or result == 0 then return "sent" end
	if result == 3 then return "throttled" end
	if result == 8 then return "busy" end
	if result == 9 or result == 11 then return "retry" end -- error, lockdown
	if result == 10 then return "stop" end
	ns.Debug("sync: message not sent (" .. tostring(result) .. ")")
	return "drop"
end

local function Queue(text)
	control[#control + 1] = text
	pump:Show()
end

-- kind "scan": our latest prices; "day": the day's history.
local function QueueStream(house, kind, day)
	for _, s in ipairs(streams) do
		if not s.begun and s.house == house and s.kind == kind and s.day == day then return end
	end
	local s = { house = house, kind = kind, day = day }
	-- The latest prices first, then the newest days.
	local at = #streams + 1
	for i, o in ipairs(streams) do
		if not o.begun and (kind == "scan" and o.kind == "day" or kind == "day" and o.kind == "day" and o.day < day) then
			at = i
			break
		end
	end
	table.insert(streams, at, s)
	pump:Show()
end

-- An item's day as a record's columns 2-8 (see the top), into cols at i.
local function DayRecord(rec, d, cols, i)
	local code = Code(rec.d[d])
	local listed = ns.Data.Listed(rec, d) or 0
	cols[2][i], cols[3][i], cols[4][i] = code, ns.Data.Scans(rec, d), listed
	local pl, ph, ql, qh = ns.Data.Range(rec, d)
	if pl and ph then
		cols[5][i], cols[6][i] = Zig(Code(pl) - code) + 1, Zig(Code(ph) - code)
		cols[7][i], cols[8][i] = ql and Zig(ql - listed) + 1 or 0, qh and Zig(qh - listed) + 1 or 0
	else
		cols[5][i], cols[6][i], cols[7][i], cols[8][i] = 0, 0, 0, 0
	end
end

local CHR = {}
for i = 0, 255 do CHR[i] = string.char(i) end
local ESCAPE = { ["\0"] = "\255\1", ["\255"] = "\255\2" }
local UNESCAPE = { ["\1"] = "\0", ["\2"] = "\255" }
local EU = C_EncodingUtil
local DEFLATE = Enum and Enum.CompressionMethod and Enum.CompressionMethod.Deflate or 0
local LEVEL = Enum and Enum.CompressionLevel and Enum.CompressionLevel.Default or 0

-- Bytes in the 64-character alphabet (3 to 4) and back.
local function ToAlpha(z)
	local out = {}
	for i = 1, #z, 3 do
		local a, b, c = byte(z, i, i + 2)
		local v = a * 65536 + (b or 0) * 256 + (c or 0)
		out[#out + 1] = ENC[floor(v / 262144)] .. ENC[floor(v / 4096) % 64]
			.. (b and ENC[floor(v / 64) % 64] or "") .. (c and ENC[v % 64] or "")
		if i % 3000 == 1 then Pause() end
	end
	return table.concat(out)
end
local function FromAlpha(text)
	local out = {}
	for i = 1, #text, 4 do
		local a, b, c, d = byte(text, i, i + 3)
		a, b = DEC[a], DEC[b or 0]
		c, d = c and DEC[c], d and DEC[d]
		if not (a and b) or (text:sub(i + 2, i + 2) ~= "" and not c) or (text:sub(i + 3, i + 3) ~= "" and not d) then error("bad character") end
		local v = a * 262144 + b * 4096 + (c or 0) * 64 + (d or 0)
		out[#out + 1] = CHR[floor(v / 65536)] .. (c and CHR[floor(v / 256) % 256] or "") .. (d and CHR[v % 256] or "")
		if i % 4000 == 1 then Pause() end
	end
	return table.concat(out)
end

-- cols: { { n numbers }, ... } -> the stream's messages, after head.
local function PackColumns(s, head, cols, form)
	local n = #cols[1]
	local out, k = {}, 0
	local function Put(v)
		v = floor(v or 0)
		if v < 0 then v = 0 end
		while v >= 128 do
			k = k + 1
			out[k] = CHR[128 + v % 128]
			v = floor(v / 128)
		end
		k = k + 1
		out[k] = CHR[v]
	end
	Put(n)
	for _, col in ipairs(cols) do
		for i = 1, n do
			Put(col[i])
			if i % 2000 == 0 then Pause() end
		end
	end
	local z = EU.CompressString(table.concat(out), DEFLATE, LEVEL)
	if not z then error("couldn't compress") end
	if form == "A" then z = ToAlpha(z) end
	local msgs, seq, pos = head, 0, 1
	while pos <= #z do
		local prefix = "D" .. ENC[VERSION] .. node .. s.sid .. Num(seq)
		local room = MAX_LEN - #prefix
		local take, piece = room
		while true do
			piece = z:sub(pos, pos + take - 1)
			if form == "R" then piece = piece:gsub("[%z\255]", ESCAPE) end
			if #piece <= room then break end
			-- (Each byte left off is 1 or 2 characters: half the excess
			-- never takes off too much.)
			take = take - math.ceil((#piece - room) / 2)
		end
		msgs[#msgs + 1] = prefix .. piece
		pos = pos + take
		seq = seq + 1
		if seq % 20 == 0 then Pause() end
	end
	msgs[#msgs + 1] = "E" .. ENC[VERSION] .. node .. s.sid .. Num(seq)
	return msgs
end

-- A whole stream's columns (fields of them), or nil if it can't be read.
local function Columns(st, fields)
	local parts = {}
	for seq = 0, st.top do
		if not st.payloads[seq] then return nil end
		parts[#parts + 1] = st.payloads[seq]
	end
	local z = table.concat(parts)
	if st.form == "R" then
		z = z:gsub("\255([\1\2])", UNESCAPE)
	else
		local ok, bytes = pcall(FromAlpha, z)
		if not ok then return nil end
		z = bytes
	end
	local raw = EU and EU.DecompressString(z, DEFLATE)
	if not raw then return nil end
	local pos, size = 1, #raw
	local function Get()
		local v, mult = 0, 1
		while true do
			local b = byte(raw, pos)
			if not b then error("short") end
			pos = pos + 1
			if b < 128 then return v + b * mult end
			v = v + (b - 128) * mult
			mult = mult * 128
		end
	end
	local ok, cols = pcall(function()
		local n = Get()
		if n > 500000 then error("too many") end
		local cols = {}
		for f = 1, fields do
			local col = {}
			for i = 1, n do
				col[i] = Get()
				if i % 2000 == 0 then Pause() end
			end
			cols[f] = col
		end
		if pos ~= size + 1 then error("left over") end
		return cols
	end)
	return ok and cols or nil
end

---------------------------------------------------------------------------
-- Probe: whether raw bytes come through the guild channel as they were -
-- we send ourselves every byte but 0 at login and see what comes back.
-- Streams go raw once it has ("R"), in the alphabet till then ("A").
---------------------------------------------------------------------------
local PROBE = {}
do
	local a, b = {}, {}
	for i = 1, 127 do a[#a + 1] = CHR[i] end
	for i = 128, 255 do b[#b + 1] = CHR[i] end
	PROBE[1], PROBE[2] = table.concat(a), table.concat(b)
end
local rawOK, probeGot = false, {}

local function Form() return rawOK and "R" or "A" end

local function SameSet(a, b)
	if #a ~= #b then return false end
	for i = 1, #a do
		if a[i] ~= b[i] then return false end
	end
	return true
end

-- Works out a stream's messages (in the background), from one moment's
-- data: if it changes meanwhile (a scan came in), it starts over.
local function Prepare(s)
	local realm = Ready(s.house)
	if not realm then return end
	for _ = 1, 3 do
		local ids = {}
		if s.kind == "scan" then
			local T = Held(realm)
			if T == 0 then return end
			for id, rec in pairs(realm.items) do
				if rec.s == T and (rec.q or 0) > 0 and not ns.Data.IsRandom(id) then ids[#ids + 1] = id end
			end
			table.sort(ids)
			local cols, n, prev = { {}, {}, {}, {} }, 0, 0
			for i, id in ipairs(ids) do
				local rec = realm.items[id]
				if rec and rec.p then
					n = n + 1
					cols[1][n], cols[2][n], cols[3][n], cols[4][n] = id - prev, rec.p, (rec.m or rec.p) - rec.p, rec.q
					prev = id
				end
				if i % 200 == 0 then Pause() end
			end
			if Held(realm) == T then
				s.T, s.count = T, n
				local form = Form()
				local head = { "B" .. ENC[VERSION] .. node .. s.sid .. HOUSE_CHAR[s.house] .. "S" .. form .. Num(T) .. Num(n) }
				s.msgs = PackColumns(s, head, cols, form)
				return
			end
		else
			local d = s.day
			local set = realm.scans[d]
			if not set or #set == 0 then return end
			set = { unpack(set) }
			for id, rec in pairs(realm.items) do
				if rec.d and rec.d[d] and not ns.Data.IsRandom(id) then ids[#ids + 1] = id end
			end
			table.sort(ids)
			local cols, n, prev = { {}, {}, {}, {}, {}, {}, {}, {} }, 0, 0
			for i, id in ipairs(ids) do
				local rec = realm.items[id]
				if rec and rec.d[d] then
					n = n + 1
					cols[1][n] = id - prev
					DayRecord(rec, d, cols, n)
					prev = id
				end
				if i % 200 == 0 then Pause() end
			end
			if SameSet(set, realm.scans[d] or {}) then
				s.count = n
				local form = Form()
				local head = {}
				local text = "B" .. ENC[VERSION] .. node .. s.sid .. HOUSE_CHAR[s.house] .. "Y" .. form .. Num(d) .. Num(#set)
				for _, t in ipairs(set) do
					if #text + 3 > MAX_LEN then
						head[#head + 1] = text
						text = "I" .. ENC[VERSION] .. node .. s.sid
					end
					text = text .. Three(Wire(t, d))
				end
				head[#head + 1] = text
				s.msgs = PackColumns(s, head, cols, form)
				return
			end
		end
	end
end

-- A prefix that can send now (taking turns), or nil.
local function FreeLane(now)
	for _ = 1, #lanes do
		lastLane = lastLane % #lanes + 1
		local lane = lanes[lastLane]
		if lane.tokens >= 1 and now >= lane.waitUntil then return lane end
	end
end

-- Sends the next message if it can; true if it might send another now.
local function Pump()
	local now = GetTime()
	if now < waitUntil or tokens < 1 then return false end
	local text, stream
	if control[1] then
		text = control[1]
	else
		stream = streams[1]
		if not stream then
			if tokens >= TOTAL_BURST then pump:Hide() end
			return false
		end
		if not stream.begun then
			stream.begun, stream.started, stream.next = true, GetTime(), 1
			streamCount = (streamCount + 1) % 64
			stream.sid = ENC[streamCount]
			InBackground(function()
				Prepare(stream)
				stream.ready = true
			end)
			return false
		end
		if not stream.ready then
			if GetTime() - stream.started > 60 then stream.ready = true end -- (it failed)
			return false
		end
		text = stream.msgs and stream.msgs[stream.next]
		if not text then
			table.remove(streams, 1)
			if stream.msgs then Sent(stream) end
			SentFlush(stream.house, streams)
			return true
		end
	end
	local lane = FreeLane(now)
	if not lane then return false end
	local result = SendNow(lane.prefix, text)
	if result == "throttled" then
		lane.waitUntil = now + THROTTLED
		return true
	elseif result == "busy" or result == "retry" then
		waitUntil = now + (result == "busy" and BUSY or RETRY)
		return false
	end
	tokens, lane.tokens = tokens - 1, lane.tokens - 1
	if result == "stop" then
		wipe(control)
		wipe(streams)
		wipe(sent)
		return false
	end
	if stream then stream.next = stream.next + 1 else table.remove(control, 1) end
	return true
end

pump:SetScript("OnUpdate", function(_, elapsed)
	tokens = math.min(TOTAL_BURST, tokens + elapsed * TOTAL_RATE)
	for _, lane in ipairs(lanes) do lane.tokens = math.min(BURST, lane.tokens + elapsed * RATE) end
	for _ = 1, 4 do
		local ok, more = pcall(Pump)
		if not ok then
			ns.ReportError(more)
			wipe(control)
			wipe(streams)
			wipe(sent)
			return
		end
		if not more then return end
	end
end)

---------------------------------------------------------------------------
-- Using what came in
---------------------------------------------------------------------------
local function Sane(p) return p and p > 0 and p < 1e11 end

-- Received records, { { id, ... }, ... }, as they can be used: a suffix's
-- key tells us its item has suffixes (Data.MarkRandom), and an item known
-- to have them is left out under its plain ID (every suffix mixed: kept by
-- someone who hasn't seen them apart yet).
local MAX_KEY = 2 ^ 40
local function Usable(recs)
	local Data = ns.Data
	for _, e in ipairs(recs) do
		if e[1] >= Data.VARIANT then Data.MarkRandom(Data.ItemID(e[1])) end
	end
	local out = {}
	for _, e in ipairs(recs) do
		if e[1] >= Data.VARIANT or not Data.IsRandom(e[1]) then out[#out + 1] = e end
	end
	return out
end

-- A scan: the latest prices (newest per item wins); when it's all there,
-- also into its day, and if it's newer than anything we have, what wasn't
-- in it isn't listed any more.
local function UseScan(st, complete)
	local realm = Ready(st.house)
	if not realm then return end
	local T, now = st.T, ns.Now()
	if T <= 0 or T > now + 3600 then return end
	-- (Only all of it can be read: it's compressed as one.)
	local cols = complete and Columns(st, 4)
	if not cols then return end
	local recs, id = {}, 0
	for i = 1, #cols[1] do
		id = id + cols[1][i]
		local p = cols[2][i]
		local m, q = p + cols[3][i], cols[4][i]
		if id > 0 and id < MAX_KEY and Sane(p) and Sane(m) and q > 0 and q < 1e7 then
			recs[#recs + 1] = { id, p, m, q }
		end
		if i % 500 == 0 then Pause() end
	end
	recs = Usable(recs)
	local day = floor(T / DAY)
	local today = Today()
	local intoDay = complete and day >= today - (ns.db.historyDays or 30) and day <= today
		and not ns.Data.HasScan(realm, day, T)
	local newest = complete and T > math.max(Held(realm), realm.lastScan or 0, realm.syncedFull or 0)
	if intoDay then ns.Data.AddScanTime(realm, day, T) end
	local seen, updated = {}, 0
	for i, e in ipairs(recs) do
		local id, p, m, q = e[1], e[2], e[3], e[4]
		seen[id] = true
		local rec = realm.items[id]
		local new = rec == nil
		-- (A new item needs the day: without any, Data.Prune drops it.)
		if new and intoDay then
			rec = { d = {} }
			realm.items[id] = rec
		end
		if rec and (not rec.s or T > rec.s) then
			rec.p, rec.m, rec.q, rec.s, rec.l = p, m, q, T, nil
			updated = updated + 1
			if not new and ns.Alerts then ns.Alerts.Check(realm, st.house, id, rec) end
		end
		if rec and intoDay then ns.Data.AddScan(rec, day, m, q) end
		if i % 100 == 0 then Pause() end
	end
	st.updated = updated
	if newest then
		local gone = 0
		-- (Not suffixes: the scan may not have told them all apart - names
		-- often don't load - so one missing from it may still be listed.)
		for id, rec in pairs(realm.items) do
			if not seen[id] and id < ns.Data.VARIANT and (rec.q or 0) > 0 and (rec.s or 0) < T then
				rec.q, rec.l = 0, nil
				gone = gone + 1
			end
		end
		st.gone = gone
		realm.held = T
		if T > (realm.syncedFull or 0) then realm.syncedFull = T end
	end
	return updated > 0 or intoDay or newest, intoDay and day
end

-- A day, by its scans against ours (Outcome). Only when it's all there.
local function UseDay(st)
	local realm = Ready(st.house)
	if not realm then return end
	local d, today = st.day, Today()
	if d > today + 1 or d < today - (ns.db.historyDays or 30) then return end
	local theirs = st.ids
	table.sort(theirs)
	if not Outcome(theirs, realm.scans[d]) then return end
	local cols = Columns(st, 8)
	if not cols then return end
	local recs, id = {}, 0
	for i = 1, #cols[1] do
		id = id + cols[1][i]
		local code = cols[2][i]
		local e = { id, Decode(code), math.max(1, cols[3][i]), cols[4][i] }
		if e[4] == 0 or e[4] >= 1e7 then e[4] = nil end
		local v = cols[5][i]
		if v > 0 then
			e[5] = Decode(code + Unzig(v - 1))
			e[6] = Decode(code + Unzig(cols[6][i]))
			local base = e[4] or 0
			local a, b = cols[7][i], cols[8][i]
			e[7] = a > 0 and base + Unzig(a - 1) or nil
			e[8] = b > 0 and base + Unzig(b - 1) or nil
		end
		if id > 0 and id < MAX_KEY then recs[#recs + 1] = e end
		if i % 500 == 0 then Pause() end
	end
	-- From here on in one go: nothing else changes the day halfway.
	recs = Usable(recs)
	local mine = realm.scans[d] or {}
	local outcome = Outcome(theirs, mine)
	if not outcome then return end
	local Data = ns.Data
	if outcome == "replace" then
		-- Our latest prices' scan, if theirs hasn't got it: added again after.
		local held = Held(realm)
		local keep = held > 0 and floor(held / DAY) == d and Data.HasScan(realm, d, held)
		if keep then
			for _, t in ipairs(theirs) do
				if t == held then keep = false end
			end
		end
		for _, rec in pairs(realm.items) do
			if rec.d and rec.d[d] then Data.ClearDay(rec, d) end
		end
		for _, e in ipairs(recs) do
			local rec = realm.items[e[1]]
			if not rec then
				rec = { d = {} }
				realm.items[e[1]] = rec
			end
			Data.SetDay(rec, d, e[2], e[3], e[4])
			Data.SetRange(rec, d, e[5], e[6], e[7], e[8])
		end
		realm.scans[d] = { unpack(theirs) }
		if keep then
			for _, rec in pairs(realm.items) do
				if rec.s == held and (rec.q or 0) > 0 then Data.AddScan(rec, d, rec.m or rec.p, rec.q) end
			end
			Data.AddScanTime(realm, d, held)
		end
	else -- "add": no scans in common
		for _, e in ipairs(recs) do
			local rec = realm.items[e[1]]
			if not rec then
				rec = { d = {} }
				realm.items[e[1]] = rec
			end
			local n1 = Data.Scans(rec, d)
			if n1 == 0 then
				Data.SetDay(rec, d, e[2], e[3], e[4])
				Data.SetRange(rec, d, e[5], e[6], e[7], e[8])
			else
				local n2, l1 = e[3], Data.Listed(rec, d)
				local n = n1 + n2
				local listed = l1 and e[4] and floor((l1 * n1 + e[4] * n2) / n + 0.5) or l1 or e[4]
				Data.SetDay(rec, d, floor((rec.d[d] * n1 + e[2] * n2) / n + 0.5), n, listed)
				if e[5] then Data.MergeRange(rec, d, e[5], e[6], e[7], e[8]) end
			end
		end
		for _, t in ipairs(theirs) do Data.AddScanTime(realm, d, t) end
	end
	-- Items new to us, with history but no latest price: the newest day
	-- stands in for it.
	for _, e in ipairs(recs) do
		local rec = realm.items[e[1]]
		if rec and not rec.p then rec.p, rec.q, rec.s = e[2], 0, 0 end
	end
	st.used = #recs
	return true, d
end

---------------------------------------------------------------------------
-- Receiving streams
---------------------------------------------------------------------------
local incoming = {} -- ["node:sid"] = state
local early = {} -- ["node:sid"] = { at, { handler, text, from, sender }, ... }: came before its start
local FollowUp -- (below: Hello, offers and requests)

local lastRetryHello = -math.huge
local lastHelloSeen = -math.huge -- anyone's, ours included

-- A stream is over: all there (complete), or not (reason).
local function EndIncoming(key, st, complete, reason)
	incoming[key] = nil
	-- Parts went missing: ask again in a little while (not too often). When a
	-- stream breaks off (its sender reloaded, say), everyone listening misses
	-- it at once - so each waits a random while, and only asks if nobody else
	-- has by then (any hello brings everyone's differences round again).
	if not complete and GetTime() - lastRetryHello > 300 then
		local at = GetTime()
		lastRetryHello = at
		C_Timer.After(20 + math.random() * 100, function()
			if lastHelloSeen < at then Sync.Hello() end
		end)
	end
	st.missed = reason
	InBackground(function()
		local changed, day
		if st.kind == "scan" then
			changed, day = UseScan(st, complete)
		elseif complete then
			changed, day = UseDay(st)
		end
		if day then FollowUp(st, day) end
		if changed then
			ns.Data.Prune(st.house, Pause)
			DataChanged()
		end
		Heard(st)
	end)
end

-- Someone else is sending what we were about to: ours isn't needed.
local function DropDuplicate(st)
	local realm = ns.Realm(st.house)
	if not realm then return end
	for i = #streams, 1, -1 do
		local s = streams[i]
		if not s.begun and s.house == st.house and s.kind == st.kind then
			if st.kind == "scan" and st.T >= Held(realm) then
				table.remove(streams, i)
			elseif st.kind == "day" and s.day == st.day and #st.ids == st.n then
				local mine = realm.scans and realm.scans[s.day] or {}
				if Common(mine, st.ids) == #mine then table.remove(streams, i) end
			end
		end
	end
end

local function OnBegin(r, from, sender)
	local sid = r:Take(1)
	local house = CHAR_HOUSE[r:Take(1)]
	if not house then return end
	local kind = r:Take(1)
	local form = r:Take(1)
	if form ~= "R" and form ~= "A" then return end
	local st = {
		house = house, node = from, from = ShortName(sender), started = GetTime(), last = GetTime(),
		payloads = {}, got = 0, top = -1, form = form,
	}
	if kind == "S" then
		st.kind, st.T, st.count = "scan", r:Num(), r:Num()
	elseif kind == "Y" then
		st.kind, st.day, st.n, st.ids = "day", r:Num(), r:Num(), {}
		if st.n > 5000 then return end
		while not r:Done() and #st.ids < st.n do st.ids[#st.ids + 1] = Unwire(r:Three(), st.day) end
	else
		return
	end
	local key = from .. ":" .. sid
	if incoming[key] then EndIncoming(key, incoming[key], false, "cut short") end
	incoming[key] = st
	Heard(st, true)
	DropDuplicate(st)
	-- What came before it (on another prefix).
	local held = early[key]
	early[key] = nil
	for i = 2, #(held or {}) do
		local m = held[i]
		pcall(m[1], NewReader(m[2], 6), m[3], m[4])
	end
end

-- A message of a stream we haven't seen start: kept a moment, as its start
-- may be on the way on another prefix (else we missed it).
local function Early(key, handler, r, from, sender)
	local held = early[key]
	if not held then
		held = { GetTime() }
		early[key] = held
	end
	if #held < 400 then held[#held + 1] = { handler, r.s, from, sender } end
end

local function Complete(st)
	return st.messages ~= nil and st.got == st.messages and st.top == st.messages - 1 and (not st.ids or #st.ids == st.n)
end

local OnScans, OnData, OnEnd

function OnScans(r, from, sender)
	local key = from .. ":" .. r:Take(1)
	local st = incoming[key]
	if not st then return Early(key, OnScans, r, from, sender) end
	if not st.ids then return end
	while not r:Done() and #st.ids < st.n do st.ids[#st.ids + 1] = Unwire(r:Three(), st.day) end
	st.last = GetTime()
	if #st.ids == st.n then DropDuplicate(st) end
	if Complete(st) then EndIncoming(key, st, true) end
end

function OnData(r, from, sender)
	local key = from .. ":" .. r:Take(1)
	local st = incoming[key]
	if not st then return Early(key, OnData, r, from, sender) end
	local seq = r:Num()
	if seq > 20000 then return end
	if not st.payloads[seq] then st.got = st.got + 1 end
	st.payloads[seq] = r:Rest()
	if seq > st.top then st.top = seq end
	st.last = GetTime()
	if Complete(st) then EndIncoming(key, st, true) end
end

function OnEnd(r, from, sender)
	local key = from .. ":" .. r:Take(1)
	local st = incoming[key]
	if not st then return Early(key, OnEnd, r, from, sender) end
	st.messages = r:Num()
	st.last = GetTime()
	if Complete(st) then return EndIncoming(key, st, true) end
	C_Timer.After(END_GRACE, function()
		if incoming[key] ~= st then return end
		local done = Complete(st)
		EndIncoming(key, st, done, not done and ("missed %d of %d messages"):format(st.messages - st.got, st.messages) or nil)
	end)
end

C_Timer.NewTicker(30, function()
	local now = GetTime()
	for key, st in pairs(incoming) do
		if now - st.last > STALE then EndIncoming(key, st, false, "it stopped") end
	end
	for key, held in pairs(early) do
		if now - held[1] > 20 then early[key] = nil end
	end
end)

---------------------------------------------------------------------------
-- Hello, offers and requests
---------------------------------------------------------------------------
-- After a hello, offers are collected for OFFER_WAIT seconds and answered
-- together; ones that come later (someone was in a boss fight) are still
-- answered one by one until LATE_OFFERS.
local waiting = nil -- [house] = { [node] = offer }, while a hello collects offers
local helloAt = nil
local helloSets = {} -- [house] = { [day] = scans }: ours when we said hello
local answered = {} -- [house] = { at, list = { [node] = offer } }: the offers Decide went by
local asked = {} -- [node .. house] = { scan = true, [day] = true }: what we asked them for

-- What we asked for after a hello came and changed our day: a member who
-- answered may now be missing some of it (we had some of their scans and
-- some of our own, and now have both) - send it. Just our latest scan
-- missing: that, it's less to send.
function FollowUp(st, d)
	local house = st.house
	local want = asked[st.node .. house]
	local key = st.kind == "scan" and "scan" or st.day
	if not (want and want[key]) then return end
	want[key] = nil
	local a = answered[house]
	if not a or GetTime() - a.at > 3600 then return end
	local realm = ns.Realm(house)
	local mine = realm and realm.scans and realm.scans[d]
	if not mine then return end
	for _, o in pairs(a.list) do
		local theirs = o.sets[d] or (helloSets[house] and helloSets[house][d]) or {}
		if Outcome(mine, theirs) then
			local held, missing = Held(realm), 0
			local has = {}
			for _, t in ipairs(theirs) do has[t] = true end
			local onlyHeld = true
			for _, t in ipairs(mine) do
				if not has[t] then
					missing = missing + 1
					if t ~= held then onlyHeld = false end
				end
			end
			if onlyHeld and missing == 1 then QueueStream(house, "scan") else QueueStream(house, "day", d) end
			for _, other in pairs(a.list) do other.sets[d] = { unpack(mine) } end
			return
		end
	end
end

-- offers: { [house] = { [node] = { held, sets = { [day] = scans } } } }
-- (sets: only the days that differ from ours, as they were when we said hello)
local function Decide(offers)
	for house, list in pairs(offers) do
		local realm = Ready(house)
		if realm and next(list) then
			local a = answered[house]
			if not a or GetTime() - a.at > LATE_OFFERS then
				a = { list = {} }
				answered[house] = a
			end
			a.at = GetTime()
			for n, o in pairs(list) do a.list[n] = o end
			local held, today = Held(realm), Today()
			local oldest = today - WindowDays() + 1
			local want, load = {}, {}
			-- Latest prices: from whoever has the newest; ours to anyone older.
			local best, bestNode, push = held, nil, false
			for n, o in pairs(list) do
				if o.held > best then best, bestNode = o.held, n end
				if o.held < held then push = true end
			end
			if bestNode then
				want[bestNode] = { scan = true, days = {} }
				load[bestNode] = 1
			end
			if push then QueueStream(house, "scan") end
			-- Each day: from a member who has what we're missing (the most, and
			-- spread over members who have the same, so they send at once);
			-- ours if a member is missing what we have.
			local days = {}
			for _, o in pairs(list) do
				for d in pairs(o.sets) do days[d] = true end
			end
			local order = {}
			for d in pairs(days) do
				if d >= oldest and d <= today then order[#order + 1] = d end
			end
			table.sort(order, function(a, b) return a > b end)
			for _, d in ipairs(order) do
				local mine = realm.scans[d] or {}
				local from, fromSet, pushDay = nil, nil, false
				for n, o in pairs(list) do
					local theirs = o.sets[d]
					if theirs then
						if Outcome(theirs, mine) then
							if not fromSet or Outranks(theirs, fromSet)
								or (SameSet(theirs, fromSet) and (load[n] or 0) < (load[from] or 0)) then
								from, fromSet = n, theirs
							end
						end
						if Outcome(mine, theirs) then pushDay = true end
					end
				end
				if from then
					want[from] = want[from] or { days = {} }
					table.insert(want[from].days, d)
					load[from] = (load[from] or 0) + 1
				end
				if pushDay then QueueStream(house, "day", d) end
			end
			for n, req in pairs(want) do
				table.sort(req.days)
				local w = { scan = req.scan }
				for _, d in ipairs(req.days) do w[d] = true end
				asked[n .. house] = w
				Queue(table.concat({ "G", ENC[VERSION], node, HOUSE_CHAR[house], n, req.scan and "1" or "0",
					DaysText(req.days) }))
			end
		end
	end
end

function Sync.Hello()
	if not (ns.db and IsInGuild and IsInGuild()) then return false end
	lastHelloSeen = GetTime()
	InBackground(function()
		local offers = {}
		waiting, helloAt = offers, GetTime()
		for _, house in ipairs(HOUSES) do
			local sum = Summary(house)
			if sum then
				local sets = {}
				for d, set in pairs(ns.Realm(house).scans) do sets[d] = { unpack(set) } end
				helloSets[house], answered[house] = sets, nil
				Queue(SummaryText(house, sum))
				offers[house] = {}
			end
		end
		C_Timer.After(OFFER_WAIT, function()
			if waiting == offers then waiting = nil end
			InBackground(function() Decide(offers) end)
		end)
	end)
	return true
end

-- Our offer to a hello: which scans we have on each day that differs.
local function SendOffer(house, target, theirs)
	local realm = Ready(house)
	local mine = Summary(house)
	if not (realm and mine and Differs(mine, theirs)) then return end
	local entries = {}
	for _, d in ipairs(SharedDays(mine, theirs)) do
		if mine.hashes[d] ~= theirs.hashes[d] then
			local set = realm.scans[d] or {}
			local i = 1
			repeat
				local n = math.min(#set - i + 1, 70)
				local ids = {}
				for j = i, i + n - 1 do ids[#ids + 1] = Three(Wire(set[j], d)) end
				entries[#entries + 1] = Num(mine.today - d) .. Num(n) .. table.concat(ids)
				i = i + n
			until i > #set
		end
	end
	local head = "O" .. ENC[VERSION] .. node .. HOUSE_CHAR[house] .. target
	local tail = Num(mine.held) .. Num(mine.today)
	local messages, cur, len = {}, {}, #head + 1 + #tail
	for _, e in ipairs(entries) do
		if len + #e > MAX_LEN and #cur > 0 then
			messages[#messages + 1] = cur
			cur, len = {}, #head + 1 + #tail
		end
		cur[#cur + 1] = e
		len = len + #e
	end
	messages[#messages + 1] = cur
	for i, list in ipairs(messages) do
		Queue(head .. (i < #messages and "1" or "0") .. tail .. table.concat(list))
	end
end

local function OnHello(r, from)
	local house = CHAR_HOUSE[r:Take(1)]
	if not house then return end
	local theirs = ReadSummary(r)
	lastHelloSeen = GetTime()
	-- Answer after a moment, so a whole guild doesn't answer at once.
	C_Timer.After(0.3 + math.random() * 2.5, function()
		InBackground(function() SendOffer(house, from, theirs) end)
	end)
end

local offerParts = {} -- [node .. house] = an offer still coming in

local function OnOffer(r, from)
	local house = CHAR_HOUSE[r:Take(1)]
	if not house or r:Take(3) ~= node then return end
	local more = r:Take(1) == "1"
	local held, today = r:Num(), r:Num()
	local key = from .. house
	local o = offerParts[key]
	if not o or GetTime() - o.at > 30 then
		o = { held = held, sets = {}, at = GetTime() }
		offerParts[key] = o
	end
	while not r:Done() do
		local d = today - r:Num()
		local n = r:Num()
		local set = o.sets[d] or {}
		o.sets[d] = set
		for _ = 1, n do set[#set + 1] = Unwire(r:Three(), d) end
	end
	if more then return end
	offerParts[key] = nil
	for _, set in pairs(o.sets) do table.sort(set) end
	if waiting and waiting[house] then
		waiting[house][from] = o
	elseif helloAt and GetTime() - helloAt < LATE_OFFERS then
		InBackground(function() Decide({ [house] = { [from] = o } }) end)
	end
end

local function OnGo(r, from)
	local house = CHAR_HOUSE[r:Take(1)]
	if not house or r:Take(3) ~= node then return end
	if r:Take(1) == "1" then QueueStream(house, "scan") end
	local days = r:Days()
	for i = #days, 1, -1 do QueueStream(house, "day", days[i]) end
end

local HANDLERS = { H = OnHello, O = OnOffer, G = OnGo, B = OnBegin, I = OnScans, D = OnData, E = OnEnd,
	P = function() end }

-- Someone on another version: say so once per member, so it's clear why
-- prices aren't coming from (or going to) them.
local toldVersion = {}
local function OtherVersion(version, sender)
	local name = ShortName(sender or "?")
	if toldVersion[name] then return end
	toldVersion[name] = true
	if version > VERSION then
		ns.Print(("%s has a newer FireAuction - update to sync with them."):format(name))
	else
		ns.Print(("%s has an older FireAuction - no syncing until they update."):format(name))
	end
end

local IS_PREFIX = {}
for _, prefix in ipairs(PREFIXES) do IS_PREFIX[prefix] = true end

local function OnMessage(prefix, text, channel, sender)
	if not IS_PREFIX[prefix] or channel ~= "GUILD" then return end
	if IsSecret(text) or IsSecret(sender) or type(text) ~= "string" or #text < 5 then return end
	local handler = HANDLERS[text:sub(1, 1)]
	if not handler then return end
	local version = DEC[byte(text, 2)]
	if version ~= VERSION then
		if version and text:sub(3, 5) ~= node then OtherVersion(version, sender) end
		return
	end
	local from = text:sub(3, 5)
	if from == node then -- our own, echoed back
		if text:sub(1, 1) == "P" then
			local part = tonumber(text:sub(6, 6))
			if part and PROBE[part] then
				probeGot[part] = text:sub(7) == PROBE[part]
				rawOK = probeGot[1] == true and probeGot[2] == true
				if ns.db then ns.db.syncRaw = rawOK end -- (for checking)
			end
		end
		return
	end
	if not ns.db then return end
	local ok, err = pcall(handler, NewReader(text, 6), from, sender or "?")
	if not ok then ns.Debug("sync: couldn't read a message: " .. tostring(err)) end
end

-- After your own scan: send it to the guild.
function Sync.ScanDone(house)
	if not (IsInGuild and IsInGuild()) then return end
	local realm = ns.Realm(house)
	if not realm or Held(realm) == 0 then return end
	QueueStream(house, "scan")
end

function Sync.Status()
	local n = 0
	for _ in pairs(incoming) do n = n + 1 end
	return ("sync: session %s, %s, %d messages and %d streams queued, %d coming in"):format(node,
		(IsInGuild and IsInGuild()) and "in a guild" or "not in a guild", #control, #streams, n)
end

-- /fah sync: compare with the guild now.
function Sync.Now()
	if Sync.Hello() then
		Log("asking your guild for newer prices...")
	else
		ns.Print("you're not in a guild.")
	end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
local helloDone, probed = false, false
local function HelloSoon(delay)
	C_Timer.After(delay, function()
		if not probed and IsInGuild and IsInGuild() and EU and EU.CompressString then
			probed = true
			for part = 1, 2 do Queue("P" .. ENC[VERSION] .. node .. part .. PROBE[part]) end
		end
		if not helloDone and Sync.Hello() then helloDone = true end
	end)
end

do
	local register = (C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix) or RegisterAddonMessagePrefix
	if register then
		for _, prefix in ipairs(PREFIXES) do pcall(register, prefix) end
	end
end

ns.On("CHAT_MSG_ADDON", OnMessage)
ns.On("PLAYER_LOGIN", function()
	if ns.db then ns.db.syncTag = nil end -- (kept by versions before 6)
	-- Days kept before realm.scans: worked out now, a little at a time, not
	-- all at once when the first scan comes in.
	InBackground(function()
		for _, house in ipairs(HOUSES) do Ready(house) end
	end)
	HelloSoon(HELLO_DELAY)
end)
-- Joined a guild (or the guild info came late).
ns.On("PLAYER_GUILD_UPDATE", function()
	if not helloDone and IsInGuild and IsInGuild() then HelloSoon(3) end
end)
