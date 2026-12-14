-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III Mount (client): mirrors and portal cameras (R_MirrorViewBySurface / R_GetPortalOrientations).
-- A surface whose shader says "portal" shows a second view of the map: with no camera entity near it (a
-- misc_portal_surface without a target) the view of the room mirrored in the surface, with a target the view from a
-- misc_portal_camera. The second view is rendered into a render target (render.RenderView from RenderScene, only for
-- the nearest portal surface that is in sight, at a fraction of the screen size) and drawn on the surface with
-- screen space texture coordinates; the shader's own stages (the tint of mirror2, the glow of bugmirror) go over it
-- as usual (cl_render.lua draws them).

Q3MAP = Q3MAP or {}

local cvMirror = CreateClientConVar("q3map_mirrors", "1", true, false, "Draw reflections in Quake III mirrors and portal camera views")
local cvRes = CreateClientConVar("q3map_mirrorscale", "1", true, false, "Size of the mirror view as a fraction of the screen")
local cvFov = CreateClientConVar("q3map_mirrorfov", "1", true, false, "Test: factor on the tangent of the half field of view used to place the mirror view")
local cvOcclude = CreateClientConVar("q3map_mirrorocclude", "1", true, false, "Skip the mirror view while walls hide the whole mirror (occlusion query)")

local STRIDE = Q3MAP.VERT_STRIDE
local SPLIT_PLANE, SPLIT_PATCH = 6, 2 -- (screen space texture coordinates are not perspective correct: small pieces)
local MAX_DIST = 6000

local function perpendicular(src)
	-- PerpendicularVector (q_math.c)
	local pos, minelem = 1, 1
	local c = { src.x, src.y, src.z }
	for i = 1, 3 do
		if math.abs(c[i]) < minelem then pos, minelem = i, math.abs(c[i]) end
	end
	local t = Vector(0, 0, 0)
	if pos == 1 then t.x = 1 elseif pos == 2 then t.y = 1 else t.z = 1 end
	local d = t:Dot(src)
	local out = t - src * d
	out:Normalize()
	return out
end

-- RotatePointAroundVector (q_math.c) turns clockwise by `degrees` about dir
local function rotateAround(p, dir, degrees)
	local th = -math.rad(degrees)
	local c, s = math.cos(th), math.sin(th)
	return p * c + dir:Cross(p) * s + dir * (dir:Dot(p) * (1 - c))
end

local function entVec(world, e)
	return Q3MAP.ToWorld(world, Q3MAP.ParseVec(e.origin))
end

-- dir of a misc_portal_camera: towards its target, else its angle (G_SetMovedir)
local function cameraDir(world, cam, byName)
	local look = cam.target and byName[cam.target]
	if look then
		local d = entVec(world, look) - entVec(world, cam)
		d:Normalize()
		return d
	end
	local a = tonumber(cam.angle) or 0
	if a == -1 then return Vector(0, 0, 1) elseif a == -2 then return Vector(0, 0, -1) end
	return Angle(0, a, 0):Forward()
end

-- ---- set up ----
local function addPortal(world, bsp, i, f, def, surfaces, byName)
	local level = 3
	local pos, tris = {}, {}
	if f.type == 1 or f.type == 3 then
		local mv = bsp.meshverts
		for k = f.meshvert, f.meshvert + f.numMeshverts - 3, 3 do
			tris[#tris + 1] = { bsp.verts, (f.vertex + mv[k]) * STRIDE, (f.vertex + mv[k + 1]) * STRIDE, (f.vertex + mv[k + 2]) * STRIDE }
		end
	elseif f.type == 2 then
		local v, w, h = Q3MAP.Tessellate(bsp, f, level)
		if not v then return end
		for row = 0, h - 2 do
			for col = 0, w - 2 do
				local a, b = (row * w + col) * STRIDE, (row * w + col + 1) * STRIDE
				local c, d = ((row + 1) * w + col) * STRIDE, ((row + 1) * w + col + 1) * STRIDE
				tris[#tris + 1] = { v, a, c, b }
				tris[#tris + 1] = { v, b, c, d }
			end
		end
	else
		return
	end
	if #tris == 0 then return end
	-- the plane: the average of the vertex normals and positions (Q3 units)
	local sx, sy, sz, nx, ny, nz, n = 0, 0, 0, 0, 0, 0, 0
	for _, t in ipairs(tris) do
		for q = 2, 4 do
			local v, k = t[1], t[q]
			sx, sy, sz = sx + v[k + 1], sy + v[k + 2], sz + v[k + 3]
			nx, ny, nz = nx + v[k + 8], ny + v[k + 9], nz + v[k + 10]
			n = n + 1
		end
	end
	local normal = Vector(nx, ny, nz)
	if normal:LengthSqr() < 0.01 then return end
	normal:Normalize()
	local cq = Vector(sx / n, sy / n, sz / n)
	local center = Q3MAP.ToWorld(world, cq.x, cq.y, cq.z)
	-- the portal entity: a misc_portal_surface within 64 units of the plane (the nearest of them)
	local ent, best = nil, math.huge
	for _, e in ipairs(surfaces) do
		local eo = Vector(Q3MAP.ParseVec(e.origin))
		if math.abs(normal:Dot(eo - cq)) <= 64 then
			local d = (eo - cq):LengthSqr()
			if d < best then ent, best = e, d end
		end
	end
	if not ent then return end
	local p = { face = i, shader = def.name, normal = normal, center = center, d = normal:Dot(center), ent = ent, mirror = true }
	-- (the surface drawn a little behind its plane: the shader's own stages go over it at the plane)
	local back = normal * 0.4
	local pts = {}
	local function sub(a, b, c, nsub)
		for r = 0, nsub - 1 do
			for s = 0, nsub - 1 - r do
				-- barycentric grid: up and down triangles
				local function P(ri, si)
					local u, v = ri / nsub, si / nsub
					return a * (1 - u - v) + b * u + c * v
				end
				pts[#pts + 1] = { P(r, s), P(r + 1, s), P(r, s + 1) }
				if s < nsub - 1 - r then pts[#pts + 1] = { P(r + 1, s), P(r + 1, s + 1), P(r, s + 1) } end
			end
		end
	end
	local nsub = f.type == 2 and SPLIT_PATCH or SPLIT_PLANE
	local radius = 0
	p.base = {}
	for _, t in ipairs(tris) do
		local v = {}
		for q = 1, 3 do
			local src, k = t[1], t[q + 1]
			v[q] = Q3MAP.ToWorld(world, src[k + 1], src[k + 2], src[k + 3]) - back
			radius = math.max(radius, v[q]:Distance(center))
		end
		p.base[#p.base + 1] = v
		sub(v[1], v[2], v[3], 1)
	end
	p.tris, p.radius = pts, radius + 8
	-- the corners of its bounding box (the test against the screen's edges)
	local mn, mx = Vector(math.huge, math.huge, math.huge), Vector(-math.huge, -math.huge, -math.huge)
	for _, t in ipairs(pts) do
		for q = 1, 3 do
			local v = t[q]
			mn.x, mn.y, mn.z = math.min(mn.x, v.x), math.min(mn.y, v.y), math.min(mn.z, v.z)
			mx.x, mx.y, mx.z = math.max(mx.x, v.x), math.max(mx.y, v.y), math.max(mx.z, v.z)
		end
	end
	p.corners = {}
	for ix = 0, 1 do
		for iy = 0, 1 do
			for iz = 0, 1 do
				p.corners[#p.corners + 1] = Vector(ix == 0 and mn.x or mx.x, iy == 0 and mn.y or mx.y, iz == 0 and mn.z or mx.z)
			end
		end
	end
	local fq = cq + normal * 8
	p.cluster = Q3MAP.PointCluster(bsp, fq.x, fq.y, fq.z)
	-- a camera: the surface looks through the misc_portal_camera its target names
	local cam = ent.target and byName[ent.target]
	if cam then
		p.mirror = false
		local so = entVec(world, ent)
		p.surfOrigin = so - normal * (normal:Dot(so) - p.d)
		p.sa1 = perpendicular(normal)
		p.sa2 = normal:Cross(p.sa1)
		p.camOrigin = entVec(world, cam)
		local dir = cameraDir(world, cam, byName)
		local a1 = -perpendicular(dir) -- (cg_ents.c: the axis the camera entity sends along, negated)
		local a2 = dir:Cross(a1)
		p.camAxis = { -dir, -a1, a2 }
		local roll = tonumber(cam.roll) or 0
		p.skin = math.floor(roll / 360 * 256) / 256 * 360
		local flags = tonumber(cam.spawnflags) or 0
		p.speed = (bit.band(flags, 1) ~= 0 and 25) or (bit.band(flags, 2) ~= 0 and 75) or 0
		p.swing = bit.band(flags, 4) == 0
	else
		p.surfOrigin = normal * p.d
	end
	return p
end

function Q3MAP.SetupMirrors(world)
	world.portals = {}
	local bsp = world.bsp
	local defs = Q3MAP.ShaderDefs or {}
	local surfaces, byName = {}, {}
	for _, e in ipairs(bsp.entities) do
		if e.classname == "misc_portal_surface" then surfaces[#surfaces + 1] = e end
		if e.targetname then byName[e.targetname] = byName[e.targetname] or e end
	end
	if #surfaces == 0 then return end
	local m0 = bsp.models[0]
	for i = m0.face, m0.face + m0.numFaces - 1 do
		local f = bsp.faces[i]
		local sh = f and bsp.shaders[f.shader]
		local def = sh and defs[sh.name]
		if def and def.portal then
			local p = addPortal(world, bsp, i, f, def, surfaces, byName)
			if p then world.portals[#world.portals + 1] = p end
		end
	end
end

-- ---- the second view ----
local rt, rtMat, rtKey
local function target()
	local scale = math.Clamp(cvRes:GetFloat(), 0.15, 1)
	local w = math.Clamp(math.floor(ScrW() * scale / 8) * 8, 64, 4096)
	local h = math.Clamp(math.floor(ScrH() * scale / 8) * 8, 64, 4096)
	local key = w .. "x" .. h
	if key ~= rtKey then
		rtKey = key
		rt = GetRenderTarget("q3map_mirror_" .. key, w, h)
		rtMat = CreateMaterial("q3map_mirror_mat2_" .. key, "UnlitGeneric", { ["$basetexture"] = rt:GetName(), ["$nocull"] = 1, ["$vertexcolor"] = 0, ["$ignorez"] = 1 })
	end
	return rt, rtMat, w, h
end

-- the camera of a portal: the eye, its axes mapped through the portal (R_MirrorPoint / R_MirrorVector)
local function portalCamera(p)
	if p.mirror then return nil end
	local ax = { p.camAxis[1], p.camAxis[2], p.camAxis[3] }
	local d
	if p.swing then
		if p.speed ~= 0 then d = CurTime() * p.speed
		else d = p.skin + math.sin(CurTime() * 3) * 4 end
	elseif p.skin ~= 0 then
		d = p.skin
	end
	if d and d ~= 0 then
		local a1 = rotateAround(ax[2], ax[1], d)
		ax = { ax[1], a1, ax[1]:Cross(a1) }
	end
	return ax
end

local function mapPoint(p, ax, pt)
	local l = pt - p.surfOrigin
	return p.camOrigin + ax[1] * l:Dot(p.normal) + ax[2] * l:Dot(p.sa1) + ax[3] * l:Dot(p.sa2)
end
local function mapVector(p, ax, v)
	return ax[1] * v:Dot(p.normal) + ax[2] * v:Dot(p.sa1) + ax[3] * v:Dot(p.sa2)
end

-- what the view of this frame needs from the portal
local function view(p, eye, ang)
	if p.mirror then
		local n = p.normal
		local eyeS = eye - n * (2 * (eye:Dot(n) - p.d))
		local f, u = ang:Forward(), ang:Up()
		local fS = f - n * (2 * f:Dot(n))
		local uS = u - n * (2 * u:Dot(n))
		-- (the mirrored axes are left handed: the angles come from forward and up, the image is the mirror image
		-- turned over, which is how it is looked up below)
		return eyeS, fS:AngleEx(uS), n, p.d + 0.5
	end
	local ax = portalCamera(p)
	local f, u = ang:Forward(), ang:Up()
	local eyeS = mapPoint(p, ax, eye)
	local fS, uS = mapVector(p, ax, f), mapVector(p, ax, u)
	local cn = -ax[1]
	return eyeS, fS:AngleEx(uS), cn, cn:Dot(p.camOrigin) + 1
end

-- the portal's bounding box against the edges of the screen (as Source tests reflective glass against the view
-- frustum before rendering its reflection): false when all its corners lie beyond one edge
local function onScreen(p, eye, ang, fov)
	local f, r, u = ang:Forward(), ang:Right(), ang:Up()
	local tanH = math.tan(math.rad(math.min(fov, 170)) * 0.5)
	local tanV = tanH * ScrH() / math.max(ScrW(), 1)
	local behind, left, right, below, above = true, true, true, true, true
	for _, c in ipairs(p.corners) do
		local d = c - eye
		local z, x, y = d:Dot(f), d:Dot(r), d:Dot(u)
		if z > 0 then behind = false end
		if x > -z * tanH then left = false end
		if x < z * tanH then right = false end
		if y > -z * tanV then below = false end
		if y < z * tanV then above = false end
	end
	return not (behind or left or right or below or above)
end

-- occlusion queries of the main view (util.PixelVisible, one frame late): whether any of the portal shows
-- behind walls and pillars in a room that can see it. Portals not queried yet count as visible.
local function occluded(p, eye)
	-- (the query is a sphere of the portal's radius: with the eye inside or near it the answer says nothing, and a
	-- portal close by is never worth skipping)
	if eye and eye:Distance(p.center) < p.radius * 3 + 600 then return false end
	return (p.pvZero or 0) >= 8 and RealTime() - (p.pvTime or 0) < 0.25
end

local function pick(world, eye, ang, fov)
	local bsp = world.bsp
	local ex, ey, ez = Q3MAP.ToQ3(world, eye)
	local cluster = Q3MAP.PointCluster(bsp, ex, ey, ez)
	local fwd = ang:Forward()
	local half = math.rad(math.min(fov, 170)) * 0.5
	local aspect = ScrW() / math.max(ScrH(), 1)
	half = math.atan(math.tan(half) * math.sqrt(1 + 1 / (aspect * aspect))) * math.max(1, cvFov:GetFloat())
	local sinH, cosH = math.sin(half), math.cos(half)
	local best, bestD
	for _, p in ipairs(world.portals) do
		local to = p.center - eye
		local dist = to:Length()
		p.near = false
		if dist < MAX_DIST and to:Dot(p.normal) < 0 then
			local along = to:Dot(fwd)
			local ok = along > -p.radius
			if ok then
				local side = math.sqrt(math.max(dist * dist - along * along, 0))
				if side * cosH - along * sinH > p.radius then ok = false end
			end
			if ok and cluster >= 0 and p.cluster >= 0 and not Q3MAP.ClusterVisible(bsp, cluster, p.cluster) then ok = false end
			if ok and p.corners and not onScreen(p, eye, ang, fov) then ok = false end
			p.near = ok
			if ok and cvOcclude:GetBool() and occluded(p, eye) then ok = false end
			if ok and (not bestD or dist < bestD) then best, bestD = p, dist end
		end
	end
	return best
end

Q3MAP.MirrorStats = { passes = 0, frames = 0 }
local disabled = false
hook.Add("RenderScene", "q3map_mirror", function(origin, angles, fov)
	Q3MAP.ActivePortal = nil
	if Q3MAP.MirrorPass or disabled then return end
	local world = Q3MAP.World
	if world and world.portals and #Q3MAP.PortalAlpha > 0 then
		-- the fog stages of portal surfaces: alpha by the distance to the nearest of them (Quake III: per vertex)
		local near = math.huge
		for _, p in ipairs(world.portals) do near = math.min(near, math.max(origin:Distance(p.center) - p.radius * 0.5, 0)) end
		local S = world.scale
		for _, pa in ipairs(Q3MAP.PortalAlpha) do pa.def.alphaGen[2] = math.Clamp(near / S / pa.range, 0, 1) end
	end
	if not (world and world.ready and world.portals and #world.portals > 0 and cvMirror:GetBool()) then return end
	if GetConVar("q3map_draw") and not GetConVar("q3map_draw"):GetBool() then return end
	local p = pick(world, origin, angles, fov)
	if not p then return end
	local t0 = SysTime()
	local rtex, _, w, h = target()
	local eyeS, angS, cn, cd = view(p, origin, angles)
	Q3MAP.MirrorPass = { portal = p, eye = eyeS, ang = angS }
	render.PushRenderTarget(rtex)
	render.Clear(0, 0, 0, 255, true, true)
	local oldClip = render.EnableClipping(true)
	render.PushCustomClipPlane(cn, cd)
	local ok, err = pcall(render.RenderView, {
		origin = eyeS, angles = angS, x = 0, y = 0, w = w, h = h, fov = fov, aspectratio = ScrW() / math.max(ScrH(), 1),
		drawviewmodel = false, drawhud = false, drawmonitors = false, dopostprocess = false,
	})
	render.PopCustomClipPlane()
	render.EnableClipping(oldClip)
	render.PopRenderTarget()
	Q3MAP.MirrorPass = nil
	if not ok then
		disabled = true
		ErrorNoHalt("[Q3 Maps] mirror view: " .. tostring(err) .. "\n")
		return
	end
	-- what the surface needs to look the second view up
	p.uvOrigin, p.uvAng = (p.mirror and eyeS or origin), (p.mirror and angS or angles)
	p.uvFov, p.uvW, p.uvH = fov, w, h
	Q3MAP.ActivePortal = p
	Q3MAP.MirrorStats.passes = Q3MAP.MirrorStats.passes + 1
	Q3MAP.MirrorStats.passMs = (SysTime() - t0) * 1000
	Q3MAP.LastPortal, Q3MAP.LastPortalTime = p, RealTime()
end)

-- the local player is in the mirror too
hook.Add("ShouldDrawLocalPlayer", "q3map_mirror", function()
	if Q3MAP.MirrorPass then return true end
end)

-- ---- drawing the second view on the surface ----
-- The surface is written into the stencil buffer (depth tested, no colour: walls and bots in front hide it as
-- usual), then the view's render target is drawn over the whole screen where the stencil is set. The target was
-- rendered with the main view's field of view, so screen pixel (x, y) shows its pixel (x, y) (a mirror: the mirrored
-- eye's view is the main view flipped left to right). No texture coordinates are interpolated across the surface:
-- exact in perspective and as sharp as the target.
local function surfaceMesh(p)
	if p.imesh then return p.imesh end
	local n = #p.base
	p.imesh = Mesh()
	mesh.Begin(p.imesh, MATERIAL_TRIANGLES, n)
	for t = 1, n do
		local tri = p.base[t]
		for q = 1, 3 do
			mesh.Position(tri[q])
			mesh.TexCoord(0, 0, 0)
			mesh.Color(255, 255, 255, 255)
			mesh.AdvanceVertex()
		end
	end
	mesh.End()
	return p.imesh
end

local function drawPortal(p)
	local _, mat = target()
	local sw, sh = ScrW(), ScrH()
	render.SetStencilEnable(true)
	render.SetStencilWriteMask(255)
	render.SetStencilTestMask(255)
	render.SetStencilReferenceValue(77)
	render.SetStencilCompareFunction(STENCILCOMPARISONFUNCTION_ALWAYS)
	render.SetStencilPassOperation(STENCILOPERATION_REPLACE)
	render.SetStencilFailOperation(STENCILOPERATION_KEEP)
	render.SetStencilZFailOperation(STENCILOPERATION_KEEP)
	render.OverrideColorWriteEnable(true, false)
	render.OverrideDepthEnable(true, false)
	render.SetMaterial(mat)
	surfaceMesh(p):Draw()
	render.OverrideDepthEnable(false, false)
	render.OverrideColorWriteEnable(false, false)
	render.SetStencilCompareFunction(STENCILCOMPARISONFUNCTION_EQUAL)
	render.SetStencilPassOperation(STENCILOPERATION_KEEP)
	cam.Start2D()
	surface.SetDrawColor(255, 255, 255, 255)
	surface.SetMaterial(mat)
	if p.mirror then surface.DrawTexturedRectUV(0, 0, sw, sh, 1, 0, 0, 1) else surface.DrawTexturedRectUV(0, 0, sw, sh, 0, 0, 1, 1) end
	cam.End2D()
	-- depth where the surface shows: pickups drawn after this (translucent spheres) no longer show through the floor
	render.OverrideColorWriteEnable(true, false)
	render.OverrideDepthEnable(true, true)
	render.SetMaterial(mat)
	surfaceMesh(p):Draw()
	render.OverrideDepthEnable(false, false)
	render.OverrideColorWriteEnable(false, false)
	render.SetStencilEnable(false)
	render.ClearStencil()
end

hook.Add("PreDrawTranslucentRenderables", "q3map_mirror_draw", function(_, sky, sky3d)
	if sky or sky3d or Q3MAP.MirrorPass then return end
	local p = Q3MAP.ActivePortal
	-- (a frame without a view of its own, e.g. the occlusion query said hidden: the last good image of the portal
	-- in sight stays, rather than an empty surface)
	if not p then
		local last = Q3MAP.LastPortal
		if last and last.near and RealTime() - (Q3MAP.LastPortalTime or 0) < 1 and cvMirror:GetBool() then p = last end
	end
	if p then
		local t0 = SysTime()
		drawPortal(p)
		Q3MAP.MirrorStats.frames = Q3MAP.MirrorStats.frames + 1
		Q3MAP.MirrorStats.drawMs = (SysTime() - t0) * 1000
	end
end)

-- the occlusion queries, after the main view's opaque and translucent geometry: a quad the size of the portal just
-- in front of it, for every portal that is on screen in a room that can see it
hook.Add("PostDrawTranslucentRenderables", "q3map_mirror_query", function(_, sky, sky3d)
	if sky or sky3d or Q3MAP.MirrorPass or not cvOcclude:GetBool() then return end
	local world = Q3MAP.World
	if not (world and world.portals) then return end
	for _, p in ipairs(world.portals) do
		if p.near then
			p.pvHandle = p.pvHandle or util.GetPixelVisibleHandle()
			p.pv = util.PixelVisible(p.center + p.normal * 4, p.radius, p.pvHandle)
			-- (hidden only after several queries in a row said so: one empty query is not a wall)
			p.pvZero = p.pv <= 0 and (p.pvZero or 0) + 1 or 0
			p.pvTime = RealTime()
		end
	end
end)

-- visibility inside the second view: the map as seen from the portal's side, no view cone
function Q3MAP.MirrorVisibility(world, mp)
	local all = world.cullable
	if not all then return end
	local p = mp.portal
	local cluster = p.cluster
	if not p.mirror then
		local ex, ey, ez = Q3MAP.ToQ3(world, mp.eye)
		cluster = Q3MAP.PointCluster(world.bsp, ex, ey, ez)
	end
	p.hiddenFor = p.hiddenFor or {}
	local set = p.hiddenFor[cluster]
	if not set then
		set = {}
		p.hiddenFor[cluster] = set
		for i = 1, #all do
			local b = all[i]
			local seen = cluster < 0 or #b.clusters == 0
			if not seen then
				local list = b.clusters
				for k = 1, #list do
					if Q3MAP.ClusterVisible(world.bsp, cluster, list[k]) then seen = true break end
				end
			end
			set[i] = not seen
		end
	end
	for i = 1, #all do all[i].hidden = set[i] end
	world.visFrame = nil -- (the real view works its own out again)
end
