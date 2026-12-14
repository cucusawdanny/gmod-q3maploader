-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III Mount: a moving brush model of a loaded map (g_mover.c): func_door, func_bobbing, func_rotating,
-- func_pendulum, func_plat, func_button. A door with a targetname only moves when something fires it (a button);
-- a door hurts what it closes on ("dmg", Blocked_Door) and a crusher (spawnflags 4) does not stop for it. Collision like q3map_brush (same physics on both realms); the server moves it,
-- the client draws the model's meshes at the entity's position (cl_render.lua).
AddCSLuaFile()

ENT.Type = "anim"
ENT.Base = "q3map_brush"
ENT.PrintName = "Quake III map mover"
ENT.Spawnable = false
ENT.IsQ3MapPiece = true
ENT.ChunkList = "moverChunks"

local function movePhysics(self)
	local phys = self:GetPhysicsObject()
	if IsValid(phys) then
		phys:SetPos(self:GetPos())
		phys:SetAngles(self:GetAngles())
	end
end

-- G_MoverPush for a turning mover (func_pendulum, func_rotating): whoever it turned into is carried along its arc
-- and out of it (G_TryPushingEntity). When there is no room for that, a swinging mover (TR_SINE: the pendulum)
-- kills (99999, MOD_CRUSH: q3dm15's blades); a rotating one only pushes (Quake III stops it instead).
-- Called with the mover already at newAng.
-- the movers' start / stop sounds (g_mover.c: SP_func_door, SP_func_plat, SP_func_button)
local MOVER_SOUNDS = {
	func_door = { "sound/movers/doors/dr1_strt.wav", "sound/movers/doors/dr1_end.wav" },
	func_plat = { "sound/movers/plats/pt1_strt.wav", "sound/movers/plats/pt1_end.wav" },
	func_button = { "sound/movers/switches/butn2.wav", nil },
}
local PUSH_OUT = { 0, 4, 8, 16, 24 }
local PUSH_ONLY = { 0 }
local function rotPush(self, oldAng, newAng, kill)
	local pos = self:GetPos()
	local amin, amax = self:WorldSpaceAABB()
	local pad = Vector(4, 4, 4)
	local only = function(x) return x == self end
	for _, e in ipairs(ents.FindInBox(amin - pad, amax + pad)) do
		if e ~= self and ((e:IsPlayer() and e:Alive() and e:GetMoveType() == MOVETYPE_WALK) or (Q3NPC.IsBot(e) and not e:GetDead()) or Q3MAP.IsOtherNPC(e)) then
			local p = e:GetPos()
			local mn, mx = e:OBBMins(), e:OBBMaxs()
			-- (against the mover alone; a trace of no length finds nothing, so it is one unit long)
			local inside = util.TraceHull({ start = p, endpos = p + Vector(0, 0, 1), mins = mn, maxs = mx, filter = only, ignoreworld = true, mask = MASK_PLAYERSOLID })
			if inside.Hit or inside.StartSolid then
				self.q3contacts = (self.q3contacts or 0) + 1 -- (the autotest's count of bodies it swept into)
				-- where the turn took the point of the mover at his centre
				local c = p + (mn + mx) * 0.5
				local lp = WorldToLocal(c, angle_zero, pos, oldAng)
				local move = LocalToWorld(lp, angle_zero, pos, newAng) - c
				local dir = move:LengthSqr() > 1e-6 and move:GetNormalized() or Vector(0, 0, 1)
				local done = false
				-- (a pendulum tries the turn's own move only, as G_TryPushingEntity does: a blade that cut into a
				-- body leaves it overlapping there and where it was, so any contact kills; pushing further out let
				-- q3dm15's middle blade shove a player along the walkway unhurt. A rotating mover may push further.)
				for _, extra in ipairs(kill and PUSH_ONLY or PUSH_OUT) do
					local to = p + move + dir * extra
					local path = util.TraceHull({ start = p, endpos = to, mins = mn, maxs = mx, filter = { e, self }, mask = MASK_PLAYERSOLID })
					if not path.StartSolid and path.Fraction >= 0.999 then
						local still = util.TraceHull({ start = to, endpos = to + Vector(0, 0, 1), mins = mn, maxs = mx, filter = only, ignoreworld = true, mask = MASK_PLAYERSOLID })
						if not (still.Hit or still.StartSolid) then
							e:SetPos(to)
							done = true
							break
						end
					end
				end
				if not done and kill then Q3MAP.Hurt(e, 99999, DMG_CRUSH, self, dir) end
			end
		end
	end
end

if CLIENT then
	-- (a crusher's kills are credited to the mover: its name and icon in the kill feed)
	language.Add("q3map_mover", "Crusher")
	if killicon and killicon.Exists and killicon.Exists("default") and not killicon.Exists("q3map_mover") then
		killicon.AddAlias("q3map_mover", "default")
	end
	function ENT:Think()
		if not self.q3ready or not IsValid(self:GetPhysicsObject()) then
			self.q3ready = self:InitCollision()
		end
		movePhysics(self)
		self:SetNextClientThink(CurTime())
		return true
	end
	return
end

Q3MAP.DoorTeams = Q3MAP.DoorTeams or {}

-- Moves the mover and whoever stands on it. The entity is placed by hand every tick, which by itself carries
-- nobody: a platform slid away under a player and an elevator left him behind. Riders are the players whose
-- ground is this mover (and the ones it carried a moment ago: on the way down the ground is lost for a tick).
-- Going up they are lifted first, so the mover never moves into their feet. (The NPC pack's bots follow a
-- mover by themselves.)
-- G_MoverPush: a platform or elevator that moves into someone pushes him along; with no room to give way he is
-- crushed (and bursts: Q3MAP.Hurt). Riders are carried, not pushed. Doors have their own rule (crush below).
local CLEAR = 72
local function squeeze(self, delta, riders)
	local c = self:ChunkData()
	if not c then return end
	local pos = self:GetPos()
	local pad = Vector(24, 24, 24)
	local dir = delta:GetNormalized()
	local only = function(e) return e == self end
	for _, e in ipairs(ents.FindInBox(pos + c.mins - pad, pos + c.maxs + pad)) do
		if e ~= self and not riders[e] and ((e:IsPlayer() and e:Alive() and e:GetMoveType() == MOVETYPE_WALK) or (Q3NPC.IsBot(e) and not e:GetDead()) or Q3MAP.IsOtherNPC(e))
			and e:GetGroundEntity() ~= self then
			local p = e:GetPos()
			local mn, mx = e:OBBMins(), e:OBBMaxs()
			-- (against the mover alone; a trace of no length finds nothing, so it is one unit long, backwards)
			local inside = util.TraceHull({ start = p, endpos = p - dir, mins = mn, maxs = mx, filter = only, ignoreworld = true, mask = MASK_PLAYERSOLID })
			if inside.Hit or inside.StartSolid then
				-- Which side of the mover he is on, by its real shape: how far he has to go to be clear of it
				-- along its travel (he is in front of it) and against it (he is behind it, on the side it
				-- moves away from). nil: not clear within reach that way. (The middle of the mover's box does
				-- not tell: q3dm19's platforms are 365 units tall, and someone at the rim of where one lands
				-- counted as behind it, was taken down into the floor with it and came back up unhurt.)
				local function clear(d)
					local t = util.TraceHull({ start = p + d * CLEAR, endpos = p, mins = mn, maxs = mx, filter = only, ignoreworld = true, mask = MASK_PLAYERSOLID })
					if t.StartSolid then return nil end
					return t.Hit and CLEAR * (1 - t.Fraction) or 0
				end
				local front, behind = clear(dir), clear(-dir)
				if front and (not behind or front <= behind) then
					-- in front of it: pushed along, as far as it takes to be clear (the mover is placed by hand,
					-- so he can be deeper in it than one tick's move), at least the move itself
					local push = dir * (math.max(delta:Length(), front) + 0.5)
					local to = util.TraceHull({ start = p, endpos = p + push, mins = mn, maxs = mx, filter = { e, self }, mask = MASK_PLAYERSOLID })
					if not to.StartSolid and to.Fraction >= 0.999 then
						e:SetPos(p + push)
						-- (lifted by a platform going up: he stands on it from now on)
						if dir.z > 0.7 and e:IsPlayer() then
							e:SetGroundEntity(self)
							self.riders[e] = CurTime()
						end
					else
						-- no room to give way: crushed
						Q3MAP.Hurt(e, 99999, DMG_CRUSH, self, dir)
					end
				elseif behind then
					-- behind it (sunk into the top of a platform going down): back out of it, onto that side
					local out = dir * -(behind + 0.1)
					local to = util.TraceHull({ start = p, endpos = p + out, mins = mn, maxs = mx, filter = { e, self }, mask = MASK_PLAYERSOLID })
					if not to.StartSolid and to.Fraction >= 0.999 then
						e:SetPos(p + out)
						if dir.z < -0.7 and e:IsPlayer() then
							e:SetGroundEntity(self)
							self.riders[e] = CurTime()
						end
					end
				else
					-- inside it with no way out in front or behind: crushed
					Q3MAP.Hurt(e, 99999, DMG_CRUSH, self, dir)
				end
			end
		end
	end
end

-- Is the body really on top of this mover (Quake III: the ground trace of pmove): its whole footprint over a surface of the mover
-- within a few units under the feet? The ground entity alone is no proof: it is set by hand every tick (below), so a
-- body that walked off the edge kept "standing" on the mover, was carried up and down with it and floated, while
-- gravity piled up on its velocity until the world finally caught it.
local function supported(mover, e)
	local p = e:GetPos()
	local mn, mx = e:OBBMins(), e:OBBMaxs()
	local tr = util.TraceHull({ start = p + Vector(0, 0, 4), endpos = p - Vector(0, 0, 8),
		mins = Vector(mn.x, mn.y, 0), maxs = Vector(mx.x, mx.y, 1),
		filter = function(x) return x == mover end, ignoreworld = true, mask = MASK_PLAYERSOLID })
	return tr.Hit or tr.StartSolid
end
Q3MAP.MoverSupported = supported

local function moveTo(self, pos)
	local old = self:GetPos()
	local delta = pos - old
	if delta:LengthSqr() < 1e-8 then return end
	local now = CurTime()
	local riders = {}
	self.riders = self.riders or {}
	for _, p in ipairs(player.GetAll()) do
		if p:Alive() and p:GetMoveType() == MOVETYPE_WALK then
			if p:GetGroundEntity() == self then
				if supported(self, p) then
					self.riders[p] = now
					riders[#riders + 1] = p
				end
			elseif (self.riders[p] or -1) > now - 0.2 and not IsValid(p:GetGroundEntity()) and not p:IsOnGround() and p:GetVelocity().z <= 60 and supported(self, p) then
				riders[#riders + 1] = p
			end
		end
	end
	local up = delta.z > 0
	if up then
		for _, p in ipairs(riders) do p:SetPos(p:GetPos() + delta) end
	end
	self:SetPos(pos)
	local phys = self:GetPhysicsObject()
	if IsValid(phys) then
		phys:SetPos(pos)
		phys:SetAngles(self:GetAngles())
	end
	if not up then
		for _, p in ipairs(riders) do p:SetPos(p:GetPos() + delta) end
	end
	local set = {}
	local only = function(e) return e == self end
	for _, p in ipairs(riders) do
		-- A rider who has sunk into the mover is put back on top of it. (A fast platform, q3dm19: placed by
		-- hand it can move into his feet before he counts as standing on it, and inside one of its pieces
		-- nothing stops him any more, so he fell slowly through it.)
		local q = p:GetPos()
		local down = util.TraceHull({ start = q + Vector(0, 0, CLEAR), endpos = q, mins = p:OBBMins(), maxs = p:OBBMaxs(), filter = only, ignoreworld = true, mask = MASK_PLAYERSOLID })
		if down.Hit and not down.StartSolid and down.HitPos.z > q.z + 0.1 then p:SetPos(down.HitPos) end
		p:SetGroundEntity(self)
		self.riders[p] = now
		set[p] = true
	end
	if self.class == "func_plat" or self.class == "func_bobbing" then squeeze(self, delta, set) end
end

local function moveDir(e)
	local a = tonumber(e.angle)
	if not a and e.angles then
		local _, yaw = Q3MAP.ParseVec(e.angles)
		a = yaw
	end
	a = a or 0
	if a == -1 then return Vector(0, 0, 1) end
	if a == -2 then return Vector(0, 0, -1) end
	return Vector(math.cos(math.rad(a)), math.sin(math.rad(a)), 0)
end

function ENT:Initialize()
	self:SetModel(Q3MAP.PieceModel())
	self:DrawShadow(false)
	self:SetNoDraw(true)
	self.q3ready = self:InitCollision()
	local w = Q3MAP.World
	local m = w and w.movers and w.movers[self:GetChunk()]
	if not m then return end
	self.mover, self.rest = m, self:GetPos()
	local e, S = m.ent, w.scale
	local mn, mx = m.model.mins, m.model.maxs
	self.class = m.class
	if m.class == "func_door" or m.class == "func_plat" or m.class == "func_button" then
		local button = m.class == "func_button"
		local dir = m.class == "func_plat" and Vector(0, 0, -1) or moveDir(e)
		local size = Vector(mx[1] - mn[1], mx[2] - mn[2], mx[3] - mn[3])
		local dist = math.abs(dir.x) * size.x + math.abs(dir.y) * size.y + math.abs(dir.z) * size.z - (tonumber(e.lip) or (button and 4 or 8))
		if m.class == "func_plat" and tonumber(e.height) then dist = tonumber(e.height) end
		self.travel = dir * math.max(dist, 0) * S
		self.speed = (tonumber(e.speed) or (m.class == "func_plat" and 200 or (button and 40 or 400))) * S
		self.wait = tonumber(e.wait) or ((button or m.class == "func_plat") and 1 or 2)
		self.frac, self.lastTouch = 0, -100
		-- where standing opens it: the model's box, grown sideways (Think_SpawnNewDoorTrigger); a button is touched
		self.boxMins = Q3MAP.ToWorld(w, mn[1], mn[2], mn[3]) + m.offset
		self.boxMaxs = Q3MAP.ToWorld(w, mx[1], mx[2], mx[3]) + m.offset
		local grow = button and 2 or 100 * S
		self.trigMins = self.boxMins - Vector(grow, grow, button and 2 or 8)
		self.trigMaxs = self.boxMaxs + Vector(grow, grow, button and 2 or 8)
		if m.class == "func_plat" then
			-- SP_func_plat: built at the top, it rests at the bottom (travel = the way down, frac 1 = at rest) and
			-- comes up for whoever stands in the trigger on top of the lowered plat (SpawnPlatTrigger: its box
			-- inset by 33 units, 8 high), then goes back down
			local inset = 33 * S
			local a = Vector(self.boxMins.x + inset, self.boxMins.y + inset, self.boxMaxs.z) + self.travel
			local b = Vector(self.boxMaxs.x - inset, self.boxMaxs.y - inset, self.boxMaxs.z + 8 * S) + self.travel
			if a.x >= b.x then local mid = (self.boxMins.x + self.boxMaxs.x) / 2 a.x, b.x = mid - 1, mid + 1 end
			if a.y >= b.y then local mid = (self.boxMins.y + self.boxMaxs.y) / 2 a.y, b.y = mid - 1, mid + 1 end
			self.trigMins, self.trigMaxs = a, b
		end
		self.team = e.team
		self.targetname, self.target = e.targetname, e.target
		local flags = tonumber(e.spawnflags) or 0
		if m.class == "func_door" then
			-- (a targeted door has no trigger of its own: only what fires it moves it)
			self.targeted = e.targetname ~= nil
			self.dmg = tonumber(e.dmg) or 2
			self.crusher = bit.band(flags, 4) ~= 0
		elseif button then
			self.shoot = (tonumber(e.health) or 0) > 0
			-- (health: weapons that only hurt what is alive, like the NPC pack's rockets on a direct hit, count it
			-- as a target. It never goes down: any damage presses the button.)
			if self.shoot then
				self:SetMaxHealth(1000000)
				self:SetHealth(1000000)
			end
		end
	elseif m.class == "func_bobbing" then
		local flags = tonumber(e.spawnflags) or 0
		local axis = bit.band(flags, 1) ~= 0 and Vector(1, 0, 0) or (bit.band(flags, 2) ~= 0 and Vector(0, 1, 0) or Vector(0, 0, 1))
		self.bob = axis * (tonumber(e.height) or 32) * S
		self.period = tonumber(e.speed) or 4
		self.phase = tonumber(e.phase) or 0
	elseif m.class == "func_rotating" then
		local flags = tonumber(e.spawnflags) or 0
		self.spin = tonumber(e.speed) or 100
		self.spinAxis = bit.band(flags, 4) ~= 0 and "r" or (bit.band(flags, 8) ~= 0 and "p" or "y")
	elseif m.class == "func_pendulum" then
		local length = math.max(math.abs(mn[3]), 8)
		self.swing = tonumber(e.speed) or 30
		self.freq = 1 / (math.pi * 2) * math.sqrt(800 / (3 * length))
		self.phase = tonumber(e.phase) or 0
	end
	self:NextThink(CurTime())
end

function ENT:UpdateTransmitState() return TRANSMIT_ALWAYS end

local function someoneIn(mins, maxs)
	for _, e in ipairs(ents.FindInBox(mins, maxs)) do
		if (e:IsPlayer() and e:Alive()) or (Q3NPC.IsBot(e) and not e:GetDead()) then return true end
	end
	return false
end

-- shooter_grenade / _rocket / _plasma (Use_Shooter): fires at its target (or along its angle), spread by "random"
-- degrees; the NPC pack's missiles, owned by nobody (MOD_GRENADE from the world)
local SHOOTER_WEAPON = { shooter_grenade = "grenadelauncher", shooter_rocket = "rocketlauncher", shooter_plasma = "plasmagun" }
function Q3MAP.Shoot(w, e)
	if not Q3NPC.FireMissile or not Q3NPC.Weapons then return end
	local key = SHOOTER_WEAPON[e.classname]
	local wdef
	for _, d in pairs(Q3NPC.Weapons) do
		if istable(d) and d.key == key then wdef = d break end
	end
	if not wdef then return end
	local from = Q3MAP.ToWorld(w, Q3MAP.ParseVec(e.origin))
	local dir
	if e.target then
		for _, t in ipairs(w.bsp.entities) do
			if t.targetname == e.target and t.origin then
				dir = Q3MAP.ToWorld(w, Q3MAP.ParseVec(t.origin)) - from
				break
			end
		end
	end
	dir = (dir and dir:LengthSqr() > 0) and dir:GetNormalized() or moveDir(e)
	-- (InitShooter: random = sin(random degrees); Use_Shooter: crandom() of it along up and right)
	local r = math.sin(math.rad(tonumber(e.random) or 0))
	if r > 0 then
		local ang = dir:Angle()
		dir = dir + ang:Up() * math.Rand(-1, 1) * r + ang:Right() * math.Rand(-1, 1) * r
		dir:Normalize()
	end
	-- (the pack adds a player's grenade lift, forward[2] += 0.2 of weapon_grenadelauncher_fire; fire_grenade from
	-- a shooter has none: taken off again)
	if key == "grenadelauncher" then dir = dir - Vector(0, 0, 0.2) end
	Q3NPC.FireMissile(nil, wdef, from, dir)
end

-- target_print: the message in the middle of the screen, of the activator only with spawnflags 4 (private)
function Q3MAP.TargetPrint(e, activator)
	local msg = e.message
	if not msg then return end
	local flags = tonumber(e.spawnflags) or 0
	if bit.band(flags, 4) ~= 0 then
		if IsValid(activator) and activator:IsPlayer() then activator:PrintMessage(HUD_PRINTCENTER, msg) end
	else
		PrintMessage(HUD_PRINTCENTER, msg)
	end
end

-- target_remove_powerups: the activator loses every powerup (the bottom of a death pit)
function Q3MAP.RemovePowerups(ent)
	if not IsValid(ent) or not Q3NPC.Powerups then return end
	if ent:IsPlayer() then
		for _, pw in ipairs(Q3NPC.Powerups) do
			ent[pw.nw] = 0
			ent:SetNW2Float(pw.nw, 0)
		end
	elseif Q3NPC.IsBot(ent) and istable(ent.powerups) then
		for _, pw in ipairs(Q3NPC.Powerups) do
			ent.powerups[pw.key] = nil
			local set = pw.flag and ent["Set" .. pw.flag]
			if isfunction(set) then set(ent, false) end
		end
		if isfunction(ent.UpdateSpeed) then ent:UpdateSpeed() end
	end
end

-- G_UseTargets: everything named `name` is used. Movers move, relays and delays pass it on.
function Q3MAP.FireTargets(name, activator, depth)
	local w = Q3MAP.World
	depth = depth or 0
	if not name or not w or depth > 8 then return end
	for _, m in ipairs(ents.FindByClass("q3map_mover")) do
		if m.targetname == name and m.Trigger then m:Trigger(activator) end
	end
	if Q3MAP.ToggleTimers then Q3MAP.ToggleTimers(name) end
	for index, e in ipairs(w.bsp.entities) do
		if e.targetname == name and e.classname == "target_speaker" then
			if Q3MAP.SpeakerUse then Q3MAP.SpeakerUse(w, index, activator) end
		elseif e.targetname == name and not e.target then
			if e.classname == "target_print" then
				Q3MAP.TargetPrint(e, activator)
			elseif e.classname == "target_remove_powerups" then
				Q3MAP.RemovePowerups(activator)
			elseif e.classname == "shooter_grenade" or e.classname == "shooter_rocket" or e.classname == "shooter_plasma" then
				Q3MAP.Shoot(w, e)
			end
		elseif e.targetname == name and e.target then
			if e.classname == "shooter_grenade" or e.classname == "shooter_rocket" or e.classname == "shooter_plasma" then
				Q3MAP.Shoot(w, e)
			elseif e.classname == "target_give" then
				-- the activator gets every item this points at (items with a targetname are not in the world)
				if IsValid(activator) and Q3NPC.GiveItem and Q3MAP.ItemClass then
					for _, it in ipairs(w.bsp.entities) do
						local ic = it.targetname == e.target and it.classname and Q3MAP.ItemClass(it.classname)
						if ic then Q3NPC.GiveItem(activator, ic) end
					end
				end
			elseif e.classname == "target_relay" then
				Q3MAP.FireTargets(e.target, activator, depth + 1)
			elseif e.classname == "target_delay" then
				local serial = w.serial
				timer.Simple(tonumber(e.wait) or 1, function()
					if Q3MAP.World and Q3MAP.World.serial == serial then Q3MAP.FireTargets(e.target, activator, depth + 1) end
				end)
			end
		end
	end
end

-- used by a target (a button): go to the other end, wait, come back
function ENT:Trigger()
	local c = self.class
	if c ~= "func_door" and c ~= "func_plat" then return end
	self.lastTouch = CurTime()
	if self.team then Q3MAP.DoorTeams[self.team] = self.lastTouch end
end

function ENT:Press(activator)
	if self.class ~= "func_button" or (self.frac or 0) > 0 or CurTime() - self.lastTouch < self.wait then return end
	self.lastTouch = CurTime()
	Q3MAP.FireTargets(self.target, activator)
end

function ENT:OnTakeDamage(dmg)
	if self.class == "func_button" and self.shoot and dmg:GetDamage() > 0 then self:Press(dmg:GetAttacker()) end
end

-- things that hit without dealing damage through the damage system (a combine ball, a thrown prop) press a
-- shootable button too
function ENT:PhysicsCollide(data)
	if self.class ~= "func_button" or not self.shoot then return end
	local other = data.HitEntity
	if not IsValid(other) or other.IsQ3MapPiece or (data.Speed or 0) < 100 then return end
	local owner = other.GetOwner and other:GetOwner()
	self:Press(IsValid(owner) and owner or other)
end

-- an explosion next to a shootable button presses it (splash damage of the NPC pack's rockets does not reach an
-- entity that is itself part of the map's collision: its line-of-sight check stops at the button)
hook.Add("EntityRemoved", "q3map_button_splash", function(ent)
	if not ent.exploded or ent:GetClass() ~= "q3npc_missile" then return end
	local pos = ent:GetPos()
	local radius = (ent.SplashRadius or 0)
	if radius <= 0 then return end
	for _, m in ipairs(ents.FindByClass("q3map_mover")) do
		if m.class == "func_button" and m.shoot and m:NearestPoint(pos):Distance(pos) < radius then
			m:Press(IsValid(ent.Attacker) and ent.Attacker or nil)
		end
	end
end)

-- Blocked_Door: what is in the way of a moving door is hurt; a crusher keeps going, any other door turns back
local function crush(self, opening)
	local off = self.travel * self.frac
	local pad = Vector(2, 2, 2)
	local now = CurTime()
	local dir = self.travel:GetNormalized() * (opening and 1 or -1)
	for _, e in ipairs(ents.FindInBox(self.boxMins + off + pad, self.boxMaxs + off - pad)) do
		if (e:IsPlayer() and e:Alive()) or (Q3NPC.IsBot(e) and not e:GetDead()) or Q3MAP.IsOtherNPC(e) then
			if self.crusher or now >= (self.nextHurt or 0) then
				self.nextHurt = now + 0.5
				Q3MAP.Hurt(e, self.dmg, DMG_CRUSH, self, dir)
			end
			if not self.crusher then
				if opening then
					self.lastTouch = -100
					if self.team then Q3MAP.DoorTeams[self.team] = -100 end
				else
					self.lastTouch = now
					if self.team then Q3MAP.DoorTeams[self.team] = now end
				end
			end
		end
	end
end

function ENT:Think()
	local now = CurTime()
	self:NextThink(now)
	if not self.mover then return true end
	local c = self.class
	if c == "func_door" or c == "func_plat" or c == "func_button" then
		if not self.targeted and not self.shoot and now > (self.nextCheck or 0) then
			self.nextCheck = now + 0.1
			local hit = someoneIn(self.trigMins, self.trigMaxs)
			if not hit and c == "func_plat" and self.frac < 1 then
				-- (Touch_Plat: whoever is on a raised plat keeps it up)
				local off = self.travel * self.frac
				hit = someoneIn(Vector(self.boxMins.x, self.boxMins.y, self.boxMaxs.z) + off, self.boxMaxs + off + Vector(0, 0, 8))
			end
			if hit then
				if c == "func_button" then
					self:Press()
				else
					self.lastTouch = now
					if self.team then Q3MAP.DoorTeams[self.team] = now end
				end
			end
		end
		local touched = math.max(self.lastTouch, self.team and Q3MAP.DoorTeams[self.team] or -100)
		local open = now - touched < self.wait
		local len = self.travel:Length()
		local step = len > 0 and self.speed * FrameTime() / len or 1
		local f = self.frac
		-- (a plat is the other way round: used, it goes to its built position)
		if c == "func_plat" then open = not open end
		f = open and math.min(1, f + step) or math.max(0, f - step)
		if f ~= self.frac then
			-- (sound1to2 / sound2to1 as it leaves an end, soundPos1 / soundPos2 as it arrives: SP_func_door
			-- dr1_strt / dr1_end, SP_func_plat pt1_strt / pt1_end, SP_func_button butn2 when pressed)
			local leaving = self.frac == 0 or self.frac == 1
			self.frac = f
			moveTo(self, self.rest + self.travel * f)
			if c == "func_door" then crush(self, open) end
			local snd = MOVER_SOUNDS[c]
			if snd then
				local path = leaving and snd[1] or ((f == 0 or f == 1) and snd[2])
				path = path and Q3MAP.SoundPath and Q3MAP.SoundPath(path)
				if path then self:EmitSound(path, 75, 100, 1, CHAN_AUTO) end
			end
		end
	elseif c == "func_bobbing" then
		-- (BG_EvaluateTrajectory TR_SINE: trTime = period * phase is taken off the time)
		moveTo(self, self.rest + self.bob * math.sin((now / self.period - self.phase) * math.pi * 2))
	elseif c == "func_rotating" then
		local a = (now * self.spin) % 360
		local old = self:GetAngles()
		local new = self.spinAxis == "y" and Angle(0, a, 0) or (self.spinAxis == "p" and Angle(a, 0, 0) or Angle(0, 0, a))
		self:SetAngles(new)
		movePhysics(self)
		rotPush(self, old, new, false)
	elseif c == "func_pendulum" then
		local old = self:GetAngles()
		local new = Angle(0, 0, math.sin((now * self.freq - self.phase) * math.pi * 2) * self.swing)
		self:SetAngles(new)
		movePhysics(self)
		rotPush(self, old, new, true)
	end
	return true
end

-- ---- stepping off a mover ----
-- Source adds the velocity of the ground entity to whoever leaves it, and a mover that is placed by hand (SetPos
-- every tick, above) does not have a velocity that means anything: walking off a platform or an elevator threw the
-- rider across the map. Quake III has no such thing (a body keeps its own velocity). So: what a body does while it
-- stands on a mover is noted, and the first tick it is off, its velocity is put back to that (players, the NPC
-- pack's bots and the other addons' / the game's NPCs alike). Horizontal speed may not grow beyond what it had
-- (+ the air control of a tick); vertical only by the jump (a jump from an elevator is the player's own).
local riding = setmetatable({}, { __mode = "k" })
local watch = setmetatable({}, { __mode = "k" })
local cand, nextCand = {}, 0
Q3MAP.MoverLeaveFixes = Q3MAP.MoverLeaveFixes or 0

local function bodyVel(e)
	if e.loco and not e:IsPlayer() then return e.loco:GetVelocity() end
	return e:GetVelocity()
end
local function setBodyVel(e, v)
	if e:IsPlayer() then e:SetVelocity(v - e:GetVelocity()) -- (a player's SetVelocity adds)
	elseif e.loco then e.loco:SetVelocity(v)
	else e:SetVelocity(v) end
end

hook.Add("Tick", "q3map_mover_leave", function()
	local w = Q3MAP.World
	if not w or not w.ready or not w.movers or #w.movers == 0 then return end
	local now = CurTime()
	if now > nextCand then
		nextCand = now + 0.5
		cand = {}
		for _, p in ipairs(player.GetAll()) do cand[#cand + 1] = p end
		for _, e in ipairs(ents.FindByClass("q3npc_bot*")) do
			if Q3NPC.IsBot(e) then cand[#cand + 1] = e end
		end
		for _, e in ipairs(ents.GetAll()) do
			if Q3MAP.IsOtherNPC(e) then cand[#cand + 1] = e end
		end
	end
	for i = 1, #cand do
		local e = cand[i]
		if IsValid(e) then
			local g = e:GetGroundEntity()
			local v = bodyVel(e)
			if IsValid(g) and g:GetClass() == "q3map_mover" and supported(g, e) then
				local r = riding[e]
				if not r then
					r = {}
					riding[e] = r
				end
				-- Whoever stands on a mover is held there by hand (SetGroundEntity each move), so the engine never lands him:
				-- gravity piled up -2000 and more on his velocity (and sideways up to 3500) while he rode, and the whole
				-- of it was let go when he stepped off. A rider's own velocity is small: no falling, no more up than a
				-- jump, no more sideways than he can run.
				local zMax = e:IsPlayer() and (e:GetJumpPower() + 50) or 300
				local hMax = e:IsPlayer() and (math.max(e:GetRunSpeed(), e:GetMaxSpeed(), 250) * 1.3) or 700
				local h = math.sqrt(v.x * v.x + v.y * v.y)
				local nx, ny, nz = v.x, v.y, math.Clamp(v.z, 0, zMax)
				if h > hMax then nx, ny = v.x * hMax / h, v.y * hMax / h end
				if nx ~= v.x or ny ~= v.y or nz ~= v.z then
					setBodyVel(e, Vector(nx, ny, nz))
					Q3MAP.MoverLeaveFixes = Q3MAP.MoverLeaveFixes + 1
				end
				r.vx, r.vy, r.vz, r.t = nx, ny, nz, now
			else
				local r = riding[e]
				if r then
					riding[e] = nil
					if now - r.t < 0.25 then
						local h, h0 = math.sqrt(v.x * v.x + v.y * v.y), math.sqrt(r.vx * r.vx + r.vy * r.vy)
						local cap = h0 + 40
						local zHi = r.vz + ((e:IsPlayer() and e:KeyDown(IN_JUMP)) and e:GetJumpPower() or 0) + 20
						local zLo = r.vz - 40
						local nx, ny, nz = v.x, v.y, math.Clamp(v.z, zLo, zHi)
						if h > cap and h > 0 then nx, ny = v.x * cap / h, v.y * cap / h end
						if nx ~= v.x or ny ~= v.y or nz ~= v.z then
							setBodyVel(e, Vector(nx, ny, nz))
							Q3MAP.MoverLeaveFixes = Q3MAP.MoverLeaveFixes + 1
						end
						-- (the next second: Source's base velocity of the ground entity stays on a body that is in the air
						-- and is added to every move; it is zeroed, and the speed kept to what the body had)
						watch[e] = { untilT = now + 1, cap = cap, zHi = zHi, n = 0 }
					end
				end
			end
			local wt = watch[e]
			if wt then
				if now > wt.untilT or (IsValid(g) and g:GetClass() == "q3map_mover") then
					watch[e] = nil
				else
					local b = e:GetBaseVelocity()
					local wv = bodyVel(e)
					local h = math.sqrt(wv.x * wv.x + wv.y * wv.y)
					local nz = math.min(wv.z, wt.zHi)
					if (h > wt.cap + 60 and h > 0) or nz ~= wv.z then
						local k = (h > wt.cap + 60) and (wt.cap + 60) / h or 1
						setBodyVel(e, Vector(wv.x * k, wv.y * k, nz))
						Q3MAP.MoverLeaveFixes = Q3MAP.MoverLeaveFixes + 1
					end
					wt.n = wt.n + 1
				end
			end
		end
	end
end)
