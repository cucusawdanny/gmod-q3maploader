-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III maps: liquids. A Quake III map's water / lava / slime are brushes with liquid contents, not Source
-- water, so swimming, drowning and liquid damage are done here (bg_pmove.c PM_WaterMove, g_active.c
-- P_WorldEffects). Shared: the swim move runs in the Move hook on both realms so it predicts.

Q3MAP = Q3MAP or {}

local LIQUID = bit.bor(Q3MAP.CONTENTS_WATER, Q3MAP.CONTENTS_LAVA, Q3MAP.CONTENTS_SLIME)

-- the map's liquid brushes with their bounds (built once per loaded map)
local function liquids(world)
	if world.liquids then return world.liquids end
	local list = {}
	local bsp = world.bsp
	local m0 = bsp.models[0]
	for i = m0.brush, m0.brush + m0.numBrushes - 1 do
		local b = bsp.brushes[i]
		local sh = bsp.shaders[b.shader]
		if sh and bit.band(sh.contents, LIQUID) ~= 0 then
			local pts, n = Q3MAP.BrushHull(bsp, b)
			if pts then
				local e = { brush = b, contents = sh.contents, mnx = math.huge, mny = math.huge, mnz = math.huge,
					mxx = -math.huge, mxy = -math.huge, mxz = -math.huge }
				for q = 1, n * 3, 3 do
					local x, y, z = pts[q], pts[q + 1], pts[q + 2]
					if x < e.mnx then e.mnx = x end
					if y < e.mny then e.mny = y end
					if z < e.mnz then e.mnz = z end
					if x > e.mxx then e.mxx = x end
					if y > e.mxy then e.mxy = y end
					if z > e.mxz then e.mxz = z end
				end
				list[#list + 1] = e
			end
		end
	end
	world.liquids = list
	return list
end

-- liquid contents at a host-map position (0: none)
function Q3MAP.LiquidAt(world, pos)
	local list = liquids(world)
	if #list == 0 then return 0 end
	local x, y, z = Q3MAP.ToQ3(world, pos)
	for i = 1, #list do
		local e = list[i]
		if x >= e.mnx and x <= e.mxx and y >= e.mny and y <= e.mxy and z >= e.mnz and z <= e.mxz
			and Q3MAP.PointInBrush(world.bsp, e.brush, x, y, z, 0) then
			return bit.band(e.contents, LIQUID)
		end
	end
	return 0
end

-- PM_SetWaterLevel: 0 dry, 1 feet, 2 waist, 3 head under; plus the liquid's contents. Quake III samples at
-- feet + 1, feet + 25 ((viewheight 26 - MINS_Z -24) / 2) and feet + 50 (viewheight - MINS_Z), in its units: here times
-- the map's scale (the old fixed 2 / 36 / 62 put level 2 some 6 units too high, and ledges out of the water jump)
local FEET, WAIST, EYES = Vector(), Vector(), Vector()
function Q3MAP.WaterLevel(world, feet)
	local S = world.scale or 1.2
	FEET.z, WAIST.z, EYES.z = 1 * S, 25 * S, 50 * S
	local c = Q3MAP.LiquidAt(world, feet + FEET)
	if c == 0 then return 0, 0 end
	if Q3MAP.LiquidAt(world, feet + WAIST) == 0 then return 1, c end
	if Q3MAP.LiquidAt(world, feet + EYES) == 0 then return 2, c end
	return 3, c
end

local function loadedWorld()
	local w = Q3MAP.World
	if w and w.bsp and (w.ready or SERVER) then return w end
	return nil
end

-- PM_WaterMove: swim where you look, sink slowly when idle, water friction; the engine still moves and collides
hook.Add("Move", "q3map_water", function(ply, mv)
	local w = loadedWorld()
	if not w or ply:GetMoveType() ~= MOVETYPE_WALK then return end
	local level = Q3MAP.WaterLevel(w, mv:GetOrigin())
	ply.Q3WaterLevel = level
	if level < 2 then return end
	local dt = FrameTime()
	local vel = mv:GetVelocity()
	local speed = vel:Length()
	if speed > 0 then
		local drop = speed * level * dt -- pm_waterfriction 1
		vel = vel * (math.max(speed - drop, 0) / speed)
	end
	local ang = mv:GetMoveAngles()
	local f, s = mv:GetForwardSpeed(), mv:GetSideSpeed()
	local max = mv:GetMaxSpeed()
	local wish = ang:Forward() * f + ang:Right() * s
	local up = mv:KeyDown(IN_JUMP)
	if up then wish.z = wish.z + max end
	if f == 0 and s == 0 and not up then wish = Vector(0, 0, -60 * w.scale) end -- sink slowly
	local wishspeed = math.min(wish:Length(), max * 0.5) -- pm_swimScale
	if wishspeed > 0 then
		wish:Normalize()
		local add = wishspeed - vel:Dot(wish)
		if add > 0 then vel = vel + wish * math.min(4 * dt * wishspeed, add) end -- pm_wateraccelerate 4
	end
	-- the engine's walk move will pull the player down by gravity this tick: hand it back (water carries you)
	local g = GetConVar("sv_gravity"):GetFloat()
	local gs = ply:GetGravity()
	vel.z = vel.z + g * (gs ~= 0 and gs or 1) * dt
	mv:SetVelocity(vel)
end)

if SERVER then
	-- P_WorldEffects: 12 s of air, then drowning damage that grows; lava and slime burn by how deep you are
	timer.Create("q3map_liquids", 0.25, 0, function()
		local w = loadedWorld()
		if not w or #liquids(w) == 0 then return end
		local now = CurTime()
		for _, p in ipairs(player.GetAll()) do
			if p:Alive() and p:GetMoveType() == MOVETYPE_WALK then
				local level, c = Q3MAP.WaterLevel(w, p:GetPos())
				if level == 3 and bit.band(c, Q3MAP.CONTENTS_WATER) ~= 0 then
					p.q3airOut = p.q3airOut or (now + 12)
					if now > p.q3airOut then
						p.q3airOut = now + 1
						p.q3drown = math.min((p.q3drown or 0) + 2, 15)
						local d = DamageInfo()
						d:SetDamage(p.q3drown)
						d:SetDamageType(DMG_DROWN)
						d:SetAttacker(game.GetWorld())
						d:SetInflictor(game.GetWorld())
						p:TakeDamageInfo(d)
					end
				else
					p.q3airOut, p.q3drown = nil, nil
				end
				if level > 0 and now > (p.q3burn or 0) then
					local dmg = bit.band(c, Q3MAP.CONTENTS_LAVA) ~= 0 and 30 * level or (bit.band(c, Q3MAP.CONTENTS_SLIME) ~= 0 and 10 * level or 0)
					if dmg > 0 then
						p.q3burn = now + 1
						local d = DamageInfo()
						d:SetDamage(dmg)
						d:SetDamageType(bit.band(c, Q3MAP.CONTENTS_LAVA) ~= 0 and DMG_BURN or DMG_ACID)
						d:SetAttacker(game.GetWorld())
						d:SetInflictor(game.GetWorld())
						p:TakeDamageInfo(d)
					end
				end
			else
				p.q3airOut, p.q3drown = nil, nil
			end
		end
	end)
else
	-- (Quake III draws nothing over the screen under a liquid, only the fov wobble: no colour overlay here)

end
