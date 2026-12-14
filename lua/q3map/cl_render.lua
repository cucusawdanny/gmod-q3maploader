-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III Mount (client): builds the loaded map's meshes and draws them.
-- Faces are batched by shader + lightmap page into static IMeshes. Three ways to draw a batch:
--   * plain texture x lightmap: one LightmappedGeneric pass with the Quake III lightmap page bound
--     (render.SetLightmapTexture); this is most of a map
--   * surfaces without a lightmap whose shader is lightmapped (models baked into the map): vertex colours
--   * every other shader script: all its stages, drawn by the NPC pack's stage renderer (see cl_stages.lua),
--     with the lightmap page as the $lightmap stage, deformVertexes and environment mapping done here

Q3MAP = Q3MAP or {}

local cvLight = CreateClientConVar("q3map_lightmode", "1", true, false, "Quake III map lighting: 1 = lightmaps, 0 = vertex colours only")
local cvLScale = CreateClientConVar("q3map_lightscale", "2", true, false, "Brightness multiplier baked into Quake III lightmap pages")
local cvVScale = CreateClientConVar("q3map_vertexscale", "4", true, false, "Brightness multiplier of Quake III vertex lighting")
local cvDraw = CreateClientConVar("q3map_draw", "1", false, false, "Draw the loaded Quake III map")
local cvPatch = CreateClientConVar("q3map_patchlevel", "5", true, false, "Tessellation of curved surfaces (segments per patch)")
-- (on by default since 2026-11-13: in game it looks the same as the two stage passes, pixel for pixel on q3dm12 and
-- q3dm6 apart from animated surfaces, and takes 30-40 % of the passes away on most maps: q3dm1 662 -> 729 fps,
-- q3dm7 458 -> 472 fps, 1080p, moving. A new name: the old q3map_fastlm was saved as 0 in players' configs.)
local cvFastLM = CreateClientConVar("q3map_onepass", "1", true, false, "Draw plain texture x lightmap surfaces in one LightmappedGeneric pass (0: two stage passes, as the NPC pack's shader renderer draws them)")
local cvLayers = CreateClientConVar("q3map_onepasslayers2", "0", true, false, "With q3map_onepass: shaders with more stages after texture x lightmap draw that pair in one pass too (0: all their stages as stages)")
local cvCull = CreateClientConVar("q3map_cull", "1", true, false, "Draw only the parts of a Quake III map that can be seen (the map's own visibility data + view direction)")
local cvStages = CreateClientConVar("q3map_stages", "1", true, false, "Draw full Quake III shader stages (0: simple materials only)")

local STRIDE = Q3MAP.VERT_STRIDE
local TRIS_PER_MESH = 4000
local DYNAMIC_MAX = 2500 -- triangles a deformed / environment mapped batch may have to be rebuilt every frame
local DYN_RATE = 100     -- rebuilds a second at most (animate)
local floor, min, sin, sqrt = math.floor, math.min, math.sin, math.sqrt

-- ---- lightmap pages ----
-- The map's 128 x 128 lightmap pages are packed into atlases (up to 7 x 7 pages in a 1024 x 1024 texture), the way
-- Source packs a map's lightmaps: a shader is then one batch however many pages its surfaces use, so one draw
-- call per stage instead of one per page. Each page sits in a cell with a one texel border copied from its edge,
-- so filtering at a page's edge sees the same texels as Quake III's clamped page (no mipmaps: nothing else bleeds).
local LM = Q3MAP.LIGHTMAP_SIZE
local CELL = LM + 2
local PER_ROW = 7
local function pow2(n)
	local p = 1
	while p < n do p = p * 2 end
	return p
end
-- world.atlas: page -> atlas id and the page's texel offset in it; atlas -> size
local function atlasLayout(world)
	if world.atlas then return world.atlas end
	local lms = world.bsp.lightmaps
	local n = 0
	while lms[n] do n = n + 1 end
	local at = { id = {}, ox = {}, oy = {}, w = {}, h = {}, pages = {}, count = 0 }
	local per = PER_ROW * PER_ROW
	for first = 0, n - 1, per do
		local id = at.count
		at.count = id + 1
		local k = math.min(per, n - first)
		local cols = math.min(PER_ROW, math.ceil(math.sqrt(k)))
		local rows = math.ceil(k / cols)
		at.w[id], at.h[id], at.pages[id] = pow2(cols * CELL), pow2(rows * CELL), {}
		for i = 0, k - 1 do
			local pg = first + i
			at.id[pg] = id
			at.ox[pg], at.oy[pg] = (i % cols) * CELL + 1, math.floor(i / cols) * CELL + 1
			at.pages[id][#at.pages[id] + 1] = pg
		end
	end
	world.atlas = at
	return at
end

-- returns the atlas texture and its cache file (data/ relative)
function Q3MAP.LightmapTexture(world, index)
	local at = atlasLayout(world)
	if not at.w[index] then return nil end
	local scale = cvLScale:GetFloat()
	local name = string.format("lma_%s_%d_%d.png", world.name, index, floor(scale * 100))
	local path = Q3MAP.CachePath .. name
	if not file.Exists(path, "DATA") then
		local W, H = at.w[index], at.h[index]
		local sbyte, schar, srep = string.byte, string.char, string.rep
		-- each page's rows, scaled, with the edge texels doubled: R_ColorShiftLightingBytes keeps the hue when a
		-- channel overflows
		local cellRows = {}
		local px = {}
		for _, pg in ipairs(at.pages[index]) do
			local data = world.bsp.lightmaps[pg]
			local rows = {}
			for y = 0, LM - 1 do
				local o = y * LM * 3
				for x = 0, LM - 1 do
					local r, g, b = sbyte(data, o + x * 3 + 1, o + x * 3 + 3)
					r, g, b = r * scale, g * scale, b * scale
					local m = r > g and r or g
					if b > m then m = b end
					if m > 255 then
						local k = 255 / m
						r, g, b = r * k, g * k, b * k
					end
					px[x + 1] = schar(floor(r), floor(g), floor(b))
				end
				rows[y] = px[1] .. table.concat(px, "", 1, LM) .. px[LM]
			end
			cellRows[pg] = rows
			Q3MAP.Breath()
		end
		local out = {}
		for y = 0, H - 1 do
			local parts = { "\0" }
			local used = 0
			for _, pg in ipairs(at.pages[index]) do
				local oy = at.oy[pg] - 1
				if y >= oy and y < oy + CELL and at.ox[pg] - 1 == used * CELL then
					parts[#parts + 1] = cellRows[pg][math.min(math.max(y - oy - 1, 0), LM - 1)]
					used = used + 1
				end
			end
			parts[#parts + 1] = srep("\0\0\0", W - used * CELL)
			out[y + 1] = table.concat(parts)
		end
		Q3MAP.WriteCache(name, Q3MAP.EncodePNG(W, H, 2, table.concat(out)))
	end
	return (Q3MAP.DataTexture(path, "smooth")), path
end

-- the atlas a face's lightmap page is in (-1: none)
local function atlasOf(world, page)
	if page < 0 then return -1 end
	local id = atlasLayout(world).id[page]
	return id or -1
end

-- ---- batches ----
local function addTri(batch, src, a, b, c, page)
	local n = batch.n
	batch.src[n + 1], batch.off[n + 1] = src, a
	batch.src[n + 2], batch.off[n + 2] = src, b
	batch.src[n + 3], batch.off[n + 3] = src, c
	local pg = batch.page
	pg[n + 1], pg[n + 2], pg[n + 3] = page, page, page
	batch.n = n + 3
end

local function hasLightmapStage(def)
	for _, st in ipairs(def.stages) do
		if st.map == "$lightmap" then return true end
	end
	return false
end

-- how a face is drawn: a fast material entry (cl_shaders.lua) or { mode = "staged", shader = ... }
local stagedCache = {}
local implicit = {}
local function entryFor(world, sh, f, lit, vertexLight, lmFiles)
	local def = Q3MAP.ShaderDefs and Q3MAP.ShaderDefs[sh.name]
	if not def and lit and not cvFastLM:GetBool() then
		-- no script: Quake III's implicit shader, lightmap then texture
		def = implicit[sh.name]
		if not def then
			def = { name = sh.name, parms = {}, stages = { { map = "$lightmap" }, { map = sh.name, src = "GL_DST_COLOR", dst = "GL_ZERO" } } }
			implicit[sh.name] = def
		end
	end
	if def and cvStages:GetBool() and not vertexLight and not (def.parms.nodraw or def.sky or def.parms.sky or def.fog) then
		local lmStage = hasLightmapStage(def)
		local staged = (not lmStage) or (lit and not (cvFastLM:GetBool() and Q3MAP.IsSimpleLightmapped(def))) or (not lit and not Q3MAP.IsSimpleLightmapped(def))
		-- texture x lightmap first, then more stages (glows, scrolling overlays): the pair in one LightmappedGeneric
		-- pass, the other stages drawn over it by the stage renderer with the same meshes (e.rest)
		local rest = staged and lit and lmStage and cvFastLM:GetBool() and cvLayers:GetBool() and Q3MAP.SplitLightmapPair(def)
		if rest then
			local key = "q3map:" .. world.serial .. ":" .. sh.name .. ":rest"
			local e = stagedCache[key]
			if e == nil then
				e = false
				local base = Q3MAP.WorldMaterial(sh.name, lit, vertexLight)
				if base.mode == "lm" and base.mat then
					local restDef = { name = def.name, parms = def.parms, cull = def.cull, polygonOffset = def.polygonOffset, stages = rest }
					local shader = Q3MAP.StagedShader(restDef, nil, key, nil, true)
					if shader and not shader.hasEnv and not shader.needColor then
						e = { name = sh.name, mode = "lm", mat = base.mat, overlays = {}, rest = shader }
					end
				end
				stagedCache[key] = e
			end
			if e then return e, atlasOf(world, f.lightmap) end
		end
		if staged then
			local lm = (lmStage and lit) and atlasOf(world, f.lightmap) or -1
			local key = "q3map:" .. world.serial .. ":" .. sh.name .. ":" .. lm
			local e = stagedCache[key]
			if e == nil then
				local lmFile
				if lm >= 0 then
					if lmFiles[lm] == nil then lmFiles[lm] = select(2, Q3MAP.LightmapTexture(world, lm)) or false end
					lmFile = lmFiles[lm] or nil
				end
				local shader = Q3MAP.StagedShader(def, lmFile, key)
				e = shader and { name = sh.name, mode = "staged", shader = shader, translucent = shader.translucent, overlays = {}, lm = lm } or false
				stagedCache[key] = e
			end
			if e then return e, e.lm end
		end
	end
	local e = Q3MAP.WorldMaterial(sh.name, lit, vertexLight)
	return e, (e.mode == "lm") and atlasOf(world, f.lightmap) or -1
end

-- world geometry is cut into regions of this size (Quake III units): a batch is one shader in one region, so
-- what is behind the viewer or cannot be seen from his part of the map is simply not drawn
-- (q3map_region: that size; 0 = one batch per shader and lightmap page, the culling then works on whole batches.
-- 0 is the default: every batch costs a draw call per stage, and the draw calls cost more than the hidden
-- triangles the pieces save. q3dm6 at 1080p without bots: 640 -> 0 took a view of the whole map from 1022 to
-- 182 draw calls a frame, 275 -> 377 fps; in-map views 1-8 % faster.)
local cvRegion = CreateClientConVar("q3map_region", "0", true, false, "Size of the pieces a Quake III map is cut into for culling (Quake III units; 0 = whole shaders, fewer draw calls)")
local REGION = 640
local function faceRegion(bsp, f)
	local v = bsp.verts
	local x, y, z, n = 0, 0, 0, math.max(f.numVerts, 1)
	for i = f.vertex, f.vertex + f.numVerts - 1 do
		local k = i * STRIDE
		x, y, z = x + v[k + 1], y + v[k + 2], z + v[k + 3]
	end
	return floor(x / n / REGION) .. "," .. floor(y / n / REGION) .. "," .. floor(z / n / REGION)
end

local function collectFaces(world, modelIndex, batches, order, vertexLight, lmFiles)
	local bsp = world.bsp
	local model = bsp.models[modelIndex]
	if not model then return end
	local level = math.Clamp(cvPatch:GetInt(), 1, 12)
	REGION = math.max(cvRegion:GetFloat(), 0)
	local SKIP = bit.bor(Q3MAP.SURF_NODRAW, Q3MAP.SURF_SKY)
	for i = model.face, model.face + model.numFaces - 1 do
		local f = bsp.faces[i]
		local sh = f and bsp.shaders[f.shader]
		if f and sh and f.type ~= 4 and bit.band(sh.flags, SKIP) == 0 then
			local lit = f.lightmap >= 0 and bsp.lightmaps[f.lightmap] ~= nil
			local entry, lm = entryFor(world, sh, f, lit, vertexLight, lmFiles)
			if entry.mode ~= "skip" then
				local key = f.shader .. ":" .. lm .. ":" .. (lit and 1 or 0) .. ":" .. entry.mode
				-- (deformed / environment mapped shaders stay whole: they are rebuilt every frame as one piece)
				local regional = modelIndex == 0 and REGION > 0 and not (entry.shader and (entry.shader.q3deforms or entry.shader.hasEnv))
				if regional then key = key .. ":" .. faceRegion(bsp, f) end
				local batch = batches[key]
				if not batch then
					batch = { entry = entry, lm = lm, shaderIdx = f.shader, src = {}, off = {}, page = {}, n = 0, sort = f.shader * 1000 + lm + 1 }
					if modelIndex == 0 then batch.clusters, batch.clusterSet = {}, {} end
					batches[key] = batch
					order[#order + 1] = batch
				end
				if batch.clusters then
					for _, c in ipairs(bsp.faceClusters[i] or {}) do
						if not batch.clusterSet[c] then
							batch.clusterSet[c] = true
							batch.clusters[#batch.clusters + 1] = c
						end
					end
				end
				if f.type == 1 or f.type == 3 then
					local mv = bsp.meshverts
					for k = f.meshvert, f.meshvert + f.numMeshverts - 3, 3 do
						addTri(batch, bsp.verts, (f.vertex + mv[k]) * STRIDE, (f.vertex + mv[k + 1]) * STRIDE, (f.vertex + mv[k + 2]) * STRIDE, f.lightmap)
					end
				elseif f.type == 2 then
					local v, w, h = Q3MAP.Tessellate(bsp, f, level)
					if v then
						for row = 0, h - 2 do
							for col = 0, w - 2 do
								local a, b = (row * w + col) * STRIDE, (row * w + col + 1) * STRIDE
								local c, d = ((row + 1) * w + col) * STRIDE, ((row + 1) * w + col + 1) * STRIDE
								addTri(batch, v, a, c, b, f.lightmap)
								addTri(batch, v, b, c, d, f.lightmap)
							end
						end
					end
				end
			end
		end
		Q3MAP.Breath()
	end
end

-- ---- mesh building ----
-- kind: "base" (texture coordinates, colours), "lm" (lightmap coordinates, white), "env" (environment mapped)
-- deform: function(x, y, z, nx, ny, nz, s, t) -> x, y, z in Quake III space, or nil
local vpos, vnorm = Vector(), Vector()
local function fillMeshes(world, batch, kind, mat, deform, eye, reuse)
	local S, o = world.scale, batch.origin or world.origin
	local ox, oy, oz = o.x, o.y, o.z
	local e = batch.entry
	local colored = kind == "base" and (e.mode == "vertex" or e.mode == "alpha" or (e.shader and e.shader.needColor))
	local ps = e.shader or e.rest
	local push = (ps and ps.polygonOffset) and 0.5 or 0
	local vs = cvVScale:GetFloat()
	local out = {}
	local src, off = batch.src, batch.off
	-- lightmap coordinates: from the page to its cell in the atlas
	local pages, at = batch.page, world.atlas
	local aox, aoy, aw, ah, aid = at and at.ox, at and at.oy, at and at.w, at and at.h, at and at.id
	local first = 1
	while first <= batch.n do
		local count = min(TRIS_PER_MESH * 3, batch.n - first + 1)
		local m = reuse and reuse[#out + 1]
		if not (m and IsValid(m)) then m = Mesh(mat) end
		mesh.Begin(m, MATERIAL_TRIANGLES, count / 3)
		for i = first, first + count - 1 do
			local v, k = src[i], off[i]
			local x, y, z = v[k + 1], v[k + 2], v[k + 3]
			local nx, ny, nz = v[k + 8], v[k + 9], v[k + 10]
			if deform then x, y, z = deform(x, y, z, nx, ny, nz, v[k + 4], v[k + 5]) end
			if push ~= 0 then x, y, z = x + nx * push, y + ny * push, z + nz * push end
			local lu, lv = v[k + 6], v[k + 7]
			local pg = pages and pages[i]
			if pg and pg >= 0 and aid and aid[pg] then
				local id = aid[pg]
				lu, lv = (aox[pg] + lu * LM) / aw[id], (aoy[pg] + lv * LM) / ah[id]
			end
			vpos:SetUnpacked(x * S + ox, y * S + oy, z * S + oz)
			vnorm:SetUnpacked(nx, ny, nz)
			mesh.Position(vpos)
			mesh.Normal(vnorm)
			if kind == "lm" then
				mesh.TexCoord(0, lu, lv)
			elseif kind == "env" then
				-- RB_CalcEnvironmentTexCoords: reflect the view direction about the normal
				local dx, dy, dz = eye.x - vpos.x, eye.y - vpos.y, eye.z - vpos.z
				local len = sqrt(dx * dx + dy * dy + dz * dz)
				if len > 0 then dx, dy, dz = dx / len, dy / len, dz / len end
				local d = 2 * (nx * dx + ny * dy + nz * dz)
				mesh.TexCoord(0, 0.5 + (ny * d - dy) * 0.5, 0.5 - (nz * d - dz) * 0.5)
			else
				mesh.TexCoord(0, v[k + 4], v[k + 5])
			end
			mesh.TexCoord(1, lu, lv)
			if colored then
				local r, g, b = v[k + 11] * vs, v[k + 12] * vs, v[k + 13] * vs
				local mx = r > g and r or g
				if b > mx then mx = b end
				if mx > 255 then
					local q = 255 / mx
					r, g, b = r * q, g * q, b * q
				end
				mesh.Color(floor(r), floor(g), floor(b), floor(v[k + 14]))
			else
				mesh.Color(255, 255, 255, 255)
			end
			mesh.AdvanceVertex()
		end
		mesh.End()
		out[#out + 1] = m
		first = first + count
		if not deform and kind ~= "env" then Q3MAP.Breath() end
	end
	return out
end

local function destroyList(list)
	for _, m in ipairs(list or {}) do
		if IsValid(m) then m:Destroy() end
	end
end

-- Geometry rebuilt while the camera moves (deformed and environment mapped batches): each batch keeps RING mesh
-- lists per kind and refills the oldest one instead of making new meshes and destroying the old ones. Making and
-- destroying meshes makes the engine wait for its render thread (fog volumes rebuilt that way cost ~3.5 ms a frame
-- on q3tourney2 while moving, 1080p). A list drawn in the last AGE frames is never refilled (the render thread may
-- still draw it: refilling such a mesh crashed the game); then new meshes are made as before.
local RING, AGE = 4, 3
local function ringFill(world, batch, kind, mat, deform, eye)
	local r = batch.rings and batch.rings[kind]
	if not r then
		batch.rings = batch.rings or {}
		r = { k = 0, lists = {} }
		batch.rings[kind] = r
	end
	local fn = FrameNumber()
	local k = r.k % RING + 1
	r.k = k
	local reuse = r.lists[k]
	if reuse and (reuse.frame or -100) > fn - AGE then
		destroyList(reuse)
		reuse = nil
	end
	local list = fillMeshes(world, batch, kind, mat, deform, eye, reuse)
	list.frame, list.ring = fn, true
	r.lists[k] = list
	return list
end

-- the batch's lists built before its first refresh are not in a ring: destroyed when replaced
local function replaced(old)
	if old and not old.ring then destroyList(old) end
end

local function destroyRings(batch)
	for _, r in pairs(batch.rings or {}) do
		for _, list in pairs(r.lists) do destroyList(list) end
	end
	batch.rings = nil
end

local function baseMaterial(batch)
	local e = batch.entry
	if e.shader then return e.shader.stages[1].mats[1] end
	return e.mat or (e.overlays[1] and e.overlays[1].mat) or nil
end

-- ---- deformVertexes (tr_shade_calc.c) ----
local function waveValue(func, base, amp, phase, freq, t)
	return Q3NPC.EvalWave(func, base or 0, amp or 0, phase or 0, freq or 0, t)
end
local function deformFunction(deforms, t)
	local fns = {}
	for _, d in ipairs(deforms) do
		local kind = d[1]
		if kind == "wave" then
			local spread = (d[2] and d[2] ~= 0) and 1 / d[2] or 0
			local func, base, amp, phase, freq = d[3], d[4], d[5], d[6] or 0, d[7]
			fns[#fns + 1] = function(x, y, z, nx, ny, nz)
				local s = waveValue(func, base, amp, phase + (x + y + z) * spread, freq, t)
				return x + nx * s, y + ny * s, z + nz * s
			end
		elseif kind == "move" then
			local s = waveValue(d[5], d[6], d[7], d[8], d[9], t)
			local mx, my, mz = (d[2] or 0) * s, (d[3] or 0) * s, (d[4] or 0) * s
			fns[#fns + 1] = function(x, y, z) return x + mx, y + my, z + mz end
		elseif kind == "bulge" then
			local w, h, speed = d[2] or 0, d[3] or 0, d[4] or 0
			fns[#fns + 1] = function(x, y, z, nx, ny, nz, s)
				local k = sin(s * w + t * speed) * h
				return x + nx * k, y + ny * k, z + nz * k
			end
		end
	end
	if #fns == 0 then return nil end
	if #fns == 1 then return fns[1] end
	return function(x, y, z, nx, ny, nz, s, tt)
		for i = 1, #fns do x, y, z = fns[i](x, y, z, nx, ny, nz, s, tt) end
		return x, y, z
	end
end

-- deformVertexes autosprite: every quad turns to face the viewer
local SPRITE_R, SPRITE_U, SPRITE_S, SPRITE_T = { -1, 1, 1, -1 }, { 1, 1, -1, -1 }, { 0, 1, 1, 0 }, { 0, 0, 1, 1 }
local function autospriteMeshes(world, batch, mat)
	local S, o = world.scale, world.origin
	local src, off = batch.src, batch.off
	local ang = EyeAngles()
	local right, up = ang:Right(), ang:Up()
	local rx, ry, rz, ux, uy, uz = right.x, right.y, right.z, up.x, up.y, up.z
	local ox, oy, oz = o.x, o.y, o.z
	local quads = floor(batch.n / 6)
	if quads < 1 then return {} end
	local m = Mesh(mat)
	mesh.Begin(m, MATERIAL_QUADS, quads)
	for q = 0, quads - 1 do
		local mnx, mny, mnz, mxx, mxy, mxz = math.huge, math.huge, math.huge, -math.huge, -math.huge, -math.huge
		for i = q * 6 + 1, q * 6 + 6 do
			local v, k = src[i], off[i]
			local x, y, z = v[k + 1], v[k + 2], v[k + 3]
			if x < mnx then mnx = x end
			if y < mny then mny = y end
			if z < mnz then mnz = z end
			if x > mxx then mxx = x end
			if y > mxy then mxy = y end
			if z > mxz then mxz = z end
		end
		local cx, cy, cz = (mnx + mxx) * 0.5 * S + ox, (mny + mxy) * 0.5 * S + oy, (mnz + mxz) * 0.5 * S + oz
		local r = sqrt((mxx - mnx) ^ 2 + (mxy - mny) ^ 2 + (mxz - mnz) ^ 2) * 0.5 * S * 0.7071
		local v, k = src[q * 6 + 1], off[q * 6 + 1]
		local cr, cg, cb, ca = v[k + 11], v[k + 12], v[k + 13], v[k + 14]
		-- corners c - right r + up r, c + right r + up r, c + right r - up r, c - right r - up r
		for j = 1, 4 do
			local sr, su = SPRITE_R[j] * r, SPRITE_U[j] * r
			vpos:SetUnpacked(cx + rx * sr + ux * su, cy + ry * sr + uy * su, cz + rz * sr + uz * su)
			mesh.Position(vpos) mesh.TexCoord(0, SPRITE_S[j], SPRITE_T[j]) mesh.Color(cr, cg, cb, ca) mesh.AdvanceVertex()
		end
	end
	mesh.End()
	return { m }
end

local function isAutosprite(deforms)
	for _, d in ipairs(deforms or {}) do
		if d[1] == "autosprite" or d[1] == "autosprite2" then return true end
	end
	return false
end

Q3MAP.IsAutosprite = isAutosprite

-- rebuilt once a frame: deformed geometry and environment mapped texture coordinates
local function updateDynamic(world, batch, t)
	local sh = batch.entry.shader
	local mat = baseMaterial(batch)
	if batch.deformed then
		if isAutosprite(sh.q3deforms) then
			destroyList(batch.meshes)
			batch.meshes = autospriteMeshes(world, batch, mat)
		else
			local fn = deformFunction(sh.q3deforms, t)
			replaced(batch.meshes)
			batch.meshes = ringFill(world, batch, "base", mat, fn)
			if sh.hasLM then
				replaced(batch.lmMeshes)
				batch.lmMeshes = ringFill(world, batch, "lm", mat, fn)
			end
		end
	end
	if batch.envMapped then
		-- (environment mapped texture coordinates depend on the eye position only: rebuilt when it moved)
		local eye = EyePos()
		local last = batch.envEye
		if batch.deformed or not batch.envMeshes or not last or last:DistToSqr(eye) > 0.25 then
			replaced(batch.envMeshes)
			batch.envMeshes = ringFill(world, batch, "env", mat, batch.deformed and deformFunction(sh.q3deforms, t) or nil, eye)
			batch.envEye = Vector(eye)
		end
	end
end

-- bounding sphere of a batch in host-map space
local function batchBounds(world, batch)
	local S, o = world.scale, batch.origin or world.origin
	local mnx, mny, mnz, mxx, mxy, mxz = math.huge, math.huge, math.huge, -math.huge, -math.huge, -math.huge
	local src, off = batch.src, batch.off
	for i = 1, batch.n do
		local v, k = src[i], off[i]
		local x, y, z = v[k + 1], v[k + 2], v[k + 3]
		if x < mnx then mnx = x end
		if y < mny then mny = y end
		if z < mnz then mnz = z end
		if x > mxx then mxx = x end
		if y > mxy then mxy = y end
		if z > mxz then mxz = z end
	end
	batch.cx, batch.cy, batch.cz = (mnx + mxx) * 0.5 * S + o.x, (mny + mxy) * 0.5 * S + o.y, (mnz + mxz) * 0.5 * S + o.z
	batch.radius = sqrt((mxx - mnx) ^ 2 + (mxy - mny) ^ 2 + (mxz - mnz) ^ 2) * 0.5 * S + 16
end

local function buildBatch(world, batch)
	if batch.n > 0 then batchBounds(world, batch) end
	local e = batch.entry
	local mat = baseMaterial(batch)
	local sh = e.shader
	local small = batch.n / 3 <= DYNAMIC_MAX
	if sh then
		batch.deformed = sh.q3deforms ~= nil and small
		batch.envMapped = sh.hasEnv and small
	end
	if batch.deformed and isAutosprite(sh.q3deforms) then
		batch.meshes = {}
	else
		batch.meshes = fillMeshes(world, batch, "base", mat)
		if sh and sh.hasLM then batch.lmMeshes = fillMeshes(world, batch, "lm", mat) end
	end
	if batch.deformed or batch.envMapped then
		world.dynamic[#world.dynamic + 1] = batch -- keeps its vertex lists
	else
		batch.src, batch.off, batch.page = nil, nil, nil
	end
end

-- sorts built batches into what is drawn before and with the translucent pass
local function buildList(world, order, lmTex, stats)
	local opaque, translucent = {}, {}
	-- regions of one shader next to each other: the stage renderer keeps its state between them
	table.sort(order, function(a, b) return a.sort < b.sort end)
	for _, batch in ipairs(order) do
		local e = batch.entry
		if e.mode == "lm" and batch.lm >= 0 then
			if lmTex[batch.lm] == nil then lmTex[batch.lm] = Q3MAP.LightmapTexture(world, batch.lm) or false end
			batch.lmTex = lmTex[batch.lm] or nil
		end
		stats.tris = stats.tris + batch.n / 3
		buildBatch(world, batch)
		if e.mode == "staged" then
			stats.staged = stats.staged + 1
			if e.translucent then translucent[#translucent + 1] = batch else opaque[#opaque + 1] = batch end
		else
			if e.mat and not e.translucent then opaque[#opaque + 1] = batch end
			if (e.mat and e.translucent) or #e.overlays > 0 then translucent[#translucent + 1] = batch end
		end
	end
	return opaque, translucent
end

local function buildRender(world)
	local vertexLight = not cvLight:GetBool()
	local batches, order, lmFiles, lmTex = {}, {}, {}, {}
	local stats = { tris = 0, staged = 0 }
	stagedCache = {}
	Q3MAP.PortalAlpha = {}
	world.dynamic = {}
	collectFaces(world, 0, batches, order, vertexLight, lmFiles)
	for _, mi in ipairs(Q3MAP.StaticModels(world.bsp)) do collectFaces(world, mi, batches, order, vertexLight, lmFiles) end
	world.opaque, world.translucent = buildList(world, order, lmTex, stats)
	world.lists = { world.opaque, world.translucent }
	world.cullable = {}
	for _, batch in ipairs(order) do
		if batch.clusters and batch.radius then world.cullable[#world.cullable + 1] = batch end
	end
	-- movers: their own batches, drawn at their entity's position
	world.moverDraw = {}
	for id, m in ipairs(world.movers or {}) do
		local mb, mo = {}, {}
		collectFaces(world, m.modelIndex, mb, mo, vertexLight, lmFiles)
		local origin = world.origin + m.offset
		for _, batch in ipairs(mo) do batch.origin = origin end
		local d = { center = world.moverChunks[id].center }
		d.opaque, d.translucent = buildList(world, mo, lmTex, stats)
		-- the reach of the mover's geometry from its centre (for culling it where it is now: DrawMovers)
		local reach = 0
		for _, batch in ipairs(mo) do
			if batch.radius then
				local dx, dy, dz = batch.cx - d.center.x, batch.cy - d.center.y, batch.cz - d.center.z
				reach = math.max(reach, sqrt(dx * dx + dy * dy + dz * dz) + batch.radius)
			end
		end
		d.reach = reach > 0 and reach or nil
		world.moverDraw[id] = d
		world.lists[#world.lists + 1] = d.opaque
		world.lists[#world.lists + 1] = d.translucent
	end
	Q3MAP.SetupSky(world)
	Q3MAP.SetupMirrors(world)
	Q3MAP.BuildFog(world)
	world.stats = { batches = #order, tris = stats.tris, lightmaps = table.Count(lmTex) + table.Count(lmFiles), staged = stats.staged,
		dynamic = #world.dynamic, movers = #world.moverDraw, sky = world.sky and world.sky.name or "-" }
end

-- ---- drawing ----
local lastAnim = -1
local function animate(world)
	local fn = FrameNumber()
	if fn == lastAnim then return end
	lastAnim = fn
	local t = CurTime()
	for _, list in ipairs(world.lists) do
		for _, batch in ipairs(list) do
			local e = batch.entry
			if e.mode ~= "staged" then
				if e.timed and e.mat and e.animFrame ~= fn then
					e.animFrame = fn
					Q3MAP.AnimateStage(e, t)
				end
				for _, o in ipairs(e.overlays) do
					if (o.tcMods or o.frames or o.rgbGen) and o.animFrame ~= fn then
						o.animFrame = fn
						Q3MAP.AnimateStage(o, t)
					end
				end
			end
		end
	end
	local P = Q3MAP.Prof
	local t0 = P and SysTime()
	-- (at most DYN_RATE times a second: at 250+ fps the rebuilt waves / reflections were ~0.33 ms of every frame
	-- on q3dm12; 100 updates a second is smoother than Quake III itself at its usual com_maxfps 125)
	local now = SysTime()
	for _, batch in ipairs(world.dynamic) do
		if not batch.hidden and now >= (batch.nextDyn or 0) then
			batch.nextDyn = now + 1 / DYN_RATE
			updateDynamic(world, batch, t)
		end
	end
	if P then P.dyn = P.dyn + SysTime() - t0 end
end

-- which batches are worth drawing this frame. Two tests: the map's precomputed visibility from the cluster the
-- camera is in (recomputed only when the camera changes cluster), and the view cone.
local function updateVisibility(world)
	local mp = Q3MAP.MirrorPass
	if mp then
		-- the second view of a mirror / portal camera (cl_mirror.lua): its own visibility
		world.visAll = nil
		return Q3MAP.MirrorVisibility(world, mp)
	end
	local fn = FrameNumber()
	if world.visFrame == fn then return end
	world.visFrame = fn
	local all = world.cullable
	if not all then return end
	if not cvCull:GetBool() then
		if world.visAll ~= true then
			world.visAll = true
			for i = 1, #all do all[i].hidden = false end
		end
		world.drawn = #all
		return
	end
	world.visAll = false
	local eye = EyePos()
	local bsp = world.bsp
	local qx, qy, qz = Q3MAP.ToQ3(world, eye)
	local cluster = Q3MAP.PointCluster(bsp, qx, qy, qz)
	if cluster ~= world.visCluster then
		world.visCluster = cluster
		for i = 1, #all do
			local b = all[i]
			local seen = cluster < 0 or #b.clusters == 0
			if not seen then
				local list = b.clusters
				for k = 1, #list do
					if Q3MAP.ClusterVisible(bsp, cluster, list[k]) then seen = true break end
				end
			end
			b.pvsHidden = not seen
		end
	end
	local fwd = EyeAngles():Forward()
	local fx, fy, fz = fwd.x, fwd.y, fwd.z
	local ex, ey, ez = eye.x, eye.y, eye.z
	-- half angle of a cone around the view that holds the whole screen
	local fov = math.rad(math.min((render.GetViewSetup().fov or 90), 170)) * 0.5
	local aspect = ScrW() / math.max(ScrH(), 1)
	local half = math.atan(math.tan(fov) * math.sqrt(1 + 1 / (aspect * aspect)))
	local sinH, cosH = math.sin(half), math.cos(half)
	-- (kept for DrawMovers: the movers are tested against the same cone where they are now)
	local vc = world.viewCone or {}
	world.viewCone = vc
	vc.frame, vc.ex, vc.ey, vc.ez, vc.fx, vc.fy, vc.fz, vc.sinH, vc.cosH = fn, ex, ey, ez, fx, fy, fz, sinH, cosH
	local drawn = 0
	for i = 1, #all do
		local b = all[i]
		local hidden = b.pvsHidden
		if not hidden then
			local dx, dy, dz = b.cx - ex, b.cy - ey, b.cz - ez
			local along = dx * fx + dy * fy + dz * fz
			local r = b.radius
			if along < -r then
				hidden = true
			else
				-- outside the cone by more than its radius
				local d2 = dx * dx + dy * dy + dz * dz
				local side = sqrt(math.max(d2 - along * along, 0))
				if side * cosH - along * sinH > r then hidden = true end
			end
		end
		b.hidden = hidden
		if not hidden then drawn = drawn + 1 end
	end
	world.drawn = drawn
end

-- (counters for the autotest's perf windows: meshes drawn, material passes set up)
Q3MAP.MeshDraws, Q3MAP.MapPasses = 0, 0
local function drawBatch(batch, mat)
	render.SetMaterial(mat)
	local list = batch.meshes
	if list.ring then list.frame = FrameNumber() end
	for i = 1, #list do list[i]:Draw() end
	Q3MAP.MeshDraws, Q3MAP.MapPasses = Q3MAP.MeshDraws + #list, Q3MAP.MapPasses + 1
end

-- the NPC pack's stage loop calls this once per stage
local curBatch
local function stageDraw(s)
	local list
	if s.def.q3lm then list = curBatch.lmMeshes
	elseif s.env then list = curBatch.envMeshes
	else list = curBatch.meshes end
	if not list then return end
	if list.ring then list.frame = FrameNumber() end
	for i = 1, #list do list[i]:Draw() end
	Q3MAP.MeshDraws, Q3MAP.MapPasses = Q3MAP.MeshDraws + #list, Q3MAP.MapPasses + 1
end
local stageCtx = {}
local function drawStaged(list, wantTranslucent)
	local any = false
	for _, batch in ipairs(list) do
		local e = batch.entry
		-- (e.rest: the stages after a texture x lightmap pair drawn as one pass in the opaque list)
		local shader = (e.mode == "staged" and (e.translucent or false) == wantTranslucent and e.shader) or (not wantTranslucent and e.rest)
		if shader and not batch.hidden then
			if not any then
				any = true
				Q3NPC.BeginShaderBatch()
				stageCtx.time, stageCtx.pass = CurTime(), nil
			end
			curBatch = batch
			Q3NPC.RenderShader(shader, stageCtx, stageDraw)
		end
	end
	if any then Q3NPC.EndShaderBatch() end
end

function Q3MAP.DrawOpaqueList(list)
	local P = Q3MAP.Prof
	local t0 = P and SysTime()
	for _, batch in ipairs(list) do
		local e = batch.entry
		if e.mode ~= "staged" and not batch.hidden then
			if batch.lmTex then render.SetLightmapTexture(batch.lmTex) end
			drawBatch(batch, e.mat)
		end
	end
	local t1 = P and SysTime()
	drawStaged(list, false)
	if P then P.plain, P.staged = P.plain + t1 - t0, P.staged + SysTime() - t1 end
end

function Q3MAP.DrawTranslucentList(list)
	for _, batch in ipairs(list) do
		local e = batch.entry
		if e.mode ~= "staged" and not batch.hidden then
			if e.translucent and e.mat then
				if e.mode == "filter" then
					render.OverrideBlend(true, BLEND_DST_COLOR, BLEND_ZERO, BLENDFUNC_ADD)
					drawBatch(batch, e.mat)
					render.OverrideBlend(false)
				else
					drawBatch(batch, e.mat)
				end
			end
			for _, o in ipairs(e.overlays) do drawBatch(batch, o.mat) end
		end
	end
	drawStaged(list, true)
end

-- cl_fog.lua: the cut-out batches of the shaders in `set` (shader indices) drawn again for their stencil marks (colour
-- writes are off, the caller sets the stencil): the same meshes, the same alpha test, so only the pixels the surface
-- drew are marked. Staged shaders get a copy of their first (alpha tested) stage as the marking shader.
local function markShader(world, e)
	if e.markShader == nil then
		e.markShader = false
		local def = Q3MAP.ShaderDefs and Q3MAP.ShaderDefs[e.name]
		local st = def and def.stages and def.stages[1]
		if st and st.alphaFunc then
			local mdef = { name = def.name, parms = def.parms, cull = def.cull, polygonOffset = def.polygonOffset, stages = { st } }
			e.markShader = Q3MAP.StagedShader(mdef, nil, "q3map:" .. world.serial .. ":" .. e.name .. ":mark") or false
		end
	end
	return e.markShader
end
function Q3MAP.DrawFogMarks(world, set)
	local any = false
	for _, batch in ipairs(world.opaque) do
		local e = batch.entry
		if set[batch.shaderIdx] and not batch.hidden and batch.meshes then
			if e.mode == "staged" then
				local shader = markShader(world, e)
				if shader then
					if not any then
						any = true
						Q3NPC.BeginShaderBatch()
						stageCtx.time, stageCtx.pass = CurTime(), nil
					end
					curBatch = batch
					Q3NPC.RenderShader(shader, stageCtx, stageDraw)
				end
			elseif e.mat and not e.translucent then
				if batch.lmTex then render.SetLightmapTexture(batch.lmTex) end
				drawBatch(batch, e.mat)
			end
		end
	end
	if any then Q3NPC.EndShaderBatch() end
end

-- movers are drawn where their entity is: the meshes hold the rest position, the matrix moves / turns them
-- about the entity's origin
local moverEnts, nextMoverScan = {}, 0
local NO_LIST = {}
local moverMatrix = Matrix()
function Q3MAP.DrawMovers(world, translucent)
	if not world.moverDraw or #world.moverDraw == 0 then return end
	local now = RealTime()
	if now > nextMoverScan then
		nextMoverScan = now + 0.5
		moverEnts = {}
		for _, e in ipairs(ents.FindByClass("q3map_mover")) do
			if e:GetSerial() == world.serial then moverEnts[e:GetChunk()] = e end
		end
	end
	-- culled where they are now, as the map's batches are: behind the camera / outside the view cone, or in a part of
	-- the map the camera's cluster cannot see (all of them were drawn every frame: ~0.37 ms a frame of q3dm12's map
	-- drawing). Not in a mirror / portal view (its own camera) or with q3map_cull 0.
	local vc = world.viewCone
	local cull = vc and vc.frame == FrameNumber() and not Q3MAP.MirrorPass and cvCull:GetBool() and world.visFrame == vc.frame
	local bsp, camCluster = world.bsp, world.visCluster or -1
	for id, d in ipairs(world.moverDraw) do
		local list = translucent and d.translucent or d.opaque
		local e = moverEnts[id]
		if #list > 0 and cull and d.reach and IsValid(e) then
			local p = e:GetPos()
			local dx, dy, dz = p.x - vc.ex, p.y - vc.ey, p.z - vc.ez
			local along = dx * vc.fx + dy * vc.fy + dz * vc.fz
			local r = d.reach
			-- (never hidden while the camera is on it or near it: standing on a mover, its centre can lie in a
			-- cluster the camera's cluster does not see, or behind the camera, and its top went undrawn)
			local near = dx * dx + dy * dy + dz * dz < (r + 512) * (r + 512)
			local hide = not near and along < -r
			if not hide and not near then
				local side = sqrt(math.max(dx * dx + dy * dy + dz * dz - along * along, 0))
				hide = side * vc.cosH - along * vc.sinH > r
			end
			-- (the visibility of the cluster its centre is in only for compact movers: a long platform reaches into
			-- clusters its centre's cluster does not see)
			if not hide and not near and camCluster >= 0 and r < 256 then
				local c = Q3MAP.PointCluster(bsp, Q3MAP.ToQ3(world, p))
				if c >= 0 and not Q3MAP.ClusterVisible(bsp, camCluster, c) then hide = true end
			end
			if hide then list = NO_LIST end
		end
		if #list > 0 then
			local moved = IsValid(e)
			if moved then
				moverMatrix:Identity()
				-- (pendulum blades side by side share their side planes and turn about the same axis: faces that
				-- coincide for ever z-fight where the blades cross, which the map allows; each blade is drawn a hair
				-- further along the swing axis than the last, far below the depth buffer's step at any distance seen)
				local pos = e:GetPos()
				local mv = world.movers and world.movers[id]
				if mv and mv.class == "func_pendulum" then pos = pos + Vector((id % 5) * 0.03, 0, 0) end
				moverMatrix:Translate(pos)
				moverMatrix:Rotate(e:GetAngles())
				moverMatrix:Translate(-d.center)
				cam.PushModelMatrix(moverMatrix)
			end
			if translucent then Q3MAP.DrawTranslucentList(list) else Q3MAP.DrawOpaqueList(list) end
			if moved then cam.PopModelMatrix() end
		end
	end
end

-- (drawn right before the translucent pass rather than in PostDrawOpaqueRenderables: in a level whose world is
-- nothing but sky, like the carrier level, what is drawn in the opaque hook never reaches the screen)
-- In the carrier level the engine never calls the opaque hooks at all, so what other addons draw there is lost:
-- the NPC pack's gibs and brass shells (PostDrawOpaqueRenderables) were invisible on a Quake III level. They
-- are run from here, right after the map's opaque geometry, in the frames in which the engine did not run them.
local opaqueSeen, relaying, relayedFrame = -1, false, -1
Q3MAP.OpaqueRelays = 0
hook.Add("PostDrawOpaqueRenderables", "q3map_opaque_seen", function(_, sky, sky3d)
	if not relaying and not sky and not sky3d then opaqueSeen = FrameNumber() end
end)
local function relayOpaque()
	local fn = FrameNumber()
	-- (once a frame, also when the frame has more than one view: the NPC pack moves its gibs in that hook)
	if relaying or opaqueSeen == fn or relayedFrame == fn or not GetGlobalBool("q3map_void", false) then return end
	relayedFrame = fn
	relaying = true
	Q3MAP.OpaqueRelays = Q3MAP.OpaqueRelays + 1
	local ok, err = pcall(hook.Run, "PostDrawOpaqueRenderables", false, false, false)
	relaying = false
	if not ok then ErrorNoHalt("[Q3 Maps] opaque hooks: " .. tostring(err) .. "\n") end
end

hook.Add("PreDrawTranslucentRenderables", "q3map_draw", function(_, sky, sky3d)
	local world = Q3MAP.World
	if sky or sky3d or not world or not world.opaque or not cvDraw:GetBool() then return end
	-- (Q3MAP.Prof: set by the autotest's perf windows, the time of each part, summed over the frames)
	local P = Q3MAP.Prof
	local t0 = P and SysTime()
	updateVisibility(world)
	local t1 = P and SysTime()
	animate(world)
	local t2 = P and SysTime()
	-- (the second view of a mirror / portal camera: the host level sky is covered here, see cl_sky.lua)
	if Q3MAP.MirrorPass then Q3MAP.DrawSky(Q3MAP.MirrorPass.ang) end
	Q3MAP.DrawOpaqueList(world.opaque)
	local t3 = P and SysTime()
	Q3MAP.DrawFog(world)
	local t4 = P and SysTime()
	Q3MAP.DrawMovers(world, false)
	local t5 = P and SysTime()
	relayOpaque()
	if P then
		local t6 = SysTime()
		P.vis, P.anim, P.opaque, P.fog, P.movers, P.relay = P.vis + t1 - t0, P.anim + t2 - t1, P.opaque + t3 - t2, P.fog + t4 - t3,
			P.movers + t5 - t4, P.relay + t6 - t5
	end
end)

hook.Add("PostDrawTranslucentRenderables", "q3map_draw", function(_, sky, sky3d)
	local world = Q3MAP.World
	if sky or sky3d or not world or not world.translucent or not cvDraw:GetBool() then return end
	local P = Q3MAP.Prof
	local t0 = P and SysTime()
	updateVisibility(world)
	animate(world)
	Q3MAP.DrawTranslucentList(world.translucent)
	Q3MAP.DrawMovers(world, true)
	if P then P.trans = P.trans + SysTime() - t0 end
end)

-- ---- following the server ----
local function freeWorld()
	local w = Q3MAP.World
	if not w then return end
	for _, list in ipairs(w.lists or {}) do
		for _, batch in ipairs(list) do
			replaced(batch.meshes)
			replaced(batch.lmMeshes)
			replaced(batch.envMeshes)
			destroyRings(batch)
			batch.meshes, batch.lmMeshes, batch.envMeshes = nil, nil, nil
		end
	end
	Q3MAP.FreeSky(w)
	Q3MAP.World = nil
end

function Q3MAP.ClientLoad(name, serial, scale, origin)
	Q3MAP.CancelJob("load")
	freeWorld()
	Q3MAP.Status = "Loading Quake III map " .. name .. "..."
	Q3MAP.RunJob("load", function()
		if not (Q3NPC and Q3NPC.Loaded) then error("the Quake III NPC pack (Quake 3 Full Pack) is not installed") end
		local world = Q3MAP.BuildWorld(name, serial, scale, origin)
		Q3MAP.World = world -- collision entities can build their physics from here on
		if not Q3MAP.ShaderDefs then Q3MAP.LoadShaderScripts() end
		Q3MAP.Status = "Loading Quake III map " .. name .. ": textures and meshes..."
		buildRender(world)
		world.ready = true
		world.loadTime = SysTime()
	end, function(ok, err)
		Q3MAP.Status = nil
		if not ok then
			freeWorld()
			chat.AddText(Color(255, 90, 90), "[Q3 Maps] ", color_white, "Could not load " .. name .. " on this client: ", tostring(err))
		else
			hook.Run("Q3MapLoaded", Q3MAP.World)
		end
	end)
end

-- (not before the client is fully in the level: materials made from data/ images during the connection
-- can come out blank)
local entered
hook.Add("InitPostEntity", "q3map_entered", function() entered = SysTime() end)
timer.Create("q3map_sync", 0.25, 0, function()
	if not entered or SysTime() - entered < 1 or not IsValid(LocalPlayer()) then return end
	local serial = GetGlobalInt("q3map_serial", 0)
	if serial == (Q3MAP.ClientSerial or 0) then return end
	Q3MAP.ClientSerial = serial
	if serial == 0 then
		Q3MAP.CancelJob("load")
		Q3MAP.Status = nil
		freeWorld()
	else
		Q3MAP.ClientLoad(GetGlobalString("q3map_name", ""), serial, GetGlobalFloat("q3map_scale", 1.2), GetGlobalVector("q3map_origin", vector_origin))
	end
end)

-- lighting / tessellation settings changed: rebuild from the same bsp
concommand.Add("q3map_rebuild", function()
	local w = Q3MAP.World
	if not w then return end
	Q3MAP.ResetMaterials()
	Q3MAP.ClientLoad(w.name, w.serial, w.scale, w.origin)
end, nil, "Rebuild the loaded map's graphics (meshes, lightmaps, materials) from the same map after changing a q3map_ lighting or detail setting, or after q3map_clearcache")

hook.Add("HUDPaint", "q3map_status", function()
	if not Q3MAP.Status then return end
	draw.SimpleTextOutlined(Q3MAP.Status, "DermaLarge", ScrW() / 2, ScrH() * 0.8, color_white, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER, 1, color_black)
end)

net.Receive("q3map_notify", function()
	chat.AddText(Color(255, 160, 40), "[Q3 Maps] ", color_white, net.ReadString())
end)
