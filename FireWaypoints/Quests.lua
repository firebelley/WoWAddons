-- Your group's quest areas on your minimap: the area of the quest each group
-- member is following (the one the game points them to), shaded in their
-- class color, even if you don't have it. Quests you're on yourself are left
-- out (you have them). Hover one to see whose quest it is. They see yours
-- the same way. One switch in the options turns it off both ways.
--
-- Finding an area: the game can't tell an addon a quest area's shape, so a
-- hidden quest-area frame (the kind the world map draws them with) is set to
-- your zone and given the quest; asking it what quest is under a spot tells
-- whether the spot is inside. A coarse pass over the whole map finds where
-- the area is; then each row across it (up to 120 rows, at least 3 yards
-- tall) is sampled, and each edge found exactly by halving. The rows are
-- then turned into outlines (Outlines), simplified to points 2 yards from
-- the true edge. It runs a few milliseconds a frame, after your quest or
-- zone changes, and only while you're grouped.
--
-- Sending: the whole set each time it changes (addon messages, own prefix):
-- B(egin), per quest Q (what it is) and D (its outlines, in parts), E(nd).
-- Each outline is its corner points, a point as four characters. Whoever
-- gets them fills the outlines back into thin rows to draw (Decode).
-- Anyone joining says H(ello) and the others send theirs again.
local _, ns = ...

local Quests = {}
ns.Quests = Quests

local PREFIX = "FireWPQ"
local COARSE = 64      -- cells across the map in the first pass
local SAMPLES = 64     -- spots tried across each row, before finding its edges
local MAX_ROWS = 120
local ROW_YARDS = 3    -- rows at least this tall
local EDGE_STEPS = 10  -- halvings to find an edge
local OUTLINE_YARDS = 2 -- an outline's points may be this far from the edge they stand for
local SPAN = 4095      -- a point in 1/4095ths of the area's box, each way (two characters)
local MAX_SHAPES = 60  -- outlines per area
local BUDGET = 3       -- milliseconds a frame for looking
local DELAY = 1.5      -- seconds after a change before looking again
local CHUNK = 200      -- outline characters per message
local MAX_TITLE = 80
local RETRY = 1        -- seconds before trying a message the game wouldn't send again
local MAX_RETRIES = 60
local ALPHA = 0.3      -- of the shading
-- A white right triangle (corners at TRI_MARGIN in from three corners of
-- the texture, the rest clear), stretched into each triangle drawn.
local TRIANGLE = "Interface\\AddOns\\FireWaypoints\\Triangle.tga"
local TRI_MARGIN = 3 / 256
local MASK_ATLAS = "ui-hud-minimap-frame-generic-mask" -- the minimap's own round mask
local SPOT_YARDS = 40  -- radius of the circle for a quest with no area, just an icon
local SPOT_TEXTURE = "Interface\\CharacterFrame\\TempPortraitAlphaMask"
local INTERVAL = 0.05

local YOU = "\1you"    -- owner of your own quests in test mode (/fwp test)
local floor, ceil, max, min, sqrt = math.floor, math.ceil, math.max, math.min, math.sqrt

local shared = {}      -- [owner] = { [questID] = quest (see Decode) }
Quests.shared = shared
local test = false

function Quests.On() return ns.db ~= nil and ns.db.quests ~= false end

local function Owner(owner) return owner ~= YOU and owner or nil end -- (nil: yours, to ns.OwnerColor)

-- New quest areas: the world map redraws (if it's open), and the minimap
-- (which looks 20 times a second) sees the change.
local version = 0
local function Redraw()
	version = version + 1
	if ns.Map and ns.Map.Refresh then ns.Map.Refresh() end
end

---------------------------------------------------------------------------
-- A quest area as text
---------------------------------------------------------------------------

-- Two characters per number (0-4095), all safe in addon messages.
local CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
local VALUE = {}
for i = 1, #CHARS do VALUE[CHARS:sub(i, i)] = i - 1 end
local function Chars(n)
	local hi, lo = floor(n / 64), n % 64
	return CHARS:sub(hi + 1, hi + 1) .. CHARS:sub(lo + 1, lo + 1)
end
local function Number(s, i)
	local hi, lo = VALUE[s:sub(i, i)], VALUE[s:sub(i + 1, i + 1)]
	return hi and lo and hi * 64 + lo
end

-- Keeps the points of a line (a list of { x, y, ... } in yards) that are more
-- than tol yards off the line through the ones around them (Douglas-Peucker).
local function Simplify(points, tol)
	local n = #points
	if n <= 2 then return points end
	local keep, stack = { [1] = true, [n] = true }, { 1, n }
	while #stack > 0 do
		local j = table.remove(stack)
		local i = table.remove(stack)
		local ax, ay = points[i][1], points[i][2]
		local dx, dy = points[j][1] - ax, points[j][2] - ay
		local len = sqrt(dx * dx + dy * dy)
		local worst, at = 0, nil
		for k = i + 1, j - 1 do
			local px, py = points[k][1] - ax, points[k][2] - ay
			local d = len > 0 and math.abs(px * dy - py * dx) / len or sqrt(px * px + py * py)
			if d > worst then worst, at = d, k end
		end
		if at and worst > tol then
			keep[at] = true
			stack[#stack + 1] = i
			stack[#stack + 1] = at
			stack[#stack + 1] = at
			stack[#stack + 1] = j
		end
	end
	local out = {}
	for k = 1, n do
		if keep[k] then out[#out + 1] = points[k] end
	end
	return out
end

-- An area's rows (spans[r] = { from, to, from, to... } on the map, row r of
-- rows, each ch tall, from v0) as outlines: { { u, v }, ... } on the map.
-- Rows are cut into strips where each row's span joins exactly one span in
-- the next, and the next joins only it (a plain blob is one strip; a fork or
-- a hole makes a few); each strip's outline is its left edge down and its
-- right edge back up, simplified. width, height: the map's size in yards.
local function Outlines(spans, rows, v0, ch, width, height)
	local strips = {}
	local stripOf = {} -- [span start index in the row above] = its strip
	local above = {}
	for r = 0, rows - 1 do
		local row = spans[r] or {}
		-- How many spans in this row each span above touches, and the reverse.
		local down, up, link = {}, {}, {}
		for i = 1, #row, 2 do
			up[i] = 0
			for j = 1, #above, 2 do
				if row[i] < above[j + 1] and above[j] < row[i + 1] then
					up[i] = up[i] + 1
					link[i] = j
					down[j] = (down[j] or 0) + 1
				end
			end
		end
		local nextOf = {}
		for i = 1, #row, 2 do
			local strip = up[i] == 1 and down[link[i]] == 1 and stripOf[link[i]] or nil
			if not strip then
				strip = { r0 = r, left = {}, right = {} }
				strips[#strips + 1] = strip
			end
			strip.r1 = r
			strip.left[#strip.left + 1] = row[i]
			strip.right[#strip.right + 1] = row[i + 1]
			nextOf[i] = strip
		end
		stripOf, above = nextOf, row
	end
	local outlines = {}
	for _, s in ipairs(strips) do
		-- Each edge from the top of the strip's first row to the bottom of its last.
		local function Edge(list)
			local points = {}
			local function Add(u, v) points[#points + 1] = { u * width, v * height, u, v } end
			Add(list[1], v0 + s.r0 * ch)
			for k, u in ipairs(list) do Add(u, v0 + (s.r0 + k - 0.5) * ch) end
			Add(list[#list], v0 + (s.r1 + 1) * ch)
			return Simplify(points, OUTLINE_YARDS)
		end
		local left, right = Edge(s.left), Edge(s.right)
		local outline = {}
		for _, p in ipairs(left) do outline[#outline + 1] = { p[3], p[4] } end
		for k = #right, 1, -1 do outline[#outline + 1] = { right[k][3], right[k][4] } end
		outlines[#outlines + 1] = outline
	end
	return outlines
end

-- An outline (as Outlines makes them: its left edge going down, then its
-- right edge coming back up) as triangles, added to tris as { u1, v1, u2, v2,
-- u3, v3 }: between each two heights where either edge has a corner, the band
-- between the edges is two triangles.
local function Triangles(poly, tris)
	local n = #poly
	local bottom, k = poly[1][2], 1
	for i = 2, n do
		if poly[i][2] > bottom then bottom, k = poly[i][2], i end
	end
	local left, right = {}, {}
	for i = 1, k do left[#left + 1] = poly[i] end
	for i = n, k + 1, -1 do right[#right + 1] = poly[i] end
	if #left < 2 or #right < 2 then return end
	-- Where an edge is across at height v (each edge only goes down).
	local function At(edge, v)
		for i = 1, #edge - 1 do
			local a, b = edge[i], edge[i + 1]
			if v <= b[2] then
				if b[2] <= a[2] then return b[1] end
				return a[1] + (v - a[2]) * (b[1] - a[1]) / (b[2] - a[2])
			end
		end
		return edge[#edge][1]
	end
	local heights = {}
	for _, p in ipairs(left) do heights[#heights + 1] = p[2] end
	for _, p in ipairs(right) do heights[#heights + 1] = p[2] end
	table.sort(heights)
	local top = max(left[1][2], right[1][2])
	local va
	for _, vb in ipairs(heights) do
		if vb >= top and (not va or vb - va > 1e-7) then
			if va then
				local la, ra, lb, rb = At(left, va), At(right, va), At(left, vb), At(right, vb)
				if ra > la or rb > lb then
					tris[#tris + 1] = { la, va, ra, va, lb, vb }
					tris[#tris + 1] = { ra, va, rb, vb, lb, vb }
				end
			end
			va = vb
		end
	end
end

-- Is the spot (u, v) on a quest's own map inside its area?
local function InArea(q, u, v)
	for _, poly in ipairs(q.outlines) do
		local inside, n = false, #poly
		local j = n
		for i = 1, n do
			local a, b = poly[i], poly[j]
			if (a[2] > v) ~= (b[2] > v) and u < a[1] + (v - a[2]) * (b[1] - a[1]) / (b[2] - a[2]) then
				inside = not inside
			end
			j = i
		end
		if inside then return true end
	end
	return false
end

-- A quest as sent (id, map, x0, y0, x1, y1 in 1/10000ths of the map, shapes,
-- title, data) into what the map and minimap draw: its box on the map, its
-- outlines, and those as triangles (see Triangles). shapes 0: no area, just a
-- spot (x0, y0). nil if it doesn't make sense.
local function Decode(q)
	local id, map, shapes = q.id, q.map, q.shapes
	if not (id and map and shapes) or shapes > MAX_SHAPES then return nil end
	for _, k in ipairs({ "x0", "y0", "x1", "y1" }) do
		if not q[k] or q[k] < 0 or q[k] > 10000 then return nil end
	end
	local quest = { id = id, map = map, title = q.title ~= "" and q.title or nil,
		x0 = q.x0 / 10000, y0 = q.y0 / 10000, x1 = q.x1 / 10000, y1 = q.y1 / 10000 }
	if shapes == 0 then
		quest.point = true
		return quest
	end
	if quest.x1 <= quest.x0 or quest.y1 <= quest.y0 then return nil end
	local w, h = quest.x1 - quest.x0, quest.y1 - quest.y0
	local outlines = {}
	for s in ((q.data or "") .. "."):gmatch("([^%.]*)%.") do
		local poly = {}
		for i = 1, #s - 3, 4 do
			local x, y = Number(s, i), Number(s, i + 2)
			if x and y and x <= SPAN and y <= SPAN then
				poly[#poly + 1] = { quest.x0 + w * x / SPAN, quest.y0 + h * y / SPAN }
			end
		end
		if #poly >= 3 then outlines[#outlines + 1] = poly end
		if #outlines >= MAX_SHAPES then break end
	end
	if #outlines == 0 then return nil end
	local tris = {}
	for _, poly in ipairs(outlines) do Triangles(poly, tris) end
	if #tris == 0 then return nil end
	quest.outlines, quest.tris = outlines, tris
	return quest
end

---------------------------------------------------------------------------
-- What to look at
---------------------------------------------------------------------------

-- Your zone's map (not a city district, cave or building inside it).
local function ZoneMap()
	if not (C_Map and C_Map.GetBestMapForUnit) then return nil end
	local map = C_Map.GetBestMapForUnit("player")
	if not map or ns.IsSecret(map) then return nil end
	local zone = Enum and Enum.UIMapType and Enum.UIMapType.Zone or 3
	local m = map
	for _ = 1, 6 do
		local info = C_Map.GetMapInfo(m)
		if not info or not info.mapType then break end
		if info.mapType == zone then return m end
		if info.mapType < zone then break end -- a continent: no zone above
		m = info.parentMapID
		if not m or m == 0 then break end
	end
	return map
end

-- The quest you're following (the one the game points you to), if any.
local function Focused()
	if not (C_SuperTrack and C_SuperTrack.GetSuperTrackedQuestID) then return nil end
	local ok, id = pcall(C_SuperTrack.GetSuperTrackedQuestID)
	if not ok or not id or ns.IsSecret(id) or id <= 0 then return nil end
	return id
end

local function Title(id)
	local t = C_QuestLog and C_QuestLog.GetTitleForQuestID and C_QuestLog.GetTitleForQuestID(id)
	if not t or ns.IsSecret(t) then return "" end
	return (t:gsub("[\t|]", " ")):sub(1, MAX_TITLE)
end

local function Done(id)
	local QL = C_QuestLog
	if QL and QL.ReadyForTurnIn and QL.ReadyForTurnIn(id) then return true end
	return QL and QL.IsComplete and QL.IsComplete(id) or false
end

-- Where each quest's icon is on the map: [questID] = { x, y }.
local function Icons(map)
	local icons = {}
	local ok, list = pcall(C_QuestLog.GetQuestsOnMap, map)
	if ok and type(list) == "table" then
		for _, q in ipairs(list) do
			if q.questID and q.x and q.y then icons[q.questID] = { q.x, q.y } end
		end
	end
	return icons
end

---------------------------------------------------------------------------
-- Looking (in a coroutine, a few milliseconds a frame)
---------------------------------------------------------------------------

local probe -- the hidden quest-area frame (false: this client can't make one)
local function Probe()
	if probe ~= nil then return probe or nil end
	local ok, f = pcall(CreateFrame, "QuestPOIFrame", nil, UIParent)
	if not (ok and f and f.DrawBlob and f.UpdateMouseOverTooltip and f.SetMapID) then
		probe = false
		return nil
	end
	f:SetSize(256, 256)
	f:SetPoint("CENTER")
	f:SetFrameStrata("BACKGROUND")
	f:SetAlpha(0)
	f:EnableMouse(false)
	pcall(f.SetFillAlpha, f, 0)
	pcall(f.SetBorderAlpha, f, 0)
	f:Show()
	probe = f
	return f
end

local deadline, tests = 0, 0
local function Inside(f, id, x, y)
	local ok, hit = pcall(f.UpdateMouseOverTooltip, f, x, y)
	tests = tests + 1
	if tests % 32 == 0 and debugprofilestop() > deadline then coroutine.yield() end
	return ok and hit == id
end

local function Round(v) return floor(v * 10000 + 0.5) end

-- One quest's area on the map, as sent (see Decode), or nil if it has none.
local function Look(f, id, icon, width, height)
	pcall(f.DrawNone, f)
	if not pcall(f.DrawBlob, f, id, true) then return nil end
	local x0, y0, x1, y1 -- coarse cells with a hit
	local function Hit(cx, cy)
		if not x0 then x0, y0, x1, y1 = cx, cy, cx, cy return end
		x0, y0, x1, y1 = min(x0, cx), min(y0, cy), max(x1, cx), max(y1, cy)
	end
	for cy = 0, COARSE - 1 do
		local y = (cy + 0.5) / COARSE
		for cx = 0, COARSE - 1 do
			if Inside(f, id, (cx + 0.5) / COARSE, y) then Hit(cx, cy) end
		end
	end
	-- (an area smaller than a coarse cell, around its icon)
	if icon and Inside(f, id, icon[1], icon[2]) then
		Hit(min(COARSE - 1, floor(icon[1] * COARSE)), min(COARSE - 1, floor(icon[2] * COARSE)))
	end
	if not x0 then return nil end
	-- The box around it, a coarse cell bigger each way, in what can be sent.
	local bx0, by0 = Round(max(0, (x0 - 1) / COARSE)), Round(max(0, (y0 - 1) / COARSE))
	local bx1, by1 = Round(min(1, (x1 + 2) / COARSE)), Round(min(1, (y1 + 2) / COARSE))
	local u0, v0, u1, v1 = bx0 / 10000, by0 / 10000, bx1 / 10000, by1 / 10000
	local rows = max(1, min(MAX_ROWS, ceil((v1 - v0) * height / ROW_YARDS)))
	local ch, bw = (v1 - v0) / rows, u1 - u0
	local step = bw / SAMPLES
	-- Where the edge is between a spot outside and one inside.
	local function Edge(y, out, inside)
		for _ = 1, EDGE_STEPS do
			local mid = (out + inside) / 2
			if Inside(f, id, mid, y) then inside = mid else out = mid end
		end
		return (out + inside) / 2
	end
	local spans, count = {}, 0 -- spans[r] = { from, to, ... } on the map
	for r = 0, rows - 1 do
		local y = v0 + (r + 0.5) * ch
		local row, start, was = {}, nil, false
		for c = 0, SAMPLES do
			local x = u0 + c * step
			local is = Inside(f, id, x, y)
			if is and not was then
				start = c == 0 and u0 or Edge(y, x - step, x)
			elseif was and not is then
				row[#row + 1] = start
				row[#row + 1] = Edge(y, x, x - step)
			end
			was = is
		end
		if was then
			row[#row + 1] = start
			row[#row + 1] = u1
		end
		spans[r] = row
		count = count + #row / 2
	end
	if count == 0 then return nil end
	local outlines = Outlines(spans, rows, v0, ch, width, height)
	local function Code(v, from, size) return Chars(max(0, min(SPAN, floor((v - from) / size * SPAN + 0.5)))) end
	local out, points = {}, 0
	for i = 1, min(#outlines, MAX_SHAPES) do
		local codes = {}
		for k, p in ipairs(outlines[i]) do
			codes[k] = Code(p[1], u0, bw) .. Code(p[2], v0, v1 - v0)
		end
		out[i] = table.concat(codes)
		points = points + #codes
	end
	return { x0 = bx0, y0 = by0, x1 = bx1, y1 = by1, shapes = #out, points = points, data = table.concat(out, ".") }
end

local function Work()
	local found, lines = {}, {}
	local map = ZoneMap()
	if not map then return found, { where = "no map here", lines = lines } end
	local f = Probe()
	local where = (C_Map.GetMapInfo(map) or {}).name or ("map " .. map)
	if not f then where = where .. ", can't read quest areas" end
	local okSize, width, height = pcall(C_Map.GetMapWorldSize, map)
	if not (okSize and width and height and width > 0 and height > 0) then width, height = 1000, 1000 end
	if f then pcall(f.SetMapID, f, map) end
	local icons = Icons(map)
	local id = Focused()
	if id then
		local title = Title(id)
		local name = title ~= "" and title or ("quest " .. id)
		local done = Done(id)
		local area = f and not done and Look(f, id, icons[id], width, height)
		if area then
			area.id, area.map, area.title = id, map, title
			found[#found + 1] = area
			lines[#lines + 1] = ("%s: area, %d point%s (%d characters)"):format(name, area.points,
				area.points == 1 and "" or "s", #area.data)
		elseif icons[id] and not done then
			-- No area to be found, but there's an icon: that spot.
			local x, y = Round(icons[id][1]), Round(icons[id][2])
			found[#found + 1] = { id = id, map = map, title = title, x0 = x, y0 = y, x1 = x, y1 = y,
				shapes = 0, data = "" }
			lines[#lines + 1] = name .. ": spot only"
		else
			lines[#lines + 1] = name .. (done and ": done" or ": nothing in this zone")
		end
	end
	if f then pcall(f.DrawNone, f) end
	return found, { where = where, lines = lines }
end

---------------------------------------------------------------------------
-- Sending
---------------------------------------------------------------------------

local function TrySend(text)
	local channel = ns.Channel()
	local send = (C_ChatInfo and C_ChatInfo.SendAddonMessage) or SendAddonMessage
	if not (channel and send) then return true end -- nowhere to send it: drop it
	local ok, result = pcall(send, PREFIX, text, channel)
	-- Older clients return nothing; newer ones 0 (or true) for sent.
	return ok and (result == nil or result == 0 or result == true), result
end

-- Sent in order, a message at a time, waiting when the game throttles. A new
-- set replaces what's still waiting.
local queue, pumpTimer, tries = {}, nil, 0
local function Pump()
	pumpTimer = nil
	while queue[1] do
		local sent, result = TrySend(queue[1])
		if not sent then
			tries = tries + 1
			if tries > MAX_RETRIES then
				if ns.debug then ns.Print("quests: gave up sending (" .. tostring(result) .. ")") end
				wipe(queue)
				return
			end
			pumpTimer = C_Timer.NewTimer(RETRY, Pump)
			return
		end
		tries = 0
		table.remove(queue, 1)
	end
end

local function SendSet(messages)
	wipe(queue)
	tries = 0
	for i, m in ipairs(messages) do queue[i] = m end
	if not pumpTimer then Pump() end
end

local seq = 0
local lastKey, lastMessages
local force = false

local function Messages(found)
	seq = seq % 9999 + 1
	local out, key = { ("B\t%d"):format(seq) }, {}
	for _, q in ipairs(found) do
		local chunks = {}
		for i = 1, #q.data, CHUNK do chunks[#chunks + 1] = q.data:sub(i, i + CHUNK - 1) end
		local head = ("%d\t%d\t%d\t%d\t%d\t%d\t%d"):format(q.id, q.map, q.x0, q.y0, q.x1, q.y1, q.shapes)
		out[#out + 1] = ("Q\t%d\t%s\t%d\t%s"):format(seq, head, #chunks, q.title)
		for i, chunk in ipairs(chunks) do out[#out + 1] = ("D\t%d\t%d\t%d\t%s"):format(seq, q.id, i, chunk) end
		key[#key + 1] = head .. "\t" .. q.title .. "\t" .. q.data
	end
	out[#out + 1] = ("E\t%d"):format(seq)
	return out, table.concat(key, "\n")
end

local function Finish(found, report)
	Quests.report = report
	if test then
		local list = {}
		for _, q in ipairs(found) do list[q.id] = Decode(q) end
		shared[YOU] = next(list) and list or nil
		Redraw()
	end
	if not (IsInGroup() and Quests.On()) then
		lastKey, lastMessages, force = nil, nil, false
		return
	end
	local messages, key = Messages(found)
	if key ~= lastKey or force then
		if ns.debug then ns.Print(("quests: sending %d"):format(#found)) end
		SendSet(messages)
	end
	lastKey, lastMessages, force = key, messages, false
end

local worker, again
local driver = CreateFrame("Frame")
driver:Hide()
driver:SetScript("OnUpdate", function(self)
	if not worker then self:Hide() return end
	deadline = debugprofilestop() + BUDGET
	local ok, found, report = coroutine.resume(worker)
	if not ok then
		worker = nil
		self:Hide()
		if ns.debug then ns.Print("quests: " .. tostring(found)) end
		return
	end
	if coroutine.status(worker) == "dead" then
		worker = nil
		self:Hide()
		local okFinish, err = pcall(Finish, found, report)
		if not okFinish and ns.debug then ns.Print("quests: " .. tostring(err)) end
		if again then
			again = false
			Quests.Soon()
		end
	end
end)

local function Start()
	if not ((IsInGroup() and Quests.On()) or test) then
		lastKey, lastMessages = nil, nil
		return
	end
	if worker then
		again = true
		return
	end
	worker = coroutine.create(Work)
	driver:Show()
end

local soonTimer
-- Look again soon. sendAnyway: send even if nothing changed.
function Quests.Soon(sendAnyway, delay)
	if sendAnyway then force = true end
	if soonTimer then return end
	soonTimer = C_Timer.NewTimer(delay or DELAY, function()
		soonTimer = nil
		Start()
	end)
end

-- Someone joined: send them what you last sent (a moment later, so a whole
-- raid doesn't answer at once).
local resend
local function Resend()
	if resend then return end
	if not lastMessages then return Quests.Soon(true) end
	resend = C_Timer.NewTimer(0.5 + math.random() * 2, function()
		resend = nil
		if lastMessages then SendSet(lastMessages) end
	end)
end

local function Hello()
	if not Quests.On() then return end
	TrySend("H")
	Quests.Soon(true)
end

---------------------------------------------------------------------------
-- Receiving
---------------------------------------------------------------------------

local incoming = {} -- [owner] = { seq, quests = { [id] = q } }, a set coming in

local function OnMessage(prefix, text, channel, sender)
	if prefix ~= PREFIX then return end
	if channel ~= "PARTY" and channel ~= "RAID" and channel ~= "INSTANCE_CHAT" then return end
	if ns.IsSecret(text) or ns.IsSecret(sender) or not Quests.On() then return end
	local from = ns.SenderKey(sender)
	if not from then return end
	from = ns.MemberKey(from) or from
	local kind, seq, rest = text:match("^(%a)\t?(%d*)\t?(.*)$")
	if not kind then return end
	if kind == "H" then return Resend() end
	seq = tonumber(seq)
	if not seq then return end
	if kind == "B" then
		incoming[from] = { seq = seq, quests = {} }
		return
	end
	local set = incoming[from]
	if not set or set.seq ~= seq then return end
	if kind == "Q" then
		local id, map, x0, y0, x1, y1, shapes, parts, title = strsplit("\t", rest)
		id = tonumber(id)
		if not id then return end
		set.quests[id] = { id = id, map = tonumber(map), x0 = tonumber(x0), y0 = tonumber(y0), x1 = tonumber(x1),
			y1 = tonumber(y1), shapes = tonumber(shapes), parts = tonumber(parts) or 0,
			title = title or "", chunks = {} }
	elseif kind == "D" then
		local id, part, data = strsplit("\t", rest)
		local q = set.quests[tonumber(id) or 0]
		part = tonumber(part)
		if q and part then q.chunks[part] = data or "" end
	elseif kind == "E" then
		incoming[from] = nil
		local list, n = {}, 0
		for id, q in pairs(set.quests) do
			local complete = true
			for i = 1, q.parts do
				if not q.chunks[i] then complete = false end
			end
			if complete then
				q.data = table.concat(q.chunks)
				list[id] = Decode(q)
				if list[id] then n = n + 1 end
			end
		end
		shared[from] = n > 0 and list or nil
		Redraw()
		if ns.debug then ns.Print(("quests: %d from %s"):format(n, from)) end
	end
end

-- (Called by Core when the group changes.) joined: you just joined one.
function Quests.RosterChanged(joined)
	for owner in pairs(shared) do
		if owner ~= YOU and not ns.InGroup(owner) then shared[owner] = nil end
	end
	if not IsInGroup() then wipe(incoming) end
	if joined then C_Timer.After(2, Hello) end
	Redraw()
	Quests.Soon()
end

-- The switch in the options: off hides theirs and clears yours from them.
function Quests.Changed()
	if Quests.On() then
		Hello()
	else
		for owner in pairs(shared) do
			if owner ~= YOU then shared[owner] = nil end
		end
		wipe(incoming)
		if IsInGroup() then SendSet((Messages({}))) end
		lastKey, lastMessages = nil, nil
		Redraw()
	end
end

---------------------------------------------------------------------------
-- The minimap: each area's triangles in the owner's color (turned with a
-- rotating minimap), cut to the minimap's round shape by its own mask. Drawn
-- on the minimap's border frame, under the border ring, and under the pins
-- and guild dots. Hovering adds the quest to the game's minimap tooltip.
---------------------------------------------------------------------------

local layer -- runs the drawing
local art   -- what the triangles are drawn on: the border frame, else layer
local mask  -- the minimap's round shape
local hooked -- the game's minimap tooltip gets the quests added to it
local tris, spots, drawn = {}, {}, {}

-- A map's place in the world: its continent, the world position of its top
-- left corner (north, west), and how far north and west one whole map width
-- (du) or height (dv) goes.
local worlds = {} -- [map] = { cont, north, west, du, dv } or false
local function World(map)
	local w = worlds[map]
	if w == nil then
		w = false
		if C_Map and C_Map.GetWorldPosFromMapPos and CreateVector2D then
			local ok0, c0, p0 = pcall(C_Map.GetWorldPosFromMapPos, map, CreateVector2D(0, 0))
			local ok1, c1, p1 = pcall(C_Map.GetWorldPosFromMapPos, map, CreateVector2D(0.5, 0.5))
			if ok0 and ok1 and c0 and p0 and p1 and c0 == c1 then
				local n0, w0 = p0:GetXY()
				local n1, w1 = p1:GetXY()
				w = { cont = c0, north = n0, west = w0, du = (w1 - w0) * 2, dv = (n1 - n0) * 2 }
			end
		end
		worlds[map] = w
	end
	return w or nil
end

-- Stretches the triangle texture t into the triangle a, b, c (offsets from
-- point on rel, y up): t covers the triangle's box, and its texture
-- coordinates are turned so the texture's triangle lands on a, b, c.
-- False if the triangle is too thin to draw.
local function PlaceTriangle(t, rel, point, ax, ay, bx, by, cx, cy)
	local left, right = min(ax, bx, cx), max(ax, bx, cx)
	local bottom, top = min(ay, by, cy), max(ay, by, cy)
	if right - left < 0.01 or top - bottom < 0.01 then return false end
	local e1x, e1y, e2x, e2y = bx - ax, by - ay, cx - ax, cy - ay
	local det = e1x * e2y - e1y * e2x
	if math.abs(det) < 1e-6 then return false end
	local k = 1 - 2 * TRI_MARGIN
	-- A spot as a share of the way along a-b (s) and a-c (t), on the texture.
	local function Tex(x, y)
		local dx, dy = x - ax, y - ay
		return TRI_MARGIN + (dx * e2y - dy * e2x) / det * k, TRI_MARGIN + (e1x * dy - e1y * dx) / det * k
	end
	local ulx, uly = Tex(left, top)
	local llx, lly = Tex(left, bottom)
	local urx, ury = Tex(right, top)
	local lrx, lry = Tex(right, bottom)
	t:ClearAllPoints()
	t:SetPoint("TOPLEFT", rel, point, left, top)
	t:SetPoint("BOTTOMRIGHT", rel, point, right, bottom)
	t:SetTexCoord(ulx, uly, llx, lly, urx, ury, lrx, lry)
	return true
end

-- The polygon pts (x1, y1, x2, y2, ...) cut to the square -half..half: the
-- mask only cuts inside its own square (past it, its edge is stretched out).
local function ClipToSquare(pts, half)
	for edge = 1, 4 do
		local n = #pts
		if n < 6 then return pts end
		local axis = edge <= 2 and 1 or 2          -- 1: x, 2: y
		local sign = edge % 2 == 1 and 1 or -1     -- keep sign * value <= half
		local out = {}
		local px, py = pts[n - 1], pts[n]
		local pin = sign * (axis == 1 and px or py) <= half
		for i = 1, n, 2 do
			local x, y = pts[i], pts[i + 1]
			local inside = sign * (axis == 1 and x or y) <= half
			if inside ~= pin then
				local a, b = axis == 1 and px or py, axis == 1 and x or y
				local k = (sign * half - a) / (b - a)
				out[#out + 1] = px + (x - px) * k
				out[#out + 1] = py + (y - py) * k
			end
			if inside then
				out[#out + 1] = x
				out[#out + 1] = y
			end
			px, py, pin = x, y, inside
		end
		pts = out
	end
	return pts
end

local function NewTriangle(parent, masked)
	local t = parent:CreateTexture(nil, "ARTWORK")
	t:SetTexture(TRIANGLE, "CLAMP", "CLAMP", "LINEAR")
	if masked then t:AddMaskTexture(masked) end
	return t
end

local function GetTri(n)
	local t = tris[n]
	if not t then
		t = NewTriangle(art, mask)
		tris[n] = t
	end
	return t
end

local function GetSpot(n)
	local t = spots[n]
	if not t then
		t = art:CreateTexture(nil, "ARTWORK")
		t:SetTexture(SPOT_TEXTURE)
		if mask then t:AddMaskTexture(mask) end
		spots[n] = t
	end
	return t
end

local function HideFrom(nTris, nSpots)
	for i = nTris + 1, #tris do tris[i]:Hide() end
	for i = nSpots + 1, #spots do spots[i]:Hide() end
end

-- What the cursor is over: the drawn quests it's inside.
local function Hovered(half)
	if not Minimap:IsMouseOver() then return nil end
	local scale = Minimap:GetEffectiveScale()
	local cx, cy = GetCursorPosition()
	local mx, my = Minimap:GetCenter()
	if not (mx and cx) then return nil end
	local x, y = cx / scale - mx, cy / scale - my
	if x * x + y * y > half * half then return nil end
	local found = {}
	for _, d in ipairs(drawn) do
		local q = d.quest
		local inside = false
		if q.point then
			local sx, sy = x - (d.ox + q.x0 * d.ux + q.y0 * d.vx), y - (d.oy + q.x0 * d.uy + q.y0 * d.vy)
			inside = sx * sx + sy * sy <= d.spot * d.spot
		else
			local det = d.ux * d.vy - d.uy * d.vx
			if det ~= 0 then
				local px, py = x - d.ox, y - d.oy
				inside = InArea(q, (px * d.vy - py * d.vx) / det, (d.ux * py - d.uy * px) / det)
			end
		end
		if inside then found[#found + 1] = d end
	end
	return found
end

-- The quests under the cursor (found), in a tooltip owned by owner.
local function Tooltip(found, owner)
	owner = owner or layer
	if found and #found > 0 then
		if GameTooltip:IsShown() and not GameTooltip:IsOwned(owner) then return end
		GameTooltip:SetOwner(owner, "ANCHOR_CURSOR")
		for i, d in ipairs(found) do
			local title = d.quest.title or ("Quest " .. d.quest.id)
			if i == 1 then GameTooltip:SetText(title, 1, 0.82, 0) else GameTooltip:AddLine(title, 1, 0.82, 0) end
			GameTooltip:AddLine(d.owner == YOU and "You" or d.owner, ns.OwnerColor(Owner(d.owner)))
		end
		GameTooltip:Show()
	elseif GameTooltip:IsOwned(owner) then
		GameTooltip:Hide()
	end
end

-- What the minimap was last drawn for (nothing moved: nothing to redraw).
local drawnFor = {}

local function Draw()
	local map, px, py
	if next(shared) then map, px, py = ns.PlayerPos() end
	local pw = map and World(map)
	if not pw then
		wipe(drawn)
		wipe(drawnFor)
		HideFrom(0, 0)
		Tooltip(nil)
		return
	end
	local half = Minimap:GetWidth() / 2
	local perYard = half / ns.Minimap.Radius()
	local facing = ns.Minimap.Facing()
	local now = GetTime()
	local f = drawnFor
	if f.map == map and f.px == px and f.py == py and f.half == half and f.perYard == perYard
		and f.facing == facing and f.version == version and now - f.t < 1 then
		if not hooked then Tooltip(Hovered(half)) end
		return
	end
	f.map, f.px, f.py, f.half, f.perYard, f.facing, f.version, f.t = map, px, py, half, perYard, facing, version, now
	wipe(drawn)
	local cont = pw.cont
	local pn, pwest = pw.north + pw.dv * py, pw.west + pw.du * px
	local cos, sin = 1, 0
	if facing then cos, sin = math.cos(facing), math.sin(facing) end
	-- (east, north) yards to minimap offsets, turned with the minimap.
	local function Turn(east, north)
		if facing then east, north = east * cos + north * sin, -east * sin + north * cos end
		return east * perYard, north * perYard
	end
	local nTris, nSpots = 0, 0
	for owner, list in pairs(shared) do
		local r, g, b = ns.OwnerColor(Owner(owner))
		for id, q in pairs(list) do
			local w = World(q.map)
			local mine = owner ~= YOU and C_QuestLog.IsOnQuest and C_QuestLog.IsOnQuest(id)
			if w and w.cont == cont and not mine then
				-- The quest map's corner, and its across (u) and down (v), as minimap
				-- offsets: a spot (u, v) on that map is at o + u * U + v * V.
				local ox, oy = Turn(pwest - w.west, w.north - pn)
				local ux, uy = Turn(-w.du, 0)
				local vx, vy = Turn(0, w.dv)
				local d = { owner = owner, quest = q, ox = ox, oy = oy, ux = ux, uy = uy, vx = vx, vy = vy }
				if q.point then
					local size = SPOT_YARDS * perYard
					local sx, sy = ox + q.x0 * ux + q.y0 * vx, oy + q.x0 * uy + q.y0 * vy
					-- (cut to the minimap's square, as the triangles)
					local left, right = max(sx - size, -half), min(sx + size, half)
					local bottom, top = max(sy - size, -half), min(sy + size, half)
					if sqrt(sx * sx + sy * sy) - size < half and right > left and top > bottom then
						nSpots = nSpots + 1
						local t = GetSpot(nSpots)
						t:SetVertexColor(r, g, b, ALPHA)
						t:ClearAllPoints()
						t:SetPoint("TOPLEFT", Minimap, "CENTER", left, top)
						t:SetPoint("BOTTOMRIGHT", Minimap, "CENTER", right, bottom)
						local s2 = size * 2
						t:SetTexCoord((left - sx + size) / s2, (right - sx + size) / s2,
							(sy + size - top) / s2, (sy + size - bottom) / s2)
						t:Show()
						d.spot = size
						drawn[#drawn + 1] = d
					end
				else
					-- Skip it whole if its box is nowhere near the minimap.
					local cu, cv = (q.x0 + q.x1) / 2, (q.y0 + q.y1) / 2
					local cx, cy = ox + cu * ux + cv * vx, oy + cu * uy + cv * vy
					local hw, hh = (q.x1 - q.x0) / 2, (q.y1 - q.y0) / 2
					local reach = sqrt((hw * ux) ^ 2 + (hw * uy) ^ 2) + sqrt((hh * vx) ^ 2 + (hh * vy) ^ 2)
					if sqrt(cx * cx + cy * cy) - reach < half then
						for _, tri in ipairs(q.tris) do
							local ax, ay = ox + tri[1] * ux + tri[2] * vx, oy + tri[1] * uy + tri[2] * vy
							local bx, by = ox + tri[3] * ux + tri[4] * vx, oy + tri[3] * uy + tri[4] * vy
							local tx, ty = ox + tri[5] * ux + tri[6] * vx, oy + tri[5] * uy + tri[6] * vy
							-- (not one wholly off the minimap: past its edge on one side)
							local far = min(ax, bx, tx) > half or max(ax, bx, tx) < -half
								or min(ay, by, ty) > half or max(ay, by, ty) < -half
							if not far then
								local pts = { ax, ay, bx, by, tx, ty }
								if max(math.abs(ax), math.abs(bx), math.abs(tx),
									math.abs(ay), math.abs(by), math.abs(ty)) > half then
									pts = ClipToSquare(pts, half)
								end
								-- (what's left: a fan of triangles from its first corner)
								for i = 3, #pts - 3, 2 do
									local t = GetTri(nTris + 1)
									if PlaceTriangle(t, Minimap, "CENTER", pts[1], pts[2],
										pts[i], pts[i + 1], pts[i + 2], pts[i + 3]) then
										nTris = nTris + 1
										t:SetVertexColor(r, g, b, ALPHA)
										t:Show()
									end
								end
							end
						end
						drawn[#drawn + 1] = d
					end
				end
			end
		end
	end
	HideFrom(nTris, nSpots)
	if not hooked then Tooltip(Hovered(half)) end
end

-- The game's minimap tooltip, refilled every frame the cursor is over the
-- minimap: add the quests under the cursor.
local function AddToTooltip(tt)
	local found = Hovered(Minimap:GetWidth() / 2)
	if not found or #found == 0 then return end
	for _, d in ipairs(found) do
		local title = d.quest.title or ("Quest " .. d.quest.id)
		if tt:NumLines() == 0 then tt:SetText(title, 1, 0.82, 0) else tt:AddLine(title, 1, 0.82, 0) end
		tt:AddLine(d.owner == YOU and "You" or d.owner, ns.OwnerColor(Owner(d.owner)))
	end
	tt:Show()
end

local function Setup()
	if layer or not Minimap then return end
	layer = CreateFrame("Frame", nil, Minimap)
	layer:SetAllPoints(Minimap)
	layer:SetFrameLevel(Minimap:GetFrameLevel() + 2) -- (the pins are at +5)
	-- The border frame (a child of the minimap), under its ring (OVERLAY).
	art = (MinimapBackdrop and MinimapBackdrop.CreateTexture and MinimapBackdrop:GetParent() == Minimap) and MinimapBackdrop or layer
	-- Cut to the minimap's own round shape.
	mask = art.CreateMaskTexture and art:CreateMaskTexture() or nil
	if mask then
		mask:SetAllPoints(Minimap)
		if C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(MASK_ATLAS) then
			mask:SetAtlas(MASK_ATLAS)
		else
			mask:SetTexture(SPOT_TEXTURE, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
		end
	end
	if GameTooltip.SetMinimapMouseover and Minimap_OnUpdate then
		hooksecurefunc(GameTooltip, "SetMinimapMouseover", function(tt)
			local ok, err = pcall(AddToTooltip, tt)
			if not ok and ns.debug then ns.Print("quests: " .. tostring(err)) end
		end)
		hooked = true
	end
	local elapsed = 0
	layer:SetScript("OnUpdate", function(_, dt)
		elapsed = elapsed + dt
		if elapsed < INTERVAL then return end
		elapsed = 0
		local ok, err = pcall(Draw)
		if not ok and ns.debug then ns.Print("quests: " .. tostring(err)) end
	end)
end

---------------------------------------------------------------------------
-- The world map: the same triangles, on the map's canvas (so they zoom with
-- it), under the pins. Map.lua redraws it when the map changes.
---------------------------------------------------------------------------

local mapLayer, mapWM
local mapTris, mapSpots, mapDrawn = {}, {}, {}

-- Over an area on the world map: its tooltip.
local function MapHover()
	if not (mapWM and mapWM:IsShown() and mapLayer:IsMouseOver()) then return Tooltip(nil, mapLayer) end
	local x, y = mapWM:GetNormalizedCursorPosition()
	if not x then return Tooltip(nil, mapLayer) end
	local found = {}
	for _, d in ipairs(mapDrawn) do
		local q = d.quest
		local u, v = (x - d.au) / d.bu, (y - d.av) / d.bv
		local inside
		if q.point then
			local dx, dy = (u - q.x0) * d.w.du, (v - q.y0) * d.w.dv
			inside = dx * dx + dy * dy <= SPOT_YARDS * SPOT_YARDS
		else
			inside = InArea(q, u, v)
		end
		if inside then found[#found + 1] = d end
	end
	Tooltip(found, mapLayer)
end

-- Draws your group's quests on the map's canvas, showing map.
function Quests.DrawMap(WM, canvas, map)
	mapWM = WM
	if not mapLayer then
		mapLayer = CreateFrame("Frame", nil, canvas)
		mapLayer:SetAllPoints(canvas)
		local elapsed = 0
		mapLayer:SetScript("OnUpdate", function(_, dt)
			elapsed = elapsed + dt
			if elapsed < INTERVAL then return end
			elapsed = 0
			pcall(MapHover)
		end)
		-- The map closing stops the hover checks: take the tooltip down with it.
		mapLayer:SetScript("OnHide", function(self)
			if GameTooltip:IsOwned(self) then GameTooltip:Hide() end
		end)
	end
	wipe(mapDrawn)
	local nTris, nSpots = 0, 0
	local dw = map and next(shared) and World(map)
	if dw and dw.du ~= 0 and dw.dv ~= 0 then
		local mgr = WM.GetPinFrameLevelsManager and WM:GetPinFrameLevelsManager()
		local okLevel, level = false, nil
		if mgr and mgr.GetValidFrameLevel then
			okLevel, level = pcall(mgr.GetValidFrameLevel, mgr, "PIN_FRAME_LEVEL_QUEST_BLOB")
		end
		-- (the game's own quest areas' level; else just under where Map.lua puts the pins)
		mapLayer:SetFrameLevel((okLevel and type(level) == "number") and level or canvas:GetFrameLevel() + 90)
		local W, H = canvas:GetWidth(), canvas:GetHeight()
		for owner, list in pairs(shared) do
			local r, g, b = ns.OwnerColor(Owner(owner))
			for id, q in pairs(list) do
				local w = World(q.map)
				local mine = owner ~= YOU and C_QuestLog.IsOnQuest and C_QuestLog.IsOnQuest(id)
				if w and w.cont == dw.cont and not mine then
					-- A spot (u, v) on the quest's map is at (au + u * bu, av + v * bv) on this one.
					local d = { owner = owner, quest = q, w = w,
						au = (w.west - dw.west) / dw.du, bu = w.du / dw.du,
						av = (w.north - dw.north) / dw.dv, bv = w.dv / dw.dv }
					mapDrawn[#mapDrawn + 1] = d
					if q.point then
						local size = SPOT_YARDS / math.abs(dw.du) * W
						nSpots = nSpots + 1
						local t = mapSpots[nSpots]
						if not t then
							t = mapLayer:CreateTexture(nil, "ARTWORK")
							t:SetTexture(SPOT_TEXTURE)
							mapSpots[nSpots] = t
						end
						t:SetVertexColor(r, g, b, ALPHA)
						t:SetSize(size * 2, size * 2)
						t:ClearAllPoints()
						t:SetPoint("CENTER", canvas, "TOPLEFT", (d.au + q.x0 * d.bu) * W, -(d.av + q.y0 * d.bv) * H)
						t:Show()
					else
						-- (canvas offsets from its top left: x right, y up)
						local function At(u, v) return (d.au + u * d.bu) * W, -(d.av + v * d.bv) * H end
						for _, tri in ipairs(q.tris) do
							local t = mapTris[nTris + 1]
							if not t then
								t = NewTriangle(mapLayer)
								mapTris[nTris + 1] = t
							end
							local ax, ay = At(tri[1], tri[2])
							local bx, by = At(tri[3], tri[4])
							local cx, cy = At(tri[5], tri[6])
							if PlaceTriangle(t, canvas, "TOPLEFT", ax, ay, bx, by, cx, cy) then
								nTris = nTris + 1
								t:SetVertexColor(r, g, b, ALPHA)
								t:Show()
							end
						end
					end
				end
			end
		end
	end
	for i = nTris + 1, #mapTris do mapTris[i]:Hide() end
	for i = nSpots + 1, #mapSpots do mapSpots[i]:Hide() end
end

---------------------------------------------------------------------------
-- Test mode and the status (/fwp test, /fwp quests)
---------------------------------------------------------------------------

function Quests.Test()
	test = not test
	if not test then
		shared[YOU] = nil
		Redraw()
	end
	Quests.Soon(false, 0)
	ns.Print(test and "test on: your own quest's area shows on your map and minimap." or "test off.")
end

function Quests.PrintStatus()
	if not Quests.On() then
		ns.Print("group quest areas are off (options).")
		return
	end
	local report = Quests.report
	if report then
		ns.Print(("your quest (%s):"):format(report.where))
		if #report.lines == 0 then print("  none followed") end
		for _, line in ipairs(report.lines) do print("  " .. line) end
	else
		ns.Print(IsInGroup() and "your quest: not looked at yet." or "not in a group (/fwp test to try it alone).")
	end
	for owner, list in pairs(shared) do
		if owner ~= YOU then
			local names = {}
			for id, q in pairs(list) do names[#names + 1] = q.title or ("quest " .. id) end
			table.sort(names)
			print(("  %s: %s"):format(owner, table.concat(names, ", ")))
		end
	end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

local events = CreateFrame("Frame")
for _, event in ipairs({ "PLAYER_LOGIN", "PLAYER_ENTERING_WORLD", "CHAT_MSG_ADDON", "ZONE_CHANGED_NEW_AREA",
	"ZONE_CHANGED", "ZONE_CHANGED_INDOORS", "QUEST_WATCH_LIST_CHANGED", "QUEST_LOG_UPDATE", "QUEST_POI_UPDATE",
	"SUPER_TRACKING_CHANGED" }) do
	pcall(events.RegisterEvent, events, event)
end
events:SetScript("OnEvent", function(_, event, ...)
	if event == "CHAT_MSG_ADDON" then
		OnMessage(...)
	elseif event == "PLAYER_LOGIN" then
		local register = (C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix) or RegisterAddonMessagePrefix
		if register then pcall(register, PREFIX) end
		Setup()
	elseif event == "PLAYER_ENTERING_WORLD" then
		local isLogin, isReload = ...
		if (isLogin or isReload) and IsInGroup() then C_Timer.After(3, Hello) end
		Quests.Soon()
	else
		Quests.Soon()
	end
end)
