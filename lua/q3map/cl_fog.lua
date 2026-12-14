-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III Mount (client): fog volumes (the sea of coralctf, the hell fog of q3dm12, q3tourney5's fog ...).
-- Quake III fogs the surfaces that lie inside a fog brush (face.effect names the brush) with a second pass over them
-- (RB_FogPass): texture coordinates per vertex from the view (RB_CalcFogTexCoords), the fog image looked up per pixel
-- for the alpha, the fog colour blended over the surface. Here the same, with the triangles of those surfaces in one
-- dynamic mesh set per fog volume, drawn right after the map's opaque geometry; the coordinates are refreshed when the
-- eye moved or turned. Quake III blends in gamma space, GMod's frame buffer in linear space: the mesh is drawn twice,
-- multiplying the frame buffer by one image and adding another (sh_fog.lua Q3MAP.FogBlend: per texel of the fog image,
-- the multiply / add that give Quake III's result on dark and bright surfaces alike).
-- Alpha-tested (cut-out) surfaces (coralctf's fish and sharks, fences, foliage) are fogged where their texture is drawn
-- (Quake III: depth func EQUAL after the alpha stage): DrawFog first draws those batches again with colour writes off,
-- an alpha test and a stencil write (the marks), then their fog triangles with the stencil test (own meshes per fog
-- volume, no depth test: a deformVertexes wave moves a fish by a few units). Translucent / additive surfaces are not
-- fogged; the second view of a mirror / portal skips the fog.

Q3MAP = Q3MAP or {}

local cvFog = CreateClientConVar("q3map_fog", "1", false, false, "Draw Quake III fog volumes (water colour, hell fog, ...)")

local floor = math.floor
local CHUNK = 12000              -- vertices per mesh
local MAX_VERTS = 240000         -- a fog volume holds at most this many vertices
local TICK = 1 / 15              -- the coordinates are refreshed at most this often ...
local MOVE2 = 4 * 4              -- ... when the eye moved more than this (Quake III units) ...
local TURN = 0.9998              -- ... or turned more than about 1 degree (cosine)
local FOG_S, FOG_T = 256, 32     -- the fog image (R_CreateFogImage)

local live                       -- { world = world, fogs = {...} }
local vpos = Vector()
local RETIRE = 0.5               -- a replaced mesh is destroyed this many seconds later
local retired = {}               -- { mesh, time } of replaced meshes the render thread may still draw
-- Each chunk has SETS meshes used in turn; a refresh refills the one that has not been drawn for AGE frames.
-- (Making and destroying meshes while moving cost ~3.5 ms a frame on q3tourney2, 1080p, whatever their size: the
-- engine waits for its render thread. Refilling a mesh the render thread may still be drawing crashed the game, so
-- a mesh drawn in the last AGE frames is never refilled.)
local SETS, AGE = 3, 4

local function destroyRetired(all)
	local now = RealTime()
	local keep = 0
	for i = 1, #retired do
		local r = retired[i]
		if all or now - r[2] > RETIRE then
			if IsValid(r[1]) then r[1]:Destroy() end
		else
			keep = keep + 1
			retired[keep] = r
		end
	end
	for i = #retired, keep + 1, -1 do retired[i] = nil end
end

local function freeFog()
	if not live then return end
	for _, F in ipairs(live.fogs) do
		for _, c in ipairs(F.chunks) do
			for k = 1, SETS do
				local m = c.ring and c.ring[k]
				if m and IsValid(m) then m:Destroy() end
			end
			c.ring, c.mesh = nil, nil
		end
	end
	destroyRetired(true)
	live.world.fog = nil
	live = nil
end
Q3MAP.FreeFog = freeFog

-- a mesh is only freed with its world: when the map goes away
timer.Create("q3map_fog_free", 2, 0, function()
	if live and live.world ~= Q3MAP.World then freeFog() end
end)

-- one triangle (Quake III space) into a fog's vertex arrays
local function addTri(F, ax, ay, az, bx, by, bz, cx, cy, cz)
	local n = F.n
	if n >= MAX_VERTS then return end
	local qx, qy, qz = F.qx, F.qy, F.qz
	qx[n + 1], qy[n + 1], qz[n + 1] = ax, ay, az
	qx[n + 2], qy[n + 2], qz[n + 2] = bx, by, bz
	qx[n + 3], qy[n + 3], qz[n + 3] = cx, cy, cz
	F.n = n + 3
end

-- side 1: the triangle as the map draws it (culled from behind), -1: the other way round, 0: both
local function putTri(F, side, ax, ay, az, bx, by, bz, cx, cy, cz)
	if side >= 0 then addTri(F, ax, ay, az, bx, by, bz, cx, cy, cz) end
	if side <= 0 then addTri(F, ax, ay, az, cx, cy, cz, bx, by, bz) end
end

-- shaders that are not fogged here: additive ones and translucent ones (glass, water: Quake III gives them no fog pass,
-- sort > opaque), and alpha-tested ones (Quake III fogs only their drawn pixels, depth func EQUAL; drawn here over the
-- whole triangle the fog would show the cut-out parts as a fogged rectangle)
local function isCutout(def)
	local st = def and def.stages and def.stages[1]
	if not st or not st.alphaFunc or def.deforms and Q3MAP.IsAutosprite and Q3MAP.IsAutosprite(def.deforms) then return false end
	return not st.src or (st.src == "GL_ONE" and st.dst == "GL_ZERO")
end
local function unfogged(def)
	local st = def and def.stages and def.stages[1]
	if not st then return false end
	if st.alphaFunc then return true end
	if not st.src then return false end
	if st.dst == "GL_ONE" then return true end
	if st.src == "GL_ONE" and st.dst == "GL_ZERO" then return false end
	if st.src == "GL_DST_COLOR" and st.dst == "GL_ZERO" then return false end
	return true
end

-- the two images of one fog colour (multiply, add), as materials: per texel of Quake III's fog image the linear factors
-- of Q3MAP.FogBlend; written to the data cache once per colour
local fogMats, fogTex = {}, {}
local function fogMaterials(e, cut)
	local key = string.format("fog3_%d_%d_%d", floor(e.r * 1000 + 0.5), floor(e.g * 1000 + 0.5), floor(e.b * 1000 + 0.5))
	local mkey = cut and key .. "c" or key
	local m = fogMats[mkey]
	if m then return m[1], m[2] end
	-- (the texels are sRGB-decoded on the way to the linear frame buffer: measured, a texel holding 35 shows as 36 in a
	-- full-fog view of q3dm12, where (35/255)^2.2 would give 31; linear bytes 55,3,3 showed as 55,4,3)
	local enc = Q3MAP.SRGBEncode
	local function b(l)
		if l <= 0 then return 0 end
		if l >= 1 then return 255 end
		return floor(255 * enc(l) + 0.5)
	end
	local schar = string.char
	local rowsM, rowsA = {}, {}
	for y = 0, FOG_T - 1 do
		local rm, ra = { "\0" }, { "\0" }
		for x = 0, FOG_S - 1 do
			local al = Q3MAP.FogFactor((x + 0.5) / FOG_S, (y + 0.5) / FOG_T)
			local mr, mg, mb, ar, ag, ab = Q3MAP.FogBlend(al, e.r, e.g, e.b)
			rm[x + 2] = schar(b(mr), b(mg), b(mb))
			ra[x + 2] = schar(b(ar), b(ag), b(ab))
		end
		rowsM[y + 1], rowsA[y + 1] = table.concat(rm), table.concat(ra)
	end
	local mats = {}
	for i, rows in ipairs({ rowsM, rowsA }) do
		local name = key .. (i == 1 and "_mul.png" or "_add.png")
		local tex = fogTex[name]
		if not tex then
			Q3MAP.WriteCache(name, Q3MAP.EncodePNG(FOG_S, FOG_T, 2, table.concat(rows)))
			-- (no mips, clamped to the edges, filtered: as the fog image)
			tex = Q3MAP.DataTexture(Q3MAP.CachePath .. name, "smooth")
			if not tex then return nil end
			fogTex[name] = tex
		end
		-- $decal: a depth bias, so the layer is not lost to depth fighting with the surface it lies on (Quake III's fog
		-- pass draws with depth func EQUAL); $translucent: no depth write; culled like the map's meshes
		mats[i] = CreateMaterial("q3map_" .. mkey .. (i == 1 and "_mul" or "_add"), "UnlitGeneric", { ["$basetexture"] = tex:GetName(),
			["$translucent"] = 1, ["$decal"] = cut and 0 or 1, ["$ignorez"] = cut and 1 or 0 })
	end
	fogMats[mkey] = mats
	return mats[1], mats[2]
end

-- called once the world's meshes are built (cl_render.lua buildRender)
function Q3MAP.BuildFog(world)
	freeFog()
	local bsp = world.bsp
	if not bsp.effects or not bsp.effects[0] then return end
	local defs = Q3MAP.ShaderDefs or {}
	if Q3MAP.FogSetup(bsp, defs) == 0 then return end
	local fogs, byEffect, cuts, cutBy, cutSet = {}, {}, {}, {}, {}
	local i = 0
	while bsp.effects[i] do
		local e = bsp.effects[i]
		if e.valid then
			local F = { e = e, n = 0, qx = {}, qy = {}, qz = {}, chunks = {}, name = e.name }
			byEffect[i] = F
			fogs[#fogs + 1] = F
			local C = { e = e, n = 0, qx = {}, qy = {}, qz = {}, chunks = {}, name = e.name, cut = true }
			cutBy[i] = C
			cuts[#cuts + 1] = C
		end
		i = i + 1
	end
	local model = bsp.models[0]
	local level = math.Clamp(GetConVar("q3map_patchlevel") and GetConVar("q3map_patchlevel"):GetInt() or 5, 1, 12)
	-- (a "surfaceparm sky" shader without skyparms is an ordinary surface to Quake III's renderer and gets the fog pass:
	-- q3tourney5's black pit walls xblacksky_dm7 show as solid fog colour; only real skies (skyparms) are left out)
	local SKIP = Q3MAP.SURF_NODRAW
	local STRIDE = Q3MAP.VERT_STRIDE
	local verts, mv = bsp.verts, bsp.meshverts
	for fi = model.face, model.face + model.numFaces - 1 do
		local f = bsp.faces[fi]
		local sh = f and bsp.shaders[f.shader]
		if f and sh and (f.type == 1 or f.type == 2 or f.type == 3) then
			local def = defs[sh.name]
			local F
			if def and def.fog then
				-- the fog brush's own surface, seen from inside the fog (a layer of the fog colour): the copy that faces
				-- into the fog carries the fog's index; the outward copy (effect -1) gets no fog pass in Quake III either
				-- (both drawn without culling would blend the layer twice)
				F = byEffect[f.effect]
			elseif f.effect >= 0 and byEffect[f.effect] and bit.band(sh.flags, SKIP) == 0
				and not (def and (def.sky or def.parms.nodraw)) and not unfogged(def) then
				F = byEffect[f.effect]
			end
			local C = f.effect >= 0 and cutBy[f.effect] or nil
			if C and not F and bit.band(sh.flags, SKIP) == 0 and not (def and (def.sky or def.parms.nodraw)) and isCutout(def) then
				F = C
				cutSet[f.shader] = true
			end
			if F then
				-- the fog pass culls like the surface's shader (RB_FogPass: GL_Cull(shader->cullType)): a wall seen from
				-- behind is not fogged (fogging it again would fog what lies behind it twice)
				local cull = def and def.cull
				local side = F.cut and 0 or (cull == "none" or cull == "disable" or cull == "twosided") and 0
					or (cull == "back" or cull == "backside" or cull == "backsided") and -1 or 1
				if f.type == 1 or f.type == 3 then
					for k = f.meshvert, f.meshvert + f.numMeshverts - 3, 3 do
						local a, b, c = (f.vertex + mv[k]) * STRIDE, (f.vertex + mv[k + 1]) * STRIDE, (f.vertex + mv[k + 2]) * STRIDE
						putTri(F, side, verts[a + 1], verts[a + 2], verts[a + 3], verts[b + 1], verts[b + 2], verts[b + 3],
							verts[c + 1], verts[c + 2], verts[c + 3])
					end
				else
					local v, w, h = Q3MAP.Tessellate(bsp, f, level)
					if v then
						for row = 0, h - 2 do
							for col = 0, w - 2 do
								local a, b = (row * w + col) * STRIDE, (row * w + col + 1) * STRIDE
								local c, d = ((row + 1) * w + col) * STRIDE, ((row + 1) * w + col + 1) * STRIDE
								putTri(F, side, v[a + 1], v[a + 2], v[a + 3], v[c + 1], v[c + 2], v[c + 3], v[b + 1], v[b + 2], v[b + 3])
								putTri(F, side, v[b + 1], v[b + 2], v[b + 3], v[c + 1], v[c + 2], v[c + 3], v[d + 1], v[d + 2], v[d + 3])
							end
						end
					end
				end
			end
		end
		Q3MAP.Breath()
	end
	local usable = {}
	local total = 0
	for _, F in ipairs(fogs) do
		if F.n > 0 then
			F.mulMat, F.addMat = fogMaterials(F.e)
			if F.mulMat then
				usable[#usable + 1] = F
				total = total + F.n
				for first = 1, F.n, CHUNK do
					F.chunks[#F.chunks + 1] = { first = first, last = math.min(first + CHUNK - 1, F.n) }
				end
			end
		end
	end
	local usableCuts, cutTotal, any = {}, 0, next(cutSet) ~= nil
	for _, C in ipairs(cuts) do
		if any and C.n > 0 then
			C.mulMat, C.addMat = fogMaterials(C.e, true)
			if C.mulMat then
				usableCuts[#usableCuts + 1] = C
				cutTotal = cutTotal + C.n
				for first = 1, C.n, CHUNK do
					C.chunks[#C.chunks + 1] = { first = first, last = math.min(first + CHUNK - 1, C.n) }
				end
			end
		end
	end
	if #usable == 0 and #usableCuts == 0 then return end
	local all = {}
	for _, F in ipairs(usable) do all[#all + 1] = F end
	for _, C in ipairs(usableCuts) do all[#all + 1] = C end
	live = { world = world, fogs = all }
	world.fog = { list = usable, cuts = usableCuts, cutSet = cutSet, nextTick = 0, lx = 1e9, ly = 0, lz = 0, lfx = 0, lfy = 0, lfz = 0, on = false }
	print(string.format("[Q3 Maps] fog: %d volume(s), %d vertices, cut-out %d vertices", #usable, total, cutTotal))
end

-- one fog's meshes for this eye and view direction: positions + the fog texture coordinates of every vertex
-- (the meshes have the vertex format of the fog material: position and texture coordinates, no colour). Each refresh
-- (at most 15 a second) refills the chunk's next mesh of its ring (SETS, AGE above); only when that one was drawn
-- too recently (a frame rate under ~60 with 15 refreshes a second) a new mesh is made and the old one retired,
-- destroyed half a second later.
local fogTC, fogEye = Q3MAP.FogTexCoord, Q3MAP.FogEyeDepth
local function rebuild(F, ex, ey, ez, fx, fy, fz, S, ox, oy, oz)
	local e = F.e
	local eyeT = fogEye(e, ex, ey, ez)
	local qx, qy, qz = F.qx, F.qy, F.qz
	local now, fn = RealTime(), FrameNumber()
	for _, c in ipairs(F.chunks) do
		c.ring, c.used = c.ring or {}, c.used or {}
		local k = (c.k or 0) % SETS + 1
		c.k = k
		local m = c.ring[k]
		if not (m and IsValid(m)) or fn - (c.used[k] or -100) < AGE then
			if m and IsValid(m) then retired[#retired + 1] = { m, now } end
			m = Mesh(F.mulMat)
			c.ring[k] = m
		end
		c.mesh = m
		c.used[k] = fn
		mesh.Begin(m, MATERIAL_TRIANGLES, (c.last - c.first + 1) / 3)
		for i = c.first, c.last do
			local x, y, z = qx[i], qy[i], qz[i]
			local s, t = fogTC(e, eyeT, (x - ex) * fx + (y - ey) * fy + (z - ez) * fz, x, y, z)
			vpos:SetUnpacked(x * S + ox, y * S + oy, z * S + oz)
			mesh.Position(vpos)
			mesh.TexCoord(0, s, t)
			mesh.AdvanceVertex()
		end
		mesh.End()
	end
end

-- every corner of the fog's bounds behind the camera plane: nothing of it can be seen
local function behind(e, ex, ey, ez, fx, fy, fz)
	for ix = 0, 1 do
		local x = ix == 0 and e.minx or e.maxx
		for iy = 0, 1 do
			local y = iy == 0 and e.miny or e.maxy
			for iz = 0, 1 do
				local z = iz == 0 and e.minz or e.maxz
				if (x - ex) * fx + (y - ey) * fy + (z - ez) * fz >= 0 then return false end
			end
		end
	end
	return true
end

-- Models in a fog volume (items, weapons, power-ups, bots): Quake III gives every model surface inside a fog brush
-- the same fog pass as the map (R_ComputeFogNum by the model's bounds, then RB_FogPass). The NPC pack draws the
-- models (Q3NPC.DrawMD3) and asks here, once a model, at its centre: nil when no fog volume holds the point (or fog
-- is off), else the factors of the two fog passes as $color values (gamma encoded, the shader makes them linear),
-- as for the map: the frame buffer times (mr, mg, mb), then plus (ar, ag, ab) (BLEND_ZERO / BLEND_SRC_COLOR, then BLEND_ONE / BLEND_ONE, drawn over the finished surface).
-- One fog value a model: Quake III works it out per vertex, which differs only on models that reach far into a fog.
local mfFrame = -1
local mfFx, mfFy, mfFz, mfEx, mfEy, mfEz = 0, 0, 1, 0, 0, 0
local function modelFog(pos, encode)
	local world = Q3MAP.World
	local fog = world and world.fog
	if not fog or Q3MAP.MirrorPass or not cvFog:GetBool() then return nil end
	local S, o = world.scale, world.origin
	local x, y, z = (pos.x - o.x) / S, (pos.y - o.y) / S, (pos.z - o.z) / S
	for _, F in ipairs(fog.list) do
		local e = F.e
		if x >= e.minx and x <= e.maxx and y >= e.miny and y <= e.maxy and z >= e.minz and z <= e.maxz then
			local fn = FrameNumber()
			if fn ~= mfFrame then
				mfFrame = fn
				local eye, fwd = EyePos(), EyeAngles():Forward()
				mfEx, mfEy, mfEz = (eye.x - o.x) / S, (eye.y - o.y) / S, (eye.z - o.z) / S
				mfFx, mfFy, mfFz = fwd.x, fwd.y, fwd.z
			end
			local depth = (x - mfEx) * mfFx + (y - mfEy) * mfFy + (z - mfEz) * mfFz
			local s, t = fogTC(e, fogEye(e, mfEx, mfEy, mfEz), depth, x, y, z)
			local a = Q3MAP.FogFactor(s, t)
			if a <= 0 then return nil end
			-- (a material's $color is taken as a gamma value and made linear by the shader: the linear factors are
			-- handed out encoded, as the map's fog images hold them; linear ones showed the added fog colour far too
			-- dark on q3tourney5's items)
			local mr, mg, mb, ar, ag, ab = Q3MAP.FogBlend(a, e.r, e.g, e.b)
			if not encode then return mr, mg, mb, ar, ag, ab end
			local enc = Q3MAP.SRGBEncode
			return enc(mr), enc(mg), enc(mb), enc(ar), enc(ag), enc(ab)
		end
	end
	return nil
end
function Q3MAP.ModelFog(pos) return modelFog(pos, true) end
-- the same factors, linear: for render.SetColorModulation (cl_npcfog.lua: other addons' / the game's NPCs)
function Q3MAP.ModelFogLinear(pos) return modelFog(pos, false) end

-- cl_render.lua: right after the map's opaque geometry
function Q3MAP.DrawFog(world)
	local fog = world.fog
	if not fog or Q3MAP.MirrorPass then return end
	if not cvFog:GetBool() then
		fog.on = false
		return
	end
	local now = RealTime()
	if now >= fog.nextTick or not fog.on then
		fog.nextTick = now + TICK
		local S, o = world.scale, world.origin
		local ox, oy, oz = o.x, o.y, o.z
		local eye = EyePos()
		local fwd = EyeAngles():Forward()
		local ex, ey, ez = (eye.x - ox) / S, (eye.y - oy) / S, (eye.z - oz) / S
		local fx, fy, fz = fwd.x, fwd.y, fwd.z
		local dx, dy, dz = ex - fog.lx, ey - fog.ly, ez - fog.lz
		if not fog.on or dx * dx + dy * dy + dz * dz > MOVE2 or fx * fog.lfx + fy * fog.lfy + fz * fog.lfz < TURN then
			fog.on = true
			fog.lx, fog.ly, fog.lz, fog.lfx, fog.lfy, fog.lfz = ex, ey, ez, fx, fy, fz
			for _, list in ipairs({ fog.list, fog.cuts }) do
				for _, F in ipairs(list) do
					F.hidden = behind(F.e, ex, ey, ez, fx, fy, fz)
					if not F.hidden then rebuild(F, ex, ey, ez, fx, fy, fz, S, ox, oy, oz) end
				end
			end
		end
	end
	-- the frame buffer times the first image, then plus the second (linear).
	-- Each pixel is fogged once: where two faces' fog triangles meet (the seams between brushes) the passes drew
	-- twice and the added fog colour showed as bright lines. The stencil counts: the multiply pass only where it is
	-- 0 (then 1), the add pass only where it is 1 (then 2).
	local fn = FrameNumber()
	render.ClearStencil()
	render.SetStencilEnable(true)
	render.SetStencilWriteMask(255)
	render.SetStencilTestMask(255)
	render.SetStencilFailOperation(STENCILOPERATION_KEEP)
	render.SetStencilZFailOperation(STENCILOPERATION_KEEP)
	render.SetStencilPassOperation(STENCILOPERATION_INCR)
	render.SetStencilCompareFunction(STENCILCOMPARISONFUNCTION_EQUAL)
	render.SetStencilReferenceValue(0)
	render.OverrideBlend(true, BLEND_ZERO, BLEND_SRC_COLOR, BLENDFUNC_ADD)
	for _, F in ipairs(fog.list) do
		if not F.hidden then
			render.SetMaterial(F.mulMat)
			for _, c in ipairs(F.chunks) do
				if c.mesh then c.mesh:Draw() c.used[c.k] = fn end
			end
		end
	end
	render.SetStencilReferenceValue(1)
	render.OverrideBlend(true, BLEND_ONE, BLEND_ONE, BLENDFUNC_ADD)
	for _, F in ipairs(fog.list) do
		if not F.hidden then
			render.SetMaterial(F.addMat)
			for _, c in ipairs(F.chunks) do
				if c.mesh then c.mesh:Draw() c.used[c.k] = fn end
			end
		end
	end
	render.OverrideBlend(false)
	-- cut-out surfaces: mark their drawn pixels (stencil 1), then fog only those (1 -> 2 -> 3)
	local cuts, anyCut = fog.cuts, false
	for _, C in ipairs(cuts) do
		if not C.hidden then anyCut = true break end
	end
	if anyCut then
		render.ClearStencil()
		render.SetStencilCompareFunction(STENCILCOMPARISONFUNCTION_ALWAYS)
		render.SetStencilPassOperation(STENCILOPERATION_REPLACE)
		render.SetStencilReferenceValue(1)
		render.OverrideColorWriteEnable(true, false)
		Q3MAP.DrawFogMarks(world, fog.cutSet)
		render.OverrideColorWriteEnable(false, false)
		render.SetStencilCompareFunction(STENCILCOMPARISONFUNCTION_EQUAL)
		render.SetStencilPassOperation(STENCILOPERATION_INCR)
		render.SetStencilReferenceValue(1)
		render.OverrideBlend(true, BLEND_ZERO, BLEND_SRC_COLOR, BLENDFUNC_ADD)
		for _, C in ipairs(cuts) do
			if not C.hidden then
				render.SetMaterial(C.mulMat)
				for _, c in ipairs(C.chunks) do
					if c.mesh then c.mesh:Draw() c.used[c.k] = fn end
				end
			end
		end
		render.SetStencilReferenceValue(2)
		render.OverrideBlend(true, BLEND_ONE, BLEND_ONE, BLENDFUNC_ADD)
		for _, C in ipairs(cuts) do
			if not C.hidden then
				render.SetMaterial(C.addMat)
				for _, c in ipairs(C.chunks) do
					if c.mesh then c.mesh:Draw() c.used[c.k] = fn end
				end
			end
		end
		render.OverrideBlend(false)
	end
	render.SetStencilEnable(false)
	if retired[1] then destroyRetired(false) end
end
