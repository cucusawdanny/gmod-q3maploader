-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III Maps: Source models are lit by the Quake III map. The carrier level has one flat light of its own,
-- so NPCs, props, ragdolls, weapons, players and the view model looked the same everywhere, whatever the map's
-- lighting. Quake III lights its models from the map's light grid (ambient + one directed light per cell):
-- the same grid is read here (sh_bsp.lua GridLight) and handed to the engine while such a model is drawn.
-- The map's own surfaces are not touched (they have their lightmaps), nor is anything of the NPC pack, which
-- lights its Quake III models itself.

local cvOn = CreateClientConVar("q3map_modellight", "1", true, false, "Light Source models (npcs, props, players, weapons) from the Quake III map's light grid")
local cvScale = CreateClientConVar("q3map_modellightscale", "2", true, false, "Brightness of that lighting")

local function world()
	local w = Q3MAP.World
	if w and w.opaque and w.bsp and w.bsp.gridData and cvOn:GetBool() then return w end
end

-- Quake III's values are display values; the engine wants linear light
local function lin(v, scale) return (math.min(v / 255 * scale, 4)) ^ 2.2 end

local cache = setmetatable({}, { __mode = "k" })

-- the light for an entity (cached: looked up again when it has moved or after a moment)
local function lightFor(w, ent, pos)
	local c = cache[ent]
	local now = RealTime()
	if c and c.world == w and now < c.untilTime and c.pos:DistToSqr(pos) < 24 * 24 then return c end
	c = c or {}
	local x, y, z = Q3MAP.ToQ3(w, pos)
	local ar, ag, ab, dr, dg, db, nx, ny, nz = Q3MAP.GridLight(w.bsp, x, y, z)
	local s = cvScale:GetFloat()
	if ar then
		-- The engine's six-sided ambient cube takes it all: each side gets the ambient light plus the directed
		-- light by how much that side faces it (Quake III's ambient + directed * dot). Sides: +x -x +y -y +z -z.
		local cube = c.cube or {}
		local axes = { nx, -nx, ny, -ny, nz, -nz }
		for i = 1, 6 do
			local d = math.max(axes[i], 0)
			-- (ambient a little up: Source's models are darker skinned than Quake III's and went too dark in the shade)
			cube[i] = { lin(ar * 1.5 + dr * d, s), lin(ag * 1.5 + dg * d, s), lin(ab * 1.5 + db * d, s) }
		end
		c.cube = cube
		c.lit = true
	else
		c.lit = false
	end
	c.world, c.pos, c.untilTime = w, Vector(pos), now + 0.25 + math.Rand(0, 0.1)
	cache[ent] = c
	return c
end

local active = false
local function push(ent)
	local w = world()
	if not w then return false end
	local c = lightFor(w, ent, ent:WorldSpaceCenter())
	if not c.lit then return false end
	render.SuppressEngineLighting(true)
	render.SetLocalModelLights()
	local cube = c.cube
	for i = 1, 6 do
		local v = cube[i]
		render.SetModelLighting(i - 1, v[1], v[2], v[3])
	end
	active = true
	return true
end
local function pop()
	if not active then return end
	active = false
	render.SuppressEngineLighting(false)
end
Q3MAP.PushModelLight, Q3MAP.PopModelLight = push, pop

-- players, the view model and the hands have hooks around their drawing
hook.Add("PrePlayerDraw", "q3map_modellight", function(ply) push(ply) end)
hook.Add("PostPlayerDraw", "q3map_modellight", function() pop() end)
hook.Add("PreDrawViewModel", "q3map_modellight", function(vm, ply) if IsValid(ply) then push(ply) end end)
hook.Add("PostDrawViewModel", "q3map_modellight", function() pop() end)
hook.Add("PreDrawPlayerHands", "q3map_modellight", function(hands, vm, ply) if IsValid(ply) then push(ply) end end)
hook.Add("PostDrawPlayerHands", "q3map_modellight", function() pop() end)

-- everything else gets a RenderOverride that wraps its normal drawing
local function litDraw(self, flags)
	local on = push(self)
	local draw = (self.Draw and self:IsScripted()) and self.Draw or self.DrawModel
	if Q3MAP.DrawFogged then Q3MAP.DrawFogged(self, flags, draw) else draw(self, flags) end
	if on then pop() end
end

local PREFIX = { "prop_physics", "prop_dynamic", "prop_ragdoll", "item_", "weapon_", "npc_", "monster_", "gmod_", "sent_", "class C_ClientRagdoll", "class C_BaseFlex", "class C_HL2MPRagdoll" }
local function eligible(e)
	if not IsValid(e) or e:IsPlayer() or e.RenderOverride ~= nil then return false end
	local class = e:GetClass()
	if string.sub(class, 1, 6) == "q3map_" or string.sub(class, 1, 6) == "q3npc_" or class == "viewmodel" or class == "gmod_hands" then return false end
	local mdl = e:GetModel()
	if not mdl or string.sub(mdl, 1, 7) ~= "models/" then return false end
	if e:IsNPC() or e:IsNextBot() or e:IsRagdoll() or e:IsWeapon() then return true end
	for i = 1, #PREFIX do
		if string.sub(class, 1, #PREFIX[i]) == PREFIX[i] then return true end
	end
	return false
end

local wrapped = setmetatable({}, { __mode = "k" })
Q3MAP.ModelLight = { wrapped = 0, active = function() return world() ~= nil end }
local function unwrapAll()
	for e in pairs(wrapped) do
		if IsValid(e) and e.RenderOverride == litDraw then e.RenderOverride = nil end
		wrapped[e] = nil
	end
	Q3MAP.ModelLight.wrapped = 0
end
timer.Create("q3map_modellight", 0.5, 0, function()
	if not world() then
		if next(wrapped) then unwrapAll() end
		return
	end
	local n = 0
	for _, e in ipairs(ents.GetAll()) do
		if wrapped[e] then
			if e.RenderOverride == litDraw then n = n + 1 else wrapped[e] = nil end
		elseif eligible(e) then
			e.RenderOverride = litDraw
			wrapped[e] = true
			n = n + 1
		end
	end
	Q3MAP.ModelLight.wrapped = n
end)
hook.Add("CreateClientsideRagdoll", "q3map_modellight", function(_, rag)
	if world() and IsValid(rag) and rag.RenderOverride == nil then
		rag.RenderOverride = litDraw
		wrapped[rag] = true
	end
end)
