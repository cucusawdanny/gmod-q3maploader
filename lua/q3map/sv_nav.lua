-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III Mount (server): a navigation mesh for the loaded map, so NextBots (the Quake III NPCs bots) can
-- path on it. The host map's nav generator does not see our collision entities, so the areas are derived from
-- the Quake III brushes directly: sample the floor on a grid, merge flat runs into rectangles, connect
-- neighbours that are a step apart (both ways) or a survivable drop apart (one way).

Q3MAP.NavAreas = Q3MAP.NavAreas or {}

local cvNav = CreateConVar("q3map_nav", "1", FCVAR_ARCHIVE, "Generate nav areas for loaded Quake III maps (for bots)")

local GRID = 24          -- sample spacing (Quake III units)
local STEP = 18          -- STEPSIZE
local MAX_DROP = 250     -- deepest one-way drop
local MIN_NZ = 0.7       -- MIN_WALK_NORMAL
local HEAD = 56          -- standing height above the floor
local HALF = 14          -- body half width for the clearance test
local BUCKET = 128
local MAX_SPAN = 8       -- cells per merged area side
local floor, abs = math.floor, math.abs

local function gather(world)
	local bsp = world.bsp
	local planes, sidePlane = bsp.planes, bsp.sidePlane
	local brushes, tris = {}, {}
	local function addModel(mi, all)
		local model = bsp.models[mi]
		for i = model.brush, model.brush + model.numBrushes - 1 do
			local b = bsp.brushes[i]
			local sh = bsp.shaders[b.shader]
			if sh and (all or bit.band(sh.contents, Q3MAP.CONTENTS_SOLID) ~= 0 or bit.band(sh.contents, Q3MAP.CONTENTS_PLAYERCLIP) ~= 0) then
				local pts, n = Q3MAP.BrushHull(bsp, b)
				if pts then
					local e = { n = b.numSides, px = {}, py = {}, pz = {}, pd = {},
						mnx = math.huge, mny = math.huge, mnz = math.huge, mxx = -math.huge, mxy = -math.huge, mxz = -math.huge }
					for s = 1, b.numSides do
						local k = sidePlane[b.side + s - 1] * 4
						e.px[s], e.py[s], e.pz[s], e.pd[s] = planes[k + 1], planes[k + 2], planes[k + 3], planes[k + 4]
					end
					for q = 1, n * 3, 3 do
						local x, y, z = pts[q], pts[q + 1], pts[q + 2]
						if x < e.mnx then e.mnx = x end
						if y < e.mny then e.mny = y end
						if z < e.mnz then e.mnz = z end
						if x > e.mxx then e.mxx = x end
						if y > e.mxy then e.mxy = y end
						if z > e.mxz then e.mxz = z end
					end
					brushes[#brushes + 1] = e
				end
			end
		end
		-- curved floors: triangles of the tessellated patches
		local STRIDE = Q3MAP.VERT_STRIDE
		for i = model.face, model.face + model.numFaces - 1 do
			local f = bsp.faces[i]
			local sh = f and bsp.shaders[f.shader]
			if f and f.type == 2 and sh and bit.band(sh.contents, Q3MAP.CONTENTS_SOLID) ~= 0 then
				local v, w, h = Q3MAP.Tessellate(bsp, f, Q3MAP.PATCH_COLLIDE_LEVEL)
				if v then
					for row = 0, h - 2 do
						for col = 0, w - 2 do
							local a, b2 = (row * w + col) * STRIDE, (row * w + col + 1) * STRIDE
							local c, d = ((row + 1) * w + col) * STRIDE, ((row + 1) * w + col + 1) * STRIDE
							tris[#tris + 1] = { v[a + 1], v[a + 2], v[a + 3], v[c + 1], v[c + 2], v[c + 3], v[b2 + 1], v[b2 + 2], v[b2 + 3] }
							tris[#tris + 1] = { v[b2 + 1], v[b2 + 2], v[b2 + 3], v[c + 1], v[c + 2], v[c + 3], v[d + 1], v[d + 2], v[d + 3] }
						end
					end
				end
			end
		end
		Q3MAP.Breath()
	end
	addModel(0, false)
	for _, mi in ipairs(Q3MAP.StaticModels(bsp)) do addModel(mi, true) end
	return brushes, tris
end

local function bucketize(brushes, tris)
	local bb, tb = {}, {}
	local function put(tbl, x0, y0, x1, y1, item)
		for bx = floor(x0 / BUCKET), floor(x1 / BUCKET) do
			for by = floor(y0 / BUCKET), floor(y1 / BUCKET) do
				local key = bx * 4096 + by
				local l = tbl[key]
				if not l then
					l = {}
					tbl[key] = l
				end
				l[#l + 1] = item
			end
		end
	end
	for _, b in ipairs(brushes) do put(bb, b.mnx - HALF, b.mny - HALF, b.mxx + HALF, b.mxy + HALF, b) end
	for _, t in ipairs(tris) do
		put(tb, math.min(t[1], t[4], t[7]), math.min(t[2], t[5], t[8]), math.max(t[1], t[4], t[7]), math.max(t[2], t[5], t[8]), t)
	end
	return bb, tb
end

local function inBrush(b, x, y, z, eps)
	if x < b.mnx - 1 or x > b.mxx + 1 or y < b.mny - 1 or y > b.mxy + 1 or z < b.mnz - 1 or z > b.mxz + 1 then return false end
	local px, py, pz, pd = b.px, b.py, b.pz, b.pd
	for s = 1, b.n do
		if px[s] * x + py[s] * y + pz[s] * z - pd[s] > eps then return false end
	end
	return true
end

local function solidAt(list, x, y, z)
	if not list then return false end
	for i = 1, #list do
		if inBrush(list[i], x, y, z, -0.5) then return true end
	end
	return false
end

-- floor heights under (x, y), highest first
local function floorsAt(bb, tb, x, y)
	local key = floor(x / BUCKET) * 4096 + floor(y / BUCKET)
	local list, out = bb[key], {}
	if list then
		for i = 1, #list do
			local b = list[i]
			if x >= b.mnx and x <= b.mxx and y >= b.mny and y <= b.mxy then
				for s = 1, b.n do
					local nz = b.pz[s]
					if nz >= MIN_NZ then
						local z = (b.pd[s] - b.px[s] * x - b.py[s] * y) / nz
						if inBrush(b, x, y, z - 0.25, 0.3) then out[#out + 1] = z end
					end
				end
			end
		end
	end
	local tl = tb[key]
	if tl then
		for i = 1, #tl do
			local t = tl[i]
			local ax, ay, az, bx, by, bz, cx, cy, cz = t[1], t[2], t[3], t[4], t[5], t[6], t[7], t[8], t[9]
			local den = (by - cy) * (ax - cx) + (cx - bx) * (ay - cy)
			if abs(den) > 1e-6 then
				local u = ((by - cy) * (x - cx) + (cx - bx) * (y - cy)) / den
				local v = ((cy - ay) * (x - cx) + (ax - cx) * (y - cy)) / den
				local w = 1 - u - v
				if u >= -0.01 and v >= -0.01 and w >= -0.01 then
					-- slope check from the triangle normal
					local ux, uy, uz, vx, vy, vz = bx - ax, by - ay, bz - az, cx - ax, cy - ay, cz - az
					local nx, ny, nz = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
					local len = math.sqrt(nx * nx + ny * ny + nz * nz)
					if len > 0 and abs(nz) / len >= MIN_NZ then out[#out + 1] = u * az + v * bz + w * cz + 1 end
				end
			end
		end
	end
	if #out == 0 then return out end
	-- standing room: nothing solid in the body above the floor
	local ok = {}
	for i = 1, #out do
		local z = out[i]
		local free = true
		for _, h in ipairs({ 10, 32, HEAD - 2 }) do
			if solidAt(list, x, y, z + h) or solidAt(list, x + HALF, y, z + h) or solidAt(list, x - HALF, y, z + h)
				or solidAt(list, x, y + HALF, z + h) or solidAt(list, x, y - HALF, z + h) then
				free = false
				break
			end
		end
		if free then
			local dup = false
			for j = 1, #ok do
				if abs(ok[j] - z) < 4 then dup = true break end
			end
			if not dup then ok[#ok + 1] = z end
		end
	end
	table.sort(ok, function(a, b) return a > b end)
	return ok
end

function Q3MAP.RemoveNav()
	for _, a in ipairs(Q3MAP.NavAreas) do
		if IsValid(a) then a:Remove() end
	end
	Q3MAP.NavAreas = {}
end

-- runs inside the load job
function Q3MAP.BuildNav(world)
	Q3MAP.RemoveNav()
	if not cvNav:GetBool() or not navmesh or not navmesh.CreateNavArea then return 0 end
	local t0 = SysTime()
	local brushes, tris = gather(world)
	local bb, tb = bucketize(brushes, tris)
	local mn, mx = world.bsp.mins, world.bsp.maxs
	local i0, i1 = floor(mn[1] / GRID), floor(mx[1] / GRID)
	local j0, j1 = floor(mn[2] / GRID), floor(mx[2] / GRID)
	-- cells[i][j] = { { z = , area = } ... }
	local cells, samples = {}, 0
	for i = i0, i1 do
		local col = {}
		cells[i] = col
		local x = (i + 0.5) * GRID
		for j = j0, j1 do
			local zs = floorsAt(bb, tb, x, (j + 0.5) * GRID)
			if #zs > 0 then
				local l = {}
				for k = 1, #zs do l[k] = { z = zs[k] } end
				col[j] = l
				samples = samples + #zs
			end
		end
		Q3MAP.Breath()
	end
	local function sampleNear(i, j, z, tol)
		local l = cells[i] and cells[i][j]
		if not l then return nil end
		for k = 1, #l do
			if abs(l[k].z - z) <= tol then return l[k] end
		end
		return nil
	end
	-- merge flat runs into rectangles
	local areas = {}
	for i = i0, i1 do
		for j = j0, j1 do
			local l = cells[i][j]
			if l then
				for k = 1, #l do
					local s = l[k]
					if not s.area then
						local z = s.z
						local w = 1
						while w < MAX_SPAN do
							local n = sampleNear(i + w, j, z, 0.5)
							if not n or n.area then break end
							w = w + 1
						end
						local h = 1
						while h < MAX_SPAN do
							local full = true
							for a = 0, w - 1 do
								local n = sampleNear(i + a, j + h, z, 0.5)
								if not n or n.area then full = false break end
							end
							if not full then break end
							h = h + 1
						end
						local area = { i = i, j = j, w = w, h = h, z = z, links = {} }
						areas[#areas + 1] = area
						for a = 0, w - 1 do
							for b = 0, h - 1 do sampleNear(i + a, j + b, z, 0.5).area = area end
						end
					end
				end
			end
		end
		Q3MAP.Breath()
	end
	-- connections across cell borders
	local function link(area, i, j, z)
		local l = cells[i] and cells[i][j]
		if not l then return end
		local best
		for k = 1, #l do
			local dz = l[k].z - z
			if dz <= STEP and dz >= -MAX_DROP and (not best or abs(dz) < abs(best.z - z)) then best = l[k] end
		end
		if best and best.area ~= area then area.links[best.area] = true end
	end
	for _, a in ipairs(areas) do
		for b = 0, a.h - 1 do
			link(a, a.i - 1, a.j + b, a.z)
			link(a, a.i + a.w, a.j + b, a.z)
		end
		for b = 0, a.w - 1 do
			link(a, a.i + b, a.j - 1, a.z)
			link(a, a.i + b, a.j + a.h, a.z)
		end
	end
	-- Quake III's own reachabilities between areas (the .aas file): add the walk and ledge links the grid missed
	local aasLinks = 0
	local function areaAt(x, y, z)
		local l = cells[floor(x / GRID)] and cells[floor(x / GRID)][floor(y / GRID)]
		local best
		for k = 1, #(l or {}) do
			local dz = z - l[k].z
			if dz > -40 and dz < 72 and (not best or abs(dz) < abs(z - best.z)) then best = l[k] end
		end
		return best and best.area
	end
	for _, r in ipairs(world.aasReach or {}) do
		if r.type == Q3MAP.TRAVEL_WALK or r.type == Q3MAP.TRAVEL_WALKOFFLEDGE or r.type == Q3MAP.TRAVEL_CROUCH then
			local a, b = areaAt(r.sx, r.sy, r.sz), areaAt(r.ex, r.ey, r.ez)
			if a and b and a ~= b and not a.links[b] and b.z - a.z <= STEP then
				a.links[b] = true
				aasLinks = aasLinks + 1
			end
		end
	end
	world.aasLinks = aasLinks
	Q3MAP.Breath()
	-- keep what can be reached from where players and items are: drops the tops of the outer hull, the floor
	-- of a death pit and other places nobody can stand
	local seeds, queue = 0, {}
	for _, e in ipairs(world.bsp.entities) do
		local c = e.classname or ""
		if e.origin and (string.find(c, "^info_player_") or string.find(c, "^weapon_") or string.find(c, "^item_") or string.find(c, "^ammo_")
			or string.find(c, "^holdable_") or string.find(c, "^team_CTF_") or c == "misc_teleporter_dest") then
			local x, y, z = Q3MAP.ParseVec(e.origin)
			local l = cells[floor(x / GRID)] and cells[floor(x / GRID)][floor(y / GRID)]
			local best
			for k = 1, #(l or {}) do
				local dz = z - l[k].z
				if dz > -8 and dz < 96 and (not best or dz < z - best.z) then best = l[k] end
			end
			if best and not best.area.keep then
				best.area.keep = true
				queue[#queue + 1] = best.area
				seeds = seeds + 1
			end
		end
	end
	if seeds > 0 then
		local head = 1
		while queue[head] do
			local a = queue[head]
			head = head + 1
			for other in pairs(a.links) do
				if not other.keep then
					other.keep = true
					queue[#queue + 1] = other
				end
			end
		end
		local kept = {}
		for _, a in ipairs(areas) do
			if a.keep then kept[#kept + 1] = a end
		end
		areas = kept
	end
	-- create them
	local made = 0
	for _, a in ipairs(areas) do
		local nw = Q3MAP.ToWorld(world, a.i * GRID, a.j * GRID, a.z)
		local se = Q3MAP.ToWorld(world, (a.i + a.w) * GRID, (a.j + a.h) * GRID, a.z)
		local nav = navmesh.CreateNavArea(nw, se)
		if IsValid(nav) then
			a.nav = nav
			Q3MAP.NavAreas[#Q3MAP.NavAreas + 1] = nav
			made = made + 1
		end
		if made % 200 == 0 then Q3MAP.Breath() end
	end
	local links = 0
	for _, a in ipairs(areas) do
		if a.nav then
			for other in pairs(a.links) do
				if other.nav and other.keep ~= false then
					a.nav:ConnectTo(other.nav)
					links = links + 1
				end
			end
		end
	end
	world.nav = { areas = made, links = links, samples = samples, time = SysTime() - t0 }
	return made
end
