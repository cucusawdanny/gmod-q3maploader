-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III Mount: reader for the bot navigation file (maps/<name>.aas, aasfile.h / be_aas_file.c).
-- Only the reachability lump is used: Quake III's own list of how a bot gets from one area to the next
-- (walk, jump, walk off a ledge, jump pad, teleport, rocket jump...), with start and end points.

Q3MAP = Q3MAP or {}

local sbyte = string.byte
local i32, f32 = Q3MAP.i32, Q3MAP.f32

Q3MAP.TRAVEL_WALK, Q3MAP.TRAVEL_CROUCH, Q3MAP.TRAVEL_BARRIERJUMP, Q3MAP.TRAVEL_JUMP = 2, 3, 4, 5
Q3MAP.TRAVEL_LADDER, Q3MAP.TRAVEL_WALKOFFLEDGE, Q3MAP.TRAVEL_SWIM, Q3MAP.TRAVEL_WATERJUMP = 6, 7, 8, 9
Q3MAP.TRAVEL_TELEPORT, Q3MAP.TRAVEL_ELEVATOR, Q3MAP.TRAVEL_ROCKETJUMP, Q3MAP.TRAVEL_BFGJUMP = 10, 11, 12, 13
Q3MAP.TRAVEL_JUMPPAD, Q3MAP.TRAVEL_FUNCBOB = 18, 19
Q3MAP.TRAVEL_NAMES = { [2] = "walk", [3] = "crouch", [4] = "barrierjump", [5] = "jump", [6] = "ladder", [7] = "walkoffledge",
	[8] = "swim", [9] = "waterjump", [10] = "teleport", [11] = "elevator", [12] = "rocketjump", [13] = "bfgjump",
	[14] = "grapple", [18] = "jumppad", [19] = "funcbob" }

local HEADER = 12 + 14 * 8
local REACH_LUMP, REACH_SIZE = 9, 44

function Q3MAP.ParseAAS(data)
	if not data or #data < HEADER then return nil, "no aas file" end
	if string.sub(data, 1, 4) ~= "EAAS" then return nil, "not an AAS file" end
	local version = i32(data, 5)
	if version ~= 4 and version ~= 5 then return nil, "unsupported AAS version " .. version end
	-- version 5 scrambles the header after ident and version (AAS_DData: byte i ^= i * 119)
	local hdr = {}
	for i = 0, HEADER - 9 do
		local b = sbyte(data, 9 + i)
		if version == 5 then b = bit.bxor(b, (i * 119) % 256) end
		hdr[i] = b
	end
	local function hint(o) -- little endian int at header offset o (after the 8 clear bytes)
		local v = hdr[o] + hdr[o + 1] * 256 + hdr[o + 2] * 65536 + hdr[o + 3] * 16777216
		if v >= 2147483648 then v = v - 4294967296 end
		return v
	end
	local ofs, len = hint(4 + REACH_LUMP * 8), hint(8 + REACH_LUMP * 8)
	if ofs < 0 or len < 0 or ofs + len > #data then return nil, "bad reachability lump" end
	local reach = {}
	for i = 1, len / REACH_SIZE - 1 do -- (entry 0 is a dummy)
		local o = ofs + i * REACH_SIZE + 1
		local b1, b2, b3, b4 = sbyte(data, o + 36, o + 39)
		local tt = b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
		local t1, t2 = sbyte(data, o + 40, o + 41)
		-- (face / edge: raw facenum / edgenum. For func_bobbing links the face holds the BSP model number (low 16
		-- bits) and the spawnflags (high 16), the edge the start / end coordinate along the axis (high / low 16
		-- bits, signed); for elevator links the face's low 16 bits are the model number)
		reach[#reach + 1] = { area = i32(data, o), toArea = i32(data, o), face = i32(data, o + 4), edge = i32(data, o + 8), sx = f32(data, o + 12), sy = f32(data, o + 16), sz = f32(data, o + 20),
			ex = f32(data, o + 24), ey = f32(data, o + 28), ez = f32(data, o + 32), type = tt % 16777216, time = t1 + t2 * 256 }
	end
	local aas = { version = version, reach = reach }
	local function lump(n, size)
		local o, l = hint(4 + n * 8), hint(8 + n * 8)
		if o < 0 or l < 0 or o + l > #data then return 0, 0 end
		return o + 1, l / size
	end
	-- areas (lump 7: 48 bytes) and their settings (lump 8: 28 bytes): the graph a route search runs on
	local ao, an = lump(7, 48)
	local so, sn = lump(8, 28)
	local areas = {}
	for i = 1, math.min(an, sn) - 1 do
		local o, q = ao + i * 48, so + i * 28
		local first, num = i32(data, q + 24), i32(data, q + 20)
		local a = { mins = { f32(data, o + 12), f32(data, o + 16), f32(data, o + 20) }, maxs = { f32(data, o + 24), f32(data, o + 28), f32(data, o + 32) },
			center = { f32(data, o + 36), f32(data, o + 40), f32(data, o + 44) },
			contents = i32(data, q), flags = i32(data, q + 4), presence = i32(data, q + 8), cluster = i32(data, q + 12), reach = {} }
		-- its reachabilities: entries first .. first + num - 1 of the lump (entry 0 is the dummy, so index = entry)
		for r = first, first + num - 1 do
			if reach[r] then
				a.reach[#a.reach + 1] = r
				reach[r].fromArea = i
			end
		end
		areas[i] = a
	end
	aas.areas = areas
	-- the bsp tree for "which area is this point in" (lump 10 nodes: 12 bytes, lump 2 planes: 20 bytes)
	local no, nn = lump(10, 12)
	local po, pn = lump(2, 20)
	local nodes, planes = {}, {}
	for i = 0, nn - 1 do
		local o = no + i * 12
		nodes[i] = { i32(data, o), i32(data, o + 4), i32(data, o + 8) }
	end
	for i = 0, pn - 1 do
		local o = po + i * 20
		planes[i] = { f32(data, o), f32(data, o + 4), f32(data, o + 8), f32(data, o + 12) }
	end
	aas.nodes, aas.planes = nodes, planes
	return aas
end

-- AAS_PointAreaNum: the area a Quake III point is in (0: solid / outside)
function Q3MAP.AASPointArea(aas, x, y, z)
	local nodes, planes = aas.nodes, aas.planes
	local n = 1
	for _ = 1, 4096 do
		if n <= 0 then return -n end
		local node = nodes[n]
		if not node then return 0 end
		local pl = planes[node[1]]
		if not pl then return 0 end
		if pl[1] * x + pl[2] * y + pl[3] * z - pl[4] > 0 then n = node[2] else n = node[3] end
	end
	return 0
end

-- the area of a point that may sit a little off (an entity origin, a body on the ground): tries nearby heights
-- (BotFuzzyPointReachabilityArea: an area a bot can leave is wanted, so the ones with reachabilities come first:
-- the point itself, then 8 units around it and 12 up / down, nearest first; then further up and down. An area
-- without reachabilities is only the answer when there is no other.)
local FUZZY
function Q3MAP.AASFindArea(aas, x, y, z)
	if not FUZZY then
		FUZZY = { { 0, 0, 0 } }
		for _, dz in ipairs({ 0, 12, -12 }) do
			for _, dx in ipairs({ 0, -8, 8 }) do
				for _, dy in ipairs({ 0, -8, 8 }) do
					if dx ~= 0 or dy ~= 0 or dz ~= 0 then FUZZY[#FUZZY + 1] = { dx, dy, dz } end
				end
			end
		end
		table.sort(FUZZY, function(a, b) return a[1] * a[1] + a[2] * a[2] + a[3] * a[3] < b[1] * b[1] + b[2] * b[2] + b[3] * b[3] end)
		for _, dz in ipairs({ 8, 16, -8, 32, -16, 48 }) do FUZZY[#FUZZY + 1] = { 0, 0, dz } end
	end
	local first = 0
	for _, o in ipairs(FUZZY) do
		local a = Q3MAP.AASPointArea(aas, x + o[1], y + o[2], z + o[3])
		local area = a > 0 and aas.areas[a]
		if area then
			if #area.reach > 0 then return a end
			if first == 0 then first = a end
		end
	end
	return first
end
