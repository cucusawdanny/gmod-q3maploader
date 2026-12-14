-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III Mount (client): the map's sky. A Quake III sky shader is a far box (skyparms env/name: six images)
-- and / or cloud layers (its stages) projected on a dome at cloud height (tr_sky.c). It is drawn behind everything,
-- in place of the host map's sky; the cloud layers go through the NPC pack's stage renderer.

Q3MAP = Q3MAP or {}

local SUFFIX = { "rt", "bk", "lf", "ft", "up", "dn" }
-- sky_texorder (tr_sky.c): the box face built by ST_TO_VEC[i] shows image SUFFIX[TEXORDER[i]]. (Without it the
-- "bk" and "lf" images were on each other's faces: a seam in the horizon of maps with a far box.)
local TEXORDER = { 1, 3, 2, 4, 5, 6 }
-- st_to_vec (tr_sky.c): which of (s, t, 1) becomes x, y, z on each box face
local ST_TO_VEC = { { 3, -1, 2 }, { -3, 1, 2 }, { 1, 3, 2 }, { -1, -3, 2 }, { -2, -1, 3 }, { 2, -1, -3 } }
local R = 4096 -- radiusWorld

local function faceVec(face, s, t)
	local b = { s, t, 1 }
	local k1, k2, k3 = ST_TO_VEC[face][1], ST_TO_VEC[face][2], ST_TO_VEC[face][3]
	return k1 < 0 and -b[-k1] or b[k1], k2 < 0 and -b[-k2] or b[k2], k3 < 0 and -b[-k3] or b[k3]
end

-- cloud layer texture coordinates of a direction (R_InitSkyTexCoords)
local function cloudST(x, y, z, h)
	local p = (1 / (2 * (x * x + y * y + z * z))) * (-2 * z * R + 2 * math.sqrt(z * z * R * R + 2 * x * x * R * h + x * x * h * h
		+ 2 * y * y * R * h + y * y * h * h + 2 * z * z * R * h + z * z * h * h))
	local vx, vy, vz = x * p, y * p, z * p + R
	local len = math.sqrt(vx * vx + vy * vy + vz * vz)
	return math.acos(vx / len), math.acos(vy / len)
end

-- the five upper faces of a box, subdivided like Quake III's sky (the bottom face has no clouds)
local function buildDome(height, mat)
	local SUB, DIST = 8, 512
	local m = Mesh(mat)
	mesh.Begin(m, MATERIAL_TRIANGLES, 5 * SUB * SUB * 4)
	local function vert(face, s, t)
		local x, y, z = faceVec(face, s, t)
		if z < -0.05 then z = -0.05 end -- the sides stop just under the horizon
		local u, v = cloudST(x, y, math.max(z, 0.02), height)
		mesh.Position(Vector(x * DIST, y * DIST, z * DIST))
		mesh.TexCoord(0, u, v)
		mesh.Color(255, 255, 255, 255)
		mesh.AdvanceVertex()
	end
	for face = 1, 5 do
		for i = 0, SUB - 1 do
			for j = 0, SUB - 1 do
				local s0, s1 = i / SUB * 2 - 1, (i + 1) / SUB * 2 - 1
				local t0, t1 = j / SUB * 2 - 1, (j + 1) / SUB * 2 - 1
				vert(face, s0, t0) vert(face, s1, t0) vert(face, s1, t1)
				vert(face, s0, t0) vert(face, s1, t1) vert(face, s0, t1)
				vert(face, s0, t0) vert(face, s1, t1) vert(face, s1, t0)
				vert(face, s0, t0) vert(face, s0, t1) vert(face, s1, t1)
			end
		end
	end
	mesh.End()
	return m
end

function Q3MAP.SetupSky(world)
	world.sky = nil
	local bsp = world.bsp
	local defs = Q3MAP.ShaderDefs or {}
	local def, best = nil, -1
	local count = {}
	local m0 = bsp.models[0]
	for i = m0.face, m0.face + m0.numFaces - 1 do
		local sh = bsp.shaders[bsp.faces[i].shader]
		if sh and defs[sh.name] and (defs[sh.name].sky or bit.band(sh.flags, Q3MAP.SURF_SKY) ~= 0) then
			count[sh.name] = (count[sh.name] or 0) + 1
		end
	end
	for name, n in pairs(count) do
		local d = defs[name]
		local hasBox = d.skyparms and d.skyparms[1] and d.skyparms[1] ~= "-"
		local hasClouds = false
		for _, st in ipairs(d.stages) do
			if st.map and string.sub(st.map, 1, 1) ~= "$" then hasClouds = true end
		end
		-- a far box beats a cloud layer beats nothing, then the most faces, the name last (never pairs() order):
		-- coralctf in the map packs has a box sky and blacksky (clouds only), and blacksky won on face count
		local score = n + (hasBox and 2000000 or (hasClouds and 1000000 or 0))
		if score > best or (score == best and def and name < def.name) then def, best = d, score end
	end
	if not def then return end
	local sky = { name = def.name }
	local parms = def.skyparms or {}
	if parms[1] and parms[1] ~= "-" then
		sky.box = {}
		for i = 1, 6 do
			local suf = SUFFIX[TEXORDER[i]]
			local p = Q3MAP.TexturePath(parms[1] .. "_" .. suf, true)
			if p then
				local mat = CreateMaterial("q3map_skybox_" .. world.serial .. "_" .. i, "UnlitGeneric", { ["$nocull"] = 1 })
				mat:SetTexture("$basetexture", Material(p, "smooth"):GetTexture("$basetexture"))
				sky.box[i] = mat
			end
		end
	end
	local shader = Q3MAP.StagedShader(def, nil, "q3map:sky:" .. world.serial .. ":" .. def.name, true)
	if shader then
		for _, s in ipairs(shader.stages) do s.depthWrite = false end
		sky.shader = shader
		sky.dome = buildDome(tonumber(parms[2]) or 512, shader.stages[1].mats[1])
	end
	world.sky = sky
end

function Q3MAP.FreeSky(world)
	if world.sky and world.sky.dome and IsValid(world.sky.dome) then world.sky.dome:Destroy() end
	for _, m in pairs(world.sky and world.sky.boxMeshes or {}) do
		if IsValid(m) then m:Destroy() end
	end
	world.sky = nil
end

local black = Color(0, 0, 0)
local ctx = {}
local dome
local function drawDome() dome:Draw() end
local CORNERS = { { -1, -1 }, { 1, -1 }, { 1, 1 }, { -1, 1 } }

-- the sky behind the map: ang = the direction of the view (the second view of a mirror / portal camera has its own)
function Q3MAP.DrawSky(ang)
	local world = Q3MAP.World
	local sky = world and world.ready and world.sky
	if not sky and not GetGlobalBool("q3map_void", false) then return end
	render.OverrideDepthEnable(true, false)
	cam.Start3D(vector_origin, ang)
	render.SetColorMaterial()
	render.DrawSphere(vector_origin, -900, 12, 12, black)
	if sky and sky.box then
		local D = 800
		for face = 1, 6 do
			local mat = sky.box[face]
			if mat then
				-- (built once: the box only turns with the view, which cam.Start3D does)
				sky.boxMeshes = sky.boxMeshes or {}
				local m = sky.boxMeshes[face]
				if not m then
					m = Mesh(mat)
					mesh.Begin(m, MATERIAL_QUADS, 2)
					for pass = 1, 2 do -- both windings: seen from inside whatever the cull state is
						for k = 1, 4 do
							local c = CORNERS[pass == 1 and k or 5 - k]
							local x, y, z = faceVec(face, c[1], c[2])
							mesh.Position(Vector(x * D, y * D, z * D))
							mesh.TexCoord(0, (c[1] + 1) * 0.5, 1 - (c[2] + 1) * 0.5)
							mesh.Color(255, 255, 255, 255)
							mesh.AdvanceVertex()
						end
					end
					mesh.End()
					sky.boxMeshes[face] = m
				end
				render.SetMaterial(mat)
				m:Draw()
			end
		end
	end
	if sky and sky.shader and sky.dome then
		dome = sky.dome
		ctx.time, ctx.pass = CurTime(), nil
		Q3NPC.RenderShader(sky.shader, ctx, drawDome)
	end
	cam.End3D()
	render.OverrideDepthEnable(false, false)
end

hook.Add("PostDraw2DSkyBox", "q3map_sky", function()
	-- (the second view runs this hook after the map: it gets its sky from cl_render.lua instead)
	if Q3MAP.MirrorPass then return end
	Q3MAP.DrawSky(EyeAngles())
end)
