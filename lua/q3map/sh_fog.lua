-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III Mount (shared): fog volumes, the maths of Quake III's fog pass.
--   R_LoadFogs (tr_bsp.c):  a fog is a brush (axial: its bounds are the first six sides' planes) with a fog shader
--     (fogparms ( r g b ) depthForOpaque); its visibleSide plane is the fog's surface
--   RB_CalcFogTexCoords (tr_shade_calc.c) + R_FogFactor (tr_image.c): a vertex of a surface in the fog gets
--     L = (its depth along the view axis) x (the part of the eye -> vertex segment that lies in the fog)
--     alpha = fogTable(L / depthForOpaque), fogTable(x) = sqrt(x) in 256 steps, blended over the surface in the fog colour
-- Pure Lua (offline tests run it under stock Lua 5.3).

Q3MAP = Q3MAP or {}

local sqrt, floor = math.sqrt, math.floor

-- Fills bsp.effects[i] (read by sh_bsp.lua) with what the maths below needs, from the brush and the shader scripts.
-- defs: shader name -> parsed script (cl_shaders.lua, with .fogColor / .fogDepth). Returns the number of usable fogs.
function Q3MAP.FogSetup(bsp, defs)
	local count = 0
	local fx = bsp.effects
	if not fx then return 0 end
	local planes = bsp.planes
	local i = 0
	while fx[i] do
		local e = fx[i]
		e.valid = false
		local def = defs and defs[e.name]
		local b = bsp.brushes[e.brush]
		if def and def.fogColor and b and b.numSides >= 6 then
			local s = b.side
			local function plane(k)
				local p = bsp.sidePlane[s + k] * 4
				return planes[p + 1], planes[p + 2], planes[p + 3], planes[p + 4]
			end
			-- (R_LoadFogs: the sides are -x +x -y +y -z +z)
			local _, _, _, d0 = plane(0)
			local _, _, _, d1 = plane(1)
			local _, _, _, d2 = plane(2)
			local _, _, _, d3 = plane(3)
			local _, _, _, d4 = plane(4)
			local _, _, _, d5 = plane(5)
			e.minx, e.miny, e.minz = -d0, -d2, -d4
			e.maxx, e.maxy, e.maxz = d1, d3, d5
			e.r, e.g, e.b = def.fogColor[1], def.fogColor[2], def.fogColor[3]
			e.depth = def.fogDepth and def.fogDepth >= 1 and def.fogDepth or 1
			if e.visibleSide >= 0 and e.visibleSide < b.numSides then
				e.hasSurface = true
				e.nx, e.ny, e.nz, e.pd = plane(e.visibleSide)
			else
				e.hasSurface = false
			end
			e.valid = true
			count = count + 1
		end
		i = i + 1
	end
	return count
end

-- Where the eye is for one fog: eyeT is its signed depth in the fog (positive: on the fog side of the surface plane).
-- A fog without a surface always has the eye inside (Quake III sets eyeT = 1).
function Q3MAP.FogEyeDepth(fog, ex, ey, ez)
	if not fog.hasSurface then return 1 end
	return fog.pd - (fog.nx * ex + fog.ny * ey + fog.nz * ez)
end

-- The step (0 - 255) of Quake III's fog table for a vertex: the alpha of the fog colour over it is sqrt(step / 255).
-- eyeT: Q3MAP.FogEyeDepth; depthV: the vertex's depth along the view axis ((v - eye) . forward); vx, vy, vz: the vertex.
function Q3MAP.FogStep(fog, eyeT, depthV, vx, vy, vz)
	if depthV <= 0 then return 0 end
	local f = 1
	if fog.hasSurface then
		local t = fog.pd - (fog.nx * vx + fog.ny * vy + fog.nz * vz)
		if eyeT < 0 then
			-- the eye is outside: only the part of the way behind the fog's surface counts; a vertex less than 1 unit
			-- inside is not fogged
			if t < 1 then return 0 end
			f = t / (t - eyeT)
		else
			if t < 0 then return 0 end
		end
	end
	local x = depthV * f / fog.depth
	if x > 1 then x = 1 end
	-- the fog table has 256 steps: (int)(s * 255)
	return floor(x * 255)
end

-- Alpha (0 - 1) of the fog colour over a vertex (same arguments as Q3MAP.FogStep)
function Q3MAP.FogAlpha(fog, eyeT, depthV, vx, vy, vz)
	return sqrt(Q3MAP.FogStep(fog, eyeT, depthV, vx, vy, vz) / 255)
end

-- The fog texture coordinates of a vertex, as RB_CalcFogTexCoords makes them (same arguments as Q3MAP.FogStep):
-- s = depth along the view / (8 x fog depth) + 1/512; t = 1/32 outside the fog, 31/32 inside it with the eye inside,
-- and with the eye outside 1/32 + 30/32 x the part of the way that lies in the fog. Interpolated over a triangle and
-- looked up per pixel in the fog image (Q3MAP.FogFactor), as Quake III does: no subdivision needed.
function Q3MAP.FogTexCoord(fog, eyeT, depthV, vx, vy, vz)
	local s = depthV / (8 * fog.depth) + 1 / 512
	local t = 31 / 32
	if fog.hasSurface then
		local tv = fog.pd - (fog.nx * vx + fog.ny * vy + fog.nz * vz)
		if eyeT < 0 then
			if tv < 1 then t = 1 / 32 else t = 1 / 32 + 30 / 32 * tv / (tv - eyeT) end
		elseif tv < 0 then
			t = 1 / 32
		end
	end
	return s, t
end

-- R_FogFactor: the alpha of the fog image at (s, t); the image is 256 x 32 texels, texel (x, y) holds the factor at
-- ((x + 0.5) / 256, (y + 0.5) / 32), filtered and clamped to its edges
function Q3MAP.FogFactor(s, t)
	s = s - 1 / 512
	if s < 0 or t < 1 / 32 then return 0 end
	if t < 31 / 32 then s = s * (t - 1 / 32) / (30 / 32) end
	s = s * 8
	if s > 1 then s = 1 end
	return sqrt(floor(s * 255) / 255)
end

-- Quake III blends the fog over a surface in the display's gamma space: c = (1 - a) d + a F. Garry's Mod blends in linear
-- space (sRGB frame buffer), where no single alpha gives that for every d (alpha = a: up to 60 / 255 too foggy on dark
-- walls; a^2.2: too weak on bright sand). Two passes do better: the frame buffer times M, then plus A (linear, per
-- channel), with M and A chosen so the result is exact for a dark (gamma 0.1) and a bright (gamma 0.7) surface: on the
-- stock fog colours the error is 3 - 4 / 255 on average, at most 14 for surfaces up to 220.
-- a: Quake III's fog alpha; fr, fg, fb: the fog colour (0 - 1). Returns mr, mg, mb, ar, ag, ab (linear, 0 - 1).
local function srgbDecode(g)
	if g <= 0.04045 then return g / 12.92 end
	return ((g + 0.055) / 1.055) ^ 2.4
end
Q3MAP.SRGBDecode = srgbDecode
function Q3MAP.SRGBEncode(l)
	if l <= 0.0031308 then return l * 12.92 end
	return 1.055 * l ^ (1 / 2.4) - 0.055
end
local G1, G2 = 0.1, 0.7
local X1, X2 = srgbDecode(G1), srgbDecode(G2)
local function channel(a, f)
	local t1, t2 = srgbDecode((1 - a) * G1 + a * f), srgbDecode((1 - a) * G2 + a * f)
	local slope = (t2 - t1) / (X2 - X1)
	if slope > 1 then slope = 1 end
	if slope < 0 then slope = 0 end
	local add = t1 - slope * X1
	if add < 0 then add = 0 end
	return slope, add
end
function Q3MAP.FogBlend(a, fr, fg, fb)
	local mr, ar = channel(a, fr)
	local mg, ag = channel(a, fg)
	local mb, ab = channel(a, fb)
	return mr, mg, mb, ar, ag, ab
end
