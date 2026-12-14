-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III Maps: bots and items that cannot be seen are not drawn. The carrier level is an empty box, so the
-- engine draws every entity inside the view, also the ones behind the Quake III map's walls. The map's own
-- visibility data (which clusters can be seen from the cluster the camera is in) says which ones to skip.
-- Nothing of the NPC pack is changed: a hidden entity is only switched to "no draw" on the client while it is
-- hidden. (An empty Entity.RenderOverride does not do it: the bots' Draw still ran.)

local cvCull = CreateClientConVar("q3map_cullents", "1", true, false, "Do not draw Quake III bots and items that are hidden behind the map's walls")

-- test points (units of the level, from the entity's origin): seen if any of them is in a visible cluster
local BOT = { { 0, 0, 40 }, { 0, 0, 76 }, { 0, 0, 6 }, { 30, 0, 40 }, { -30, 0, 40 }, { 0, 30, 40 }, { 0, -30, 40 } }
local ITEM = { { 0, 0, 16 }, { 0, 0, 40 } }

local tracked, nextScan = {}, 0
Q3MAP.EntCull = { total = 0, hidden = 0 }

local function show(e)
	if e.Q3MapHidden then
		e.Q3MapHidden = nil
		e:SetNoDraw(false)
	end
end
local function hide(e)
	if not e.Q3MapHidden then
		-- (something else already hides it: not ours to show again later)
		if e:GetNoDraw() then return end
		e.Q3MapHidden = true
	end
	if not e:GetNoDraw() then e:SetNoDraw(true) end
end

-- (an entity keeps its entry, and with it the clusters found for it, from one scan to the next)
local function scan()
	local list, old = {}, {}
	for i = 1, #tracked do old[tracked[i][1]] = tracked[i] end
	for _, e in ipairs(ents.FindByClass("q3npc_bot*")) do list[#list + 1] = old[e] or { e, BOT, 3 } end
	for _, e in ipairs(ents.FindByClass("q3npc_item_*")) do list[#list + 1] = old[e] or { e, ITEM, 30 } end
	tracked = list
end

local function showAll()
	for i = 1, #tracked do
		local e = tracked[i][1]
		if IsValid(e) then show(e) end
	end
	tracked = {}
	Q3MAP.EntCull.total, Q3MAP.EntCull.hidden = 0, 0
end

local active = false
local lastFrame = -1
local function update()
	local fn = FrameNumber()
	if fn == lastFrame then return end
	lastFrame = fn
	local world = Q3MAP.World
	local bsp = world and world.bsp
	if not bsp or not bsp.visData or not world.opaque or not cvCull:GetBool() then
		if active then
			active = false
			showAll()
		end
		return
	end
	active = true
	local now = RealTime()
	if now >= nextScan then
		nextScan = now + 0.5
		scan()
	end
	local PointCluster, ClusterVisible = Q3MAP.PointCluster, Q3MAP.ClusterVisible
	local cx, cy, cz = Q3MAP.ToQ3(world, EyePos())
	local cam = PointCluster(bsp, cx, cy, cz)
	local inv = 1 / world.scale
	local hiddenCount = 0
	for i = 1, #tracked do
		local entry = tracked[i]
		local e = entry[1]
		if IsValid(e) then
			-- The clusters an entity's test points are in: looked up again every few frames, in turns (bots every
			-- 3rd frame, items every 30th; a bot moves about 15 units meanwhile, its points are 30 apart). Whether
			-- those clusters can be seen from the camera's is checked every frame.
			local clusters = entry.clusters
			if not clusters or entry.world ~= world or (fn + i) % entry[3] == 0 then
				local pts = entry[2]
				local x, y, z = Q3MAP.ToQ3(world, e:GetPos())
				clusters = entry.clusters or {}
				local n = 0
				for k = 1, #pts do
					local p = pts[k]
					local c = PointCluster(bsp, x + p[1] * inv, y + p[2] * inv, z + p[3] * inv)
					if c >= 0 then
						n = n + 1
						clusters[n] = c
					end
				end
				for k = n + 1, #clusters do clusters[k] = nil end
				entry.clusters, entry.world = clusters, world
			end
			-- (no point inside the map: nothing is known about it, so it is drawn)
			local seen = cam < 0 or #clusters == 0
			if not seen then
				for k = 1, #clusters do
					if ClusterVisible(bsp, cam, clusters[k]) then seen = true break end
				end
			end
			if seen then
				show(e)
			else
				hiddenCount = hiddenCount + 1
				hide(e)
			end
		end
	end
	Q3MAP.EntCull.total, Q3MAP.EntCull.hidden = #tracked, hiddenCount
end

-- before the entities are drawn. (In the carrier level, whose world is nothing but sky, the opaque hooks are not
-- called: the sky hook is, and the sky is drawn first.)
hook.Add("PostDraw2DSkyBox", "q3map_entcull", update)
hook.Add("PreDrawOpaqueRenderables", "q3map_entcull", function(_, sky, sky3d)
	if not sky and not sky3d then update() end
end)
