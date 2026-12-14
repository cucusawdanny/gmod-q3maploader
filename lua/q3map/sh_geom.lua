-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III Mount: geometry helpers in Quake III space.
--  * BrushHull: the corner points of a convex brush (for a physics convex)
--  * Tessellate: biquadratic Bezier patches -> vertex grid + triangles (rendering and collision)

Q3MAP = Q3MAP or {}

local abs = math.abs
local STRIDE = 14

-- corner points of brush b as a flat array { x, y, z, x, y, z, ... }; nil when the brush is degenerate
function Q3MAP.BrushHull(bsp, b)
	local planes, sidePlane = bsp.planes, bsp.sidePlane
	local n = b.numSides
	if n < 4 then return nil end
	local px, py, pz, pd = {}, {}, {}, {}
	for i = 1, n do
		local k = sidePlane[b.side + i - 1] * 4
		px[i], py[i], pz[i], pd[i] = planes[k + 1], planes[k + 2], planes[k + 3], planes[k + 4]
	end
	local pts, np = {}, 0
	for i = 1, n - 2 do
		local ax, ay, az, ad = px[i], py[i], pz[i], pd[i]
		for j = i + 1, n - 1 do
			local bx, by, bz, bd = px[j], py[j], pz[j], pd[j]
			-- a x b
			local abx, aby, abz = ay * bz - az * by, az * bx - ax * bz, ax * by - ay * bx
			if abx * abx + aby * aby + abz * abz > 1e-6 then
				for k = j + 1, n do
					local cx, cy, cz, cd = px[k], py[k], pz[k], pd[k]
					local det = abx * cx + aby * cy + abz * cz
					if abs(det) > 1e-4 then
						-- p = (d_a (b x c) + d_b (c x a) + d_c (a x b)) / det
						local bcx, bcy, bcz = by * cz - bz * cy, bz * cx - bx * cz, bx * cy - by * cx
						local cax, cay, caz = cy * az - cz * ay, cz * ax - cx * az, cx * ay - cy * ax
						local x = (ad * bcx + bd * cax + cd * abx) / det
						local y = (ad * bcy + bd * cay + cd * aby) / det
						local z = (ad * bcz + bd * caz + cd * abz) / det
						local inside = true
						for m = 1, n do
							if px[m] * x + py[m] * y + pz[m] * z - pd[m] > 0.05 then
								inside = false
								break
							end
						end
						if inside then
							local dup = false
							for q = 1, np * 3, 3 do
								if abs(pts[q] - x) < 0.05 and abs(pts[q + 1] - y) < 0.05 and abs(pts[q + 2] - z) < 0.05 then
									dup = true
									break
								end
							end
							if not dup then
								local q = np * 3
								pts[q + 1], pts[q + 2], pts[q + 3] = x, y, z
								np = np + 1
							end
						end
					end
				end
			end
		end
	end
	if np < 4 then return nil end
	return pts, np
end

-- point inside brush (Quake III space)
function Q3MAP.PointInBrush(bsp, b, x, y, z, expand)
	local planes, sidePlane = bsp.planes, bsp.sidePlane
	expand = expand or 0
	for i = 0, b.numSides - 1 do
		local k = sidePlane[b.side + i] * 4
		if planes[k + 1] * x + planes[k + 2] * y + planes[k + 3] * z - planes[k + 4] > expand then return false end
	end
	return b.numSides > 0
end

-- box (centre, half sizes; Quake III space) against a brush: true when they overlap
function Q3MAP.BoxInBrush(bsp, b, cx, cy, cz, hx, hy, hz)
	if b.numSides == 0 then return false end
	local planes, sidePlane = bsp.planes, bsp.sidePlane
	local abs = math.abs
	for i = 0, b.numSides - 1 do
		local k = sidePlane[b.side + i] * 4
		local nx, ny, nz = planes[k + 1], planes[k + 2], planes[k + 3]
		if nx * cx + ny * cy + nz * cz - planes[k + 4] - (abs(nx) * hx + abs(ny) * hy + abs(nz) * hz) >= 0 then return false end
	end
	return true
end

-- A spawn point's player stands with his feet at feetZ: how far he must be lifted to be clear of the map's solid
-- and player-clip brushes (0: he fits). Quake III lifts a spawning player 9 units and its player is lower than
-- Garry's Mod's, so some spawn points sit a few units inside the floor for the box used here.
-- half / height: the standing box in Quake III units.
function Q3MAP.SpawnLift(bsp, x, y, feetZ, half, height)
	local solid = bsp.solidBrushes
	if not solid then
		solid = {}
		local world = bsp.models[0]
		for i = world.brush, world.brush + world.numBrushes - 1 do
			local b = bsp.brushes[i]
			local sh = bsp.shaders[b.shader]
			local c = sh and sh.contents or 0
			if c % 2 == 1 or math.floor(c / 65536) % 2 == 1 then solid[#solid + 1] = b end
		end
		bsp.solidBrushes = solid
	end
	local hx, hz = half - 0.25, height / 2 - 0.25
	-- only the brushes near the spot
	local near = {}
	for i = 1, #solid do
		if Q3MAP.BoxInBrush(bsp, solid[i], x, y, feetZ + height / 2 + 32, hx, hx, hz + 32) then near[#near + 1] = solid[i] end
	end
	for lift = 0, 64 do
		local hit = false
		for i = 1, #near do
			if Q3MAP.BoxInBrush(bsp, near[i], x, y, feetZ + lift + height / 2, hx, hx, hz) then hit = true break end
		end
		if not hit then return lift > 0 and lift + 0.5 or 0 end
	end
	return 0
end

-- Tessellate a patch face. level = segments per 3x3 control block.
-- Returns verts (flat, STRIDE per vertex, 0-based vertex ids), width, height (vertices per row / column)
function Q3MAP.Tessellate(bsp, face, level)
	local src = bsp.verts
	local cw, ch = face.patchW, face.patchH
	if cw < 3 or ch < 3 then return nil end
	local bw, bh = (cw - 1) / 2, (ch - 1) / 2  -- 3x3 blocks
	local w, h = bw * level + 1, bh * level + 1
	local out = {}
	local c = {}
	for row = 0, h - 1 do
		local by = math.min(math.floor(row / level), bh - 1)
		local t = (row - by * level) / level
		local t0, t1, t2 = (1 - t) * (1 - t), 2 * t * (1 - t), t * t
		for col = 0, w - 1 do
			local bx = math.min(math.floor(col / level), bw - 1)
			local s = (col - bx * level) / level
			local s0, s1, s2 = (1 - s) * (1 - s), 2 * s * (1 - s), s * s
			local o = (row * w + col) * STRIDE
			for a = 1, STRIDE do c[a] = 0 end
			for j = 0, 2 do
				local wj = (j == 0 and t0) or (j == 1 and t1) or t2
				for i = 0, 2 do
					local wt = wj * ((i == 0 and s0) or (i == 1 and s1) or s2)
					if wt ~= 0 then
						local k = (face.vertex + (by * 2 + j) * cw + (bx * 2 + i)) * STRIDE
						for a = 1, STRIDE do c[a] = c[a] + src[k + a] * wt end
					end
				end
			end
			for a = 1, STRIDE do out[o + a] = c[a] end
		end
	end
	return out, w, h
end
