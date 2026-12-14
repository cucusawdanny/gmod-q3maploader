-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III Mount: IBSP v46 reader (qfiles.h). Everything stays in Quake III units and axes
-- (X forward, Y left, Z up: the same handedness as Source, so only scale + offset are applied later).

Q3MAP = Q3MAP or {}

local sbyte, ssub = string.byte, string.sub
local floor = math.floor

local function i32(s, o)
	local a, b, c, d = sbyte(s, o, o + 3)
	local v = a + b * 256 + c * 65536 + d * 16777216
	if v >= 2147483648 then v = v - 4294967296 end
	return v
end
local function f32(s, o)
	local b1, b2, b3, b4 = sbyte(s, o, o + 3)
	local exp = (b4 % 128) * 2 + floor(b3 / 128)
	local mant = (b3 % 128) * 65536 + b2 * 256 + b1
	if exp == 0 then
		if mant == 0 then return 0 end
		local v = mant / 8388608 * 2 ^ -126
		return b4 >= 128 and -v or v
	elseif exp == 255 then
		return 0
	end
	local v = (1 + mant / 8388608) * 2 ^ (exp - 127)
	return b4 >= 128 and -v or v
end
local function cstr(s, o, len)
	local t = ssub(s, o, o + len - 1)
	local z = string.find(t, "\0", 1, true)
	return z and ssub(t, 1, z - 1) or t
end
Q3MAP.i32, Q3MAP.f32 = i32, f32

-- contents / surface flags (surfaceflags.h)
Q3MAP.CONTENTS_SOLID = 1
Q3MAP.CONTENTS_LAVA = 8
Q3MAP.CONTENTS_SLIME = 16
Q3MAP.CONTENTS_WATER = 32
Q3MAP.CONTENTS_FOG = 64
Q3MAP.CONTENTS_PLAYERCLIP = 0x10000
Q3MAP.CONTENTS_MONSTERCLIP = 0x20000
Q3MAP.CONTENTS_NODROP = 0x80000000
Q3MAP.SURF_NODAMAGE = 0x1
Q3MAP.SURF_SLICK = 0x2
Q3MAP.SURF_SKY = 0x4
Q3MAP.SURF_LADDER = 0x8
Q3MAP.SURF_NOIMPACT = 0x10
Q3MAP.SURF_NODRAW = 0x80
Q3MAP.SURF_NOLIGHTMAP = 0x400

Q3MAP.VERT_STRIDE = 14 -- x y z  s t  lm_s lm_t  nx ny nz  r g b a
Q3MAP.LIGHTMAP_SIZE = 128

-- "{ "key" "value" ... } { ... }" -> array of key/value tables (keys lower case)
function Q3MAP.ParseEntities(text)
	local ents = {}
	for block in string.gmatch(text, "%b{}") do
		local e = {}
		for k, v in string.gmatch(block, "\"([^\"]*)\"%s*\"([^\"]*)\"") do e[string.lower(k)] = v end
		ents[#ents + 1] = e
	end
	return ents
end

-- cluster of the leaf a Quake III point is in (-1: outside the map / in solid)
function Q3MAP.PointCluster(bsp, x, y, z)
	local planes, nodePlane, front, back = bsp.planes, bsp.nodePlane, bsp.nodeFront, bsp.nodeBack
	if not nodePlane or not nodePlane[0] then return -1 end
	local n = 0
	for _ = 1, 4096 do
		local k = nodePlane[n] * 4
		if planes[k + 1] * x + planes[k + 2] * y + planes[k + 3] * z - planes[k + 4] >= 0 then n = front[n] else n = back[n] end
		if n < 0 then return bsp.leafCluster[-(n + 1)] or -1 end
	end
	return -1
end

-- can cluster `to` be seen from cluster `from` (the map's precomputed visibility)
function Q3MAP.ClusterVisible(bsp, from, to)
	if not bsp.visData or from < 0 or to < 0 then return true end
	local b = sbyte(bsp.visData, from * bsp.visSize + floor(to / 8) + 1)
	if not b then return true end
	return floor(b / 2 ^ (to % 8)) % 2 == 1
end

-- Light at a Quake III point from the map's light grid (R_SetupEntityLightingGrid): ambient r g b, directed
-- r g b (0..255 each) and the direction towards the light. nil when the map has no grid or the point is in
-- the dark of a wall on every side.
function Q3MAP.GridLight(bsp, x, y, z)
	local data = bsp.gridData
	if not data then return nil end
	local gs, go, gb = bsp.gridSize, bsp.gridOrigin, bsp.gridBounds
	local p = { x, y, z }
	local pos, frac = {}, {}
	for i = 1, 3 do
		local v = (p[i] - go[i]) / gs[i]
		pos[i] = floor(v)
		frac[i] = v - pos[i]
		if pos[i] < 0 then pos[i], frac[i] = 0, 0 elseif pos[i] >= gb[i] - 1 then pos[i], frac[i] = gb[i] - 1, 0 end
	end
	local step = { 8, 8 * gb[1], 8 * gb[1] * gb[2] }
	local base = (pos[1] + pos[2] * gb[1] + pos[3] * gb[1] * gb[2]) * 8
	local ar, ag, ab, dr, dg, db, nx, ny, nz, total = 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
	for i = 0, 7 do
		local factor, o, ok = 1, base, true
		for j = 1, 3 do
			if floor(i / 2 ^ (j - 1)) % 2 == 1 then
				factor = factor * frac[j]
				o = o + step[j]
				if pos[j] + 1 >= gb[j] then ok = false end
			else
				factor = factor * (1 - frac[j])
			end
		end
		if ok and factor > 0 then
			local a1, a2, a3, d1, d2, d3, lng, lat = sbyte(data, o + 1, o + 8)
			if a1 and a1 + a2 + a3 > 0 then -- (a sample inside a wall is black: left out)
				total = total + factor
				ar, ag, ab = ar + factor * a1, ag + factor * a2, ab + factor * a3
				dr, dg, db = dr + factor * d1, dg + factor * d2, db + factor * d3
				local la, lo = lat * math.pi / 128, lng * math.pi / 128
				nx, ny, nz = nx + factor * math.cos(la) * math.sin(lo), ny + factor * math.sin(la) * math.sin(lo), nz + factor * math.cos(lo)
			end
		end
	end
	if total <= 0 then return nil end
	local s = 1 / total
	local len = math.sqrt(nx * nx + ny * ny + nz * nz)
	if len < 0.001 then nx, ny, nz, len = 0, 0, 1, 1 end
	return ar * s, ag * s, ab * s, dr * s, dg * s, db * s, nx / len, ny / len, nz / len
end

-- data: the whole .bsp file. yield (optional) is called between lumps so a coroutine can spread the work.
function Q3MAP.ParseBSP(data, yield)
	if ssub(data, 1, 4) ~= "IBSP" then return nil, "not a Quake III BSP" end
	local version = i32(data, 5)
	if version ~= 46 and version ~= 47 then return nil, "unsupported BSP version " .. version end
	local lumpOfs, lumpLen = {}, {}
	for i = 0, 16 do
		lumpOfs[i] = i32(data, 9 + i * 8) + 1
		lumpLen[i] = i32(data, 13 + i * 8)
	end
	local bsp = { version = version }
	local step = yield or function() end

	bsp.entities = Q3MAP.ParseEntities(cstr(data, lumpOfs[0], lumpLen[0]))

	local shaders = {}
	for i = 0, lumpLen[1] / 72 - 1 do
		local o = lumpOfs[1] + i * 72
		local name = string.lower(string.gsub(cstr(data, o, 64), "\\", "/"))
		shaders[i] = { name = name, flags = i32(data, o + 64), contents = i32(data, o + 68) }
	end
	bsp.shaders = shaders

	local planes = {}  -- flat: nx ny nz d
	local np = lumpLen[2] / 16
	for i = 0, np - 1 do
		local o = lumpOfs[2] + i * 16
		local k = i * 4
		planes[k + 1], planes[k + 2], planes[k + 3], planes[k + 4] = f32(data, o), f32(data, o + 4), f32(data, o + 8), f32(data, o + 12)
	end
	bsp.planes, bsp.numPlanes = planes, np
	step()

	local models = {}
	for i = 0, lumpLen[7] / 40 - 1 do
		local o = lumpOfs[7] + i * 40
		models[i] = {
			mins = { f32(data, o), f32(data, o + 4), f32(data, o + 8) },
			maxs = { f32(data, o + 12), f32(data, o + 16), f32(data, o + 20) },
			face = i32(data, o + 24), numFaces = i32(data, o + 28),
			brush = i32(data, o + 32), numBrushes = i32(data, o + 36),
		}
	end
	bsp.models = models

	local brushes = {}
	for i = 0, lumpLen[8] / 12 - 1 do
		local o = lumpOfs[8] + i * 12
		brushes[i] = { side = i32(data, o), numSides = i32(data, o + 4), shader = i32(data, o + 8) }
	end
	bsp.brushes = brushes

	local sidePlane, sideShader = {}, {}
	for i = 0, lumpLen[9] / 8 - 1 do
		local o = lumpOfs[9] + i * 8
		sidePlane[i], sideShader[i] = i32(data, o), i32(data, o + 4)
	end
	bsp.sidePlane, bsp.sideShader = sidePlane, sideShader
	step()

	local nv = lumpLen[10] / 44
	local verts = {}
	local ofs = lumpOfs[10]
	for i = 0, nv - 1 do
		local o = ofs + i * 44
		local k = i * 14
		for j = 0, 9 do verts[k + j + 1] = f32(data, o + j * 4) end
		verts[k + 11], verts[k + 12], verts[k + 13], verts[k + 14] = sbyte(data, o + 40, o + 43)
		if i % 20000 == 19999 then step() end
	end
	bsp.verts, bsp.numVerts = verts, nv
	step()

	local nmv = lumpLen[11] / 4
	local meshverts = {}
	ofs = lumpOfs[11]
	for i = 0, nmv - 1 do meshverts[i] = i32(data, ofs + i * 4) end
	bsp.meshverts = meshverts
	step()

	local faces = {}
	for i = 0, lumpLen[13] / 104 - 1 do
		local o = lumpOfs[13] + i * 104
		faces[i] = {
			shader = i32(data, o), effect = i32(data, o + 4), type = i32(data, o + 8),
			vertex = i32(data, o + 12), numVerts = i32(data, o + 16),
			meshvert = i32(data, o + 20), numMeshverts = i32(data, o + 24),
			lightmap = i32(data, o + 28),
			normal = { f32(data, o + 84), f32(data, o + 88), f32(data, o + 92) },
			patchW = i32(data, o + 96), patchH = i32(data, o + 100),
		}
	end
	bsp.faces = faces
	step()

	-- the bsp tree and the precomputed visibility (which clusters can be seen from which): used to draw only
	-- the part of the map that can be seen from where the camera is
	local nodePlane, nodeFront, nodeBack = {}, {}, {}
	for i = 0, lumpLen[3] / 36 - 1 do
		local o = lumpOfs[3] + i * 36
		nodePlane[i], nodeFront[i], nodeBack[i] = i32(data, o), i32(data, o + 4), i32(data, o + 8)
	end
	bsp.nodePlane, bsp.nodeFront, bsp.nodeBack = nodePlane, nodeFront, nodeBack
	local leafFaces = {}
	for i = 0, lumpLen[5] / 4 - 1 do leafFaces[i] = i32(data, lumpOfs[5] + i * 4) end
	local leafCluster = {}
	local faceClusters = {} -- face index -> { cluster, ... } (the clusters whose leaves hold the face)
	for i = 0, lumpLen[4] / 48 - 1 do
		local o = lumpOfs[4] + i * 48
		local cluster = i32(data, o)
		leafCluster[i] = cluster
		if cluster >= 0 then
			local first, num = i32(data, o + 32), i32(data, o + 36)
			for k = first, first + num - 1 do
				local f = leafFaces[k]
				local list = faceClusters[f]
				if not list then
					list = {}
					faceClusters[f] = list
				end
				local seen = false
				for q = 1, #list do
					if list[q] == cluster then seen = true break end
				end
				if not seen then list[#list + 1] = cluster end
			end
		end
	end
	bsp.leafCluster, bsp.faceClusters = leafCluster, faceClusters
	if lumpLen[16] >= 8 then
		bsp.visCount, bsp.visSize = i32(data, lumpOfs[16]), i32(data, lumpOfs[16] + 4)
		bsp.visData = ssub(data, lumpOfs[16] + 8, lumpOfs[16] + lumpLen[16] - 1)
	end
	step()

	-- fog volumes (lump 12: shader name, brush, visible side; see sh_fog.lua)
	local effects = {}
	for i = 0, floor(lumpLen[12] / 72) - 1 do
		local o = lumpOfs[12] + i * 72
		effects[i] = { name = string.lower(string.gsub(cstr(data, o, 64), "\\", "/")), brush = i32(data, o + 64), visibleSide = i32(data, o + 68) }
	end
	bsp.effects = effects

	-- lightmaps stay as raw strings (128 x 128 RGB), decoded when their textures are made
	local lmBytes = Q3MAP.LIGHTMAP_SIZE * Q3MAP.LIGHTMAP_SIZE * 3
	local lightmaps = {}
	for i = 0, floor(lumpLen[14] / lmBytes) - 1 do
		lightmaps[i] = ssub(data, lumpOfs[14] + i * lmBytes, lumpOfs[14] + (i + 1) * lmBytes - 1)
	end
	bsp.lightmaps = lightmaps

	-- world bounds from model 0
	local m0 = models[0]
	bsp.mins, bsp.maxs = m0 and m0.mins or { 0, 0, 0 }, m0 and m0.maxs or { 0, 0, 0 }

	-- the light grid (R_LoadLightGrid): what lights models. 8 bytes a cell: ambient rgb, directed rgb, direction
	local gs = { 64, 64, 128 }
	local ws = bsp.entities[1]
	if ws and ws.gridsize then
		local a, b, c = string.match(ws.gridsize, "(%S+)%s+(%S+)%s+(%S+)")
		if tonumber(a) and tonumber(b) and tonumber(c) then gs = { tonumber(a), tonumber(b), tonumber(c) } end
	end
	local go, gb = {}, {}
	for i = 1, 3 do
		go[i] = gs[i] * math.ceil(bsp.mins[i] / gs[i])
		local mx = gs[i] * floor(bsp.maxs[i] / gs[i])
		gb[i] = floor((mx - go[i]) / gs[i]) + 1
	end
	if lumpLen[15] >= 8 and gb[1] > 0 and gb[2] > 0 and gb[3] > 0 and lumpLen[15] >= gb[1] * gb[2] * gb[3] * 8 then
		bsp.gridData = ssub(data, lumpOfs[15], lumpOfs[15] + lumpLen[15] - 1)
		bsp.gridSize, bsp.gridOrigin, bsp.gridBounds = gs, go, gb
	end
	return bsp
end
