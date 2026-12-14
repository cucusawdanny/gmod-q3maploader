-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III Mount: the loaded map, shared by server and client. Both realms read the same .bsp from their own
-- mounted Quake III and derive the same collision chunks; the server only networks name, origin, scale, serial.

Q3MAP = Q3MAP or {}

Q3MAP.cv = Q3MAP.cv or {}
Q3MAP.cv.scale = CreateConVar("q3map_scale", "0", { FCVAR_ARCHIVE, FCVAR_REPLICATED },
	"World scale of loaded Quake III maps (0 = the Quake III NPCs addon's scale, 1.2)")
Q3MAP.cv.height = CreateConVar("q3map_height", "0", { FCVAR_ARCHIVE, FCVAR_REPLICATED },
	"Height of the centre of a loaded Quake III map in the host map")

Q3MAP.CELL = 768          -- collision chunk grid (Quake III units)
Q3MAP.CHUNK_MAX = 20      -- convexes per collision entity
Q3MAP.PATCH_COLLIDE_LEVEL = 3
Q3MAP.PATCH_THICKNESS = 6
Q3MAP.PATCH_FLAT = 1.5      -- units a block of a patch may bend away from its plane and still be one slab

function Q3MAP.DefaultScale()
	local s = Q3MAP.cv.scale:GetFloat()
	if s > 0 then return s end
	return (Q3NPC and Q3NPC.SCALE) or 1.2
end

-- ---- cooperative jobs: long work runs in a coroutine, a few ms per frame ----
local sliceStart = 0
Q3MAP.JOB_BUDGET = 0.008
function Q3MAP.Breath()
	if coroutine.running() and SysTime() - sliceStart > Q3MAP.JOB_BUDGET then coroutine.yield() end
end
Q3MAP.Jobs = Q3MAP.Jobs or {}
function Q3MAP.RunJob(name, fn, done)
	local co = coroutine.create(fn)
	Q3MAP.Jobs[name] = co
	hook.Add("Think", "q3map_job_" .. name, function()
		if Q3MAP.Jobs[name] ~= co then return end
		sliceStart = SysTime()
		local ok, res = coroutine.resume(co)
		if not ok or coroutine.status(co) == "dead" then
			hook.Remove("Think", "q3map_job_" .. name)
			Q3MAP.Jobs[name] = nil
			if not ok then
				ErrorNoHalt("[Q3 Maps] " .. name .. " failed: " .. tostring(res) .. "\n" .. debug.traceback(co) .. "\n")
			end
			if done then done(ok, res) end
		end
	end)
end
function Q3MAP.CancelJob(name)
	Q3MAP.Jobs[name] = nil
	hook.Remove("Think", "q3map_job_" .. name)
end

-- ---- the world ----
-- Q3MAP.World = { name, serial, bsp, scale, origin, chunks = { { center, convexes, mins, maxs } }, ... }

local function solidContents(c)
	return bit.band(c, Q3MAP.CONTENTS_SOLID) ~= 0 or bit.band(c, Q3MAP.CONTENTS_PLAYERCLIP) ~= 0
end

-- where the map sits in the host map: its bounds centre goes to (0, 0, q3map_height)
function Q3MAP.DefaultOrigin(bsp, scale)
	local mn, mx = bsp.mins, bsp.maxs
	return Vector(-(mn[1] + mx[1]) * 0.5 * scale, -(mn[2] + mx[2]) * 0.5 * scale,
		Q3MAP.cv.height:GetFloat() - (mn[3] + mx[3]) * 0.5 * scale)
end

-- collision convexes of one bsp model (0 = world) in Quake III space: { { pts (flat), n, cx, cy, cz } }
function Q3MAP.ModelConvexes(bsp, modelIndex)
	local out = {}
	local model = bsp.models[modelIndex]
	if not model then return out end
	for i = model.brush, model.brush + model.numBrushes - 1 do
		local b = bsp.brushes[i]
		local sh = bsp.shaders[b.shader]
		-- (also for brush models: a func_static can hold non-solid helper brushes, like the nodraw frame under
		-- q3tourney6's crusher button, which must not stop shots or players)
		if sh and solidContents(sh.contents) then
			local pts, n = Q3MAP.BrushHull(bsp, b)
			-- (a clip brush stops players and bots only: shots go through it. It gets collision of its own.)
			if pts then out[#out + 1] = { pts = pts, n = n, clip = modelIndex == 0 and bit.band(sh.contents, Q3MAP.CONTENTS_SOLID) == 0 } end
		end
		Q3MAP.Breath()
	end
	-- curved surfaces have no brushes: a thin slab per tessellated quad
	local STRIDE = Q3MAP.VERT_STRIDE
	local thick = Q3MAP.PATCH_THICKNESS
	for i = model.face, model.face + model.numFaces - 1 do
		local f = bsp.faces[i]
		local sh = f and bsp.shaders[f.shader]
		if f and f.type == 2 and sh and bit.band(sh.contents, Q3MAP.CONTENTS_SOLID) ~= 0 then
			local v, w, h = Q3MAP.Tessellate(bsp, f, Q3MAP.PATCH_COLLIDE_LEVEL)
				if v then
					-- Every trace of the game is tested against these slabs, and a patch has 36 quads at level 3 where
					-- most of the floor / wall patches of a map are (nearly) flat: a block of quads whose vertices all
					-- lie within PATCH_FLAT of one plane becomes ONE slab, and only a curved block is split further.
					local function P(row, col) local o = (row * w + col) * STRIDE return v[o + 1], v[o + 2], v[o + 3] end
					local function block(r0, c0, r1, c1)
						local ax, ay, az = P(r0, c0)
						local bx, by, bz = P(r0, c1)
						local cx, cy, cz = P(r1, c0)
						local dx, dy, dz = P(r1, c1)
						-- geometric normal of the corners (two diagonals)
						local ux, uy, uz = dx - ax, dy - ay, dz - az
						local vx, vy, vz = cx - bx, cy - by, cz - bz
						local nx, ny, nz = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
						local len = math.sqrt(nx * nx + ny * ny + nz * nz)
						if len <= 0.01 then return end
						nx, ny, nz = nx / len, ny / len, nz / len
						if (r1 - r0 > 1 or c1 - c0 > 1) then
							local flat = true
							for row = r0, r1 do
								for col = c0, c1 do
									local px, py, pz = P(row, col)
									if math.abs((px - ax) * nx + (py - ay) * ny + (pz - az) * nz) > Q3MAP.PATCH_FLAT then flat = false break end
								end
								if not flat then break end
							end
							if not flat then
								if r1 - r0 >= c1 - c0 then
									local m = r0 + math.floor((r1 - r0) / 2)
									block(r0, c0, m, c1) block(m, c0, r1, c1)
								else
									local m = c0 + math.floor((c1 - c0) / 2)
									block(r0, c0, r1, m) block(r0, m, r1, c1)
								end
								return
							end
						end
						nx, ny, nz = nx * thick, ny * thick, nz * thick
						-- slab centred on the surface: the curve is solid from both sides
						out[#out + 1] = { n = 8, pts = {
							ax + nx, ay + ny, az + nz, bx + nx, by + ny, bz + nz, cx + nx, cy + ny, cz + nz, dx + nx, dy + ny, dz + nz,
							ax - nx, ay - ny, az - nz, bx - nx, by - ny, bz - nz, cx - nx, cy - ny, cz - nz, dx - nx, dy - ny, dz - nz } }
					end
					if w >= 2 and h >= 2 then block(0, 0, h - 1, w - 1) end
				end
			Q3MAP.Breath()
		end
	end
	return out
end

-- group convexes into chunks (grid cell of their centre), convert to world space relative to the chunk centre
function Q3MAP.MakeChunks(convexes, scale, origin)
	-- Every trace of the game (bots, bullets, player movement) is tested against each chunk whose box it
	-- crosses, so the chunks must be compact and overlap as little as possible: the convexes are split in two
	-- at the middle of their longest axis, again and again, until a piece fits one collision entity.
	-- (Server and client must come to the same chunks: ties are broken by the convex's index.)
	local MAX = Q3MAP.CHUNK_MAX
	for i, c in ipairs(convexes) do
		local sx, sy, sz = 0, 0, 0
		for q = 1, c.n * 3, 3 do
			sx, sy, sz = sx + c.pts[q], sy + c.pts[q + 1], sz + c.pts[q + 2]
		end
		c.mid = { sx / c.n, sy / c.n, sz / c.n }
		c.index = i
	end
	local groups = {}
	local function split(list, clip)
		if #list <= MAX then
			if #list > 0 then
				list.clip = clip
				groups[#groups + 1] = list
			end
			return
		end
		local mn, mx = { math.huge, math.huge, math.huge }, { -math.huge, -math.huge, -math.huge }
		for _, c in ipairs(list) do
			for a = 1, 3 do
				local v = c.mid[a]
				if v < mn[a] then mn[a] = v end
				if v > mx[a] then mx[a] = v end
			end
		end
		local axis = 1
		if mx[2] - mn[2] > mx[axis] - mn[axis] then axis = 2 end
		if mx[3] - mn[3] > mx[axis] - mn[axis] then axis = 3 end
		table.sort(list, function(a, b)
			local u, v = a.mid[axis], b.mid[axis]
			if u ~= v then return u < v end
			return a.index < b.index
		end)
		-- (the first half is a whole number of full chunks, so few chunks end up half empty)
		local half = math.ceil(#list / 2 / MAX) * MAX
		local left, right = {}, {}
		for i, c in ipairs(list) do
			if i <= half then left[#left + 1] = c else right[#right + 1] = c end
		end
		split(left, clip)
		split(right, clip)
	end
	local all, clips = {}, {}
	for _, c in ipairs(convexes) do
		if c.clip then clips[#clips + 1] = c else all[#all + 1] = c end
	end
	split(all, false)
	split(clips, true)
	local chunks = {}
	for _, cell in ipairs(groups) do
		do
			local first, last = 1, #cell
			local mnx, mny, mnz, mxx, mxy, mxz = math.huge, math.huge, math.huge, -math.huge, -math.huge, -math.huge
			for i = first, last do
				local c = cell[i]
				for q = 1, c.n * 3, 3 do
					local x, y, z = c.pts[q], c.pts[q + 1], c.pts[q + 2]
					if x < mnx then mnx = x end
					if y < mny then mny = y end
					if z < mnz then mnz = z end
					if x > mxx then mxx = x end
					if y > mxy then mxy = y end
					if z > mxz then mxz = z end
				end
			end
			local cx, cy, cz = (mnx + mxx) * 0.5, (mny + mxy) * 0.5, (mnz + mxz) * 0.5
			local list = {}
			for i = first, last do
				local c = cell[i]
				local pts = {}
				for q = 1, c.n * 3, 3 do
					pts[#pts + 1] = Vector((c.pts[q] - cx) * scale, (c.pts[q + 1] - cy) * scale, (c.pts[q + 2] - cz) * scale)
				end
				list[#list + 1] = pts
			end
			chunks[#chunks + 1] = {
				center = Vector(cx * scale, cy * scale, cz * scale) + origin,
				convexes = list,
				clip = cell.clip or nil,
				mins = Vector((mnx - cx) * scale, (mny - cy) * scale, (mnz - cz) * scale),
				maxs = Vector((mxx - cx) * scale, (mxy - cy) * scale, (mxz - cz) * scale),
			}
			Q3MAP.Breath()
		end
	end
	return chunks
end

-- brush models that are drawn and solid where the map file has them (movers are not animated yet).
-- Doors and platforms are left out: a closed door or a raised platform would block the way.
local STATIC_CLASSES = { func_static = true, func_train = true }
local MOVER_CLASSES = { func_door = true, func_bobbing = true, func_rotating = true, func_pendulum = true, func_plat = true, func_button = true }

-- brush models that move (entities/q3map_mover.lua): { class, modelIndex, model, ent, origin = { x, y, z } (Quake III) }
function Q3MAP.Movers(bsp)
	local out = {}
	for _, e in ipairs(bsp.entities) do
		if MOVER_CLASSES[e.classname or ""] and e.model and string.sub(e.model, 1, 1) == "*" then
			local mi = tonumber(string.sub(e.model, 2))
			if mi and mi > 0 and bsp.models[mi] then
				local x, y, z = Q3MAP.ParseVec(e.origin)
				out[#out + 1] = { class = e.classname, modelIndex = mi, model = bsp.models[mi], ent = e, origin = { x, y, z } }
			end
		end
	end
	return out
end

-- one chunk around a pivot (Quake III point): the collision of a mover, relative to where its entity stands
function Q3MAP.MakePivotChunk(convexes, scale, origin, px, py, pz)
	local list = {}
	local mins, maxs = Vector(math.huge, math.huge, math.huge), Vector(-math.huge, -math.huge, -math.huge)
	for _, c in ipairs(convexes) do
		local pts = {}
		for q = 1, c.n * 3, 3 do
			local v = Vector(c.pts[q] * scale, c.pts[q + 1] * scale, c.pts[q + 2] * scale)
			pts[#pts + 1] = v
			mins.x, mins.y, mins.z = math.min(mins.x, v.x), math.min(mins.y, v.y), math.min(mins.z, v.z)
			maxs.x, maxs.y, maxs.z = math.max(maxs.x, v.x), math.max(maxs.y, v.y), math.max(maxs.z, v.z)
		end
		list[#list + 1] = pts
	end
	if #list == 0 then mins, maxs = Vector(-8, -8, -8), Vector(8, 8, 8) end
	return { center = Vector(px * scale, py * scale, pz * scale) + origin, convexes = list, mins = mins, maxs = maxs }
end
function Q3MAP.StaticModels(bsp)
	local out = {}
	for _, e in ipairs(bsp.entities) do
		if STATIC_CLASSES[e.classname or ""] and e.model and string.sub(e.model, 1, 1) == "*" then
			local mi = tonumber(string.sub(e.model, 2))
			if mi and mi > 0 and bsp.models[mi] then out[#out + 1] = mi end
		end
	end
	return out
end

-- Quake III leaves out entities by game type (G_SpawnGEntityFromSpawnVars): "notfree" ones in free for all,
-- "notteam" ones in team games, and the ones whose "gametype" list does not name the game. A map with both
-- flags is played as Capture the Flag here (the NPC pack's CTF), every other map as free for all. Without this
-- a CTF map had the free-for-all weapons (a railgun on q3ctf1) and missed its own, and maps with a door per
-- game type had both doors.
function Q3MAP.ApplyGameType(bsp)
	local red, blue = false, false
	for _, e in ipairs(bsp.entities) do
		local c = string.lower(e.classname or "")
		if c == "team_ctf_redflag" then red = true elseif c == "team_ctf_blueflag" then blue = true end
	end
	local ctf = red and blue
	bsp.gameType = ctf and "ctf" or "ffa"
	local kept, dropped = {}, 0
	for i, e in ipairs(bsp.entities) do
		local keep = true
		if i > 1 then
			if ctf then
				if e.notteam == "1" then keep = false end
			elseif e.notfree == "1" then
				keep = false
			end
			if keep and e.gametype and e.gametype ~= "" then
				local list = string.lower(e.gametype)
				if ctf then
					keep = string.find(list, "ctf", 1, true) ~= nil or string.find(list, "team", 1, true) ~= nil
				else
					keep = string.find(list, "ffa", 1, true) ~= nil
				end
			end
		end
		if keep then kept[#kept + 1] = e else dropped = dropped + 1 end
	end
	bsp.entities, bsp.droppedEntities = kept, dropped
end

-- read + parse + collision chunks. Runs inside a job. origin = nil: compute the default (server).
function Q3MAP.BuildWorld(name, serial, scale, origin)
	if not Q3MAP.FS.Mounted then Q3MAP.FS.Mount() end
	local t0 = SysTime()
	local data = Q3MAP.FS.Read("maps/" .. name .. ".bsp")
	if not data then error("maps/" .. name .. ".bsp is not in the mounted Quake III files") end
	coroutine.yield()
	local bsp, err = Q3MAP.ParseBSP(data, Q3MAP.Breath)
	if bsp then Q3MAP.ApplyGameType(bsp) end
	if not bsp then error(err) end
	data = nil
	origin = origin or Q3MAP.DefaultOrigin(bsp, scale)
	local world = { name = name, serial = serial, bsp = bsp, scale = scale, origin = origin }
	local convexes = Q3MAP.ModelConvexes(bsp, 0)
	for _, mi in ipairs(Q3MAP.StaticModels(bsp)) do
		for _, c in ipairs(Q3MAP.ModelConvexes(bsp, mi)) do convexes[#convexes + 1] = c end
	end
	world.chunks = Q3MAP.MakeChunks(convexes, scale, origin)
	-- movers: geometry of a model with an "origin" key is stored relative to that origin
	world.movers, world.moverChunks = Q3MAP.Movers(bsp), {}
	for id, m in ipairs(world.movers) do
		m.offset = Vector(m.origin[1] * scale, m.origin[2] * scale, m.origin[3] * scale)
		world.moverChunks[id] = Q3MAP.MakePivotChunk(Q3MAP.ModelConvexes(bsp, m.modelIndex), scale, origin, m.origin[1], m.origin[2], m.origin[3])
	end
	world.buildTime = SysTime() - t0
	return world
end

-- Quake III point -> host map position, and back
function Q3MAP.ToWorld(world, x, y, z)
	local s, o = world.scale, world.origin
	return Vector(x * s + o.x, y * s + o.y, z * s + o.z)
end
function Q3MAP.ToQ3(world, pos)
	local s, o = world.scale, world.origin
	return (pos.x - o.x) / s, (pos.y - o.y) / s, (pos.z - o.z) / s
end
function Q3MAP.ParseVec(str)
	local x, y, z = string.match(str or "", "(%-?[%d%.]+)%s+(%-?[%d%.]+)%s+(%-?[%d%.]+)")
	return tonumber(x) or 0, tonumber(y) or 0, tonumber(z) or 0
end

function Q3MAP.IsLoaded()
	return Q3MAP.World ~= nil and Q3MAP.World.ready == true
end

-- keep physgun / toolgun / properties off the map pieces
local function isMapEnt(ent) return IsValid(ent) and ent.IsQ3MapPiece == true end
hook.Add("PhysgunPickup", "q3map_protect", function(_, ent) if isMapEnt(ent) then return false end end)
-- (tools that place something on a surface must work on the map: the creator tool could not spawn an npc on it)
local CHANGING_TOOLS = { remover = true, colour = true, material = true, physprop = true, nocollide = true, duplicator = true, inflator = true,
	paint = false, trails = true, weld = true, axis = true, ballsocket = true, motor = true, slider = true, keepupright = true, editentity = true }
hook.Add("CanTool", "q3map_protect", function(_, tr, tool)
	if isMapEnt(tr.Entity) and CHANGING_TOOLS[tool or ""] then return false end
end)
hook.Add("CanProperty", "q3map_protect", function(_, _, ent) if isMapEnt(ent) then return false end end)
hook.Add("CanPlayerUnfreeze", "q3map_protect", function(_, ent) if isMapEnt(ent) then return false end end)
