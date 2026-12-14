-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III Mount (server): loads a map into the host map: collision entities, spawn points, items, jump pads,
-- teleporters and hurt triggers. Everything Quake III that is not map geometry comes from the NPC pack (Q3NPC):
-- pickups, pad throws, teleports, sounds, bots. This addon is an expansion of that pack and needs it.

util.AddNetworkString("q3map_request")
util.AddNetworkString("q3map_notify")

Q3MAP.Serial = Q3MAP.Serial or 0
Q3MAP.Spawned = Q3MAP.Spawned or {}      -- entities we created for the current map

local function notify(ply, msg)
	print("[Q3 Maps] " .. msg)
	net.Start("q3map_notify")
	net.WriteString(msg)
	if IsValid(ply) then net.Send(ply) else net.Broadcast() end
end
Q3MAP.Notify = notify

local function track(ent)
	Q3MAP.Spawned[#Q3MAP.Spawned + 1] = ent
	return ent
end

-- ---- Quake III entities ----
local AMMO_WEAPON = { bullets = "machinegun", shells = "shotgun", grenades = "grenadelauncher", rockets = "rocketlauncher",
	lightning = "lightning", slugs = "railgun", cells = "plasmagun", bfg = "bfg10k" }
-- Quake III weapon names the NPC pack keys differently (its Q3NPC.Weapons keys: the BFG is "bfg10k"; before this
-- the BFG and its ammo were never on any map)
local WEAPON_KEY = { bfg = "bfg10k" }

-- Quake III classname -> the NPC addon's pickup class, or nil
local function itemClass(classname)
	local key
	local kind, rest = string.match(classname, "^(%a+)_(.+)$")
	if kind == "weapon" then key = "weapon_" .. (WEAPON_KEY[rest] or rest)
	elseif kind == "ammo" then key = AMMO_WEAPON[rest] and ("ammo_" .. AMMO_WEAPON[rest])
	elseif kind == "item" then key = rest
	elseif kind == "holdable" then key = "holdable_" .. rest end
	if not key then return nil end
	local class = "q3npc_item_" .. key
	if scripted_ents.GetStored(class) then return class end
	return nil
end

Q3MAP.ItemClass = itemClass

local function entOrigin(world, e)
	local x, y, z = Q3MAP.ParseVec(e.origin)
	return Q3MAP.ToWorld(world, x, y, z), x, y, z
end
-- where a player stands on a spawn point: 24 units under the point, lifted out of the floor where the map put
-- the point too low for a Garry's Mod player (sh_geom.lua SpawnLift)
local function spawnPos(world, e)
	local pos, x, y, z = entOrigin(world, e)
	local S = world.scale
	local lift = Q3MAP.SpawnLift(world.bsp, x, y, z - 24 + 2 / S, 16 / S, 72 / S)
	if lift > 0 then world.liftedSpawns = (world.liftedSpawns or 0) + 1 end
	return pos + Vector(0, 0, -24 * S + 2 + lift * S)
end

-- Quake III bursts a body whose health goes to -40 or lower (GIB_HEALTH). What the map itself kills that hard
-- (a crusher, the void's trigger_hurt) is gibbed: bots through the NPC pack's own Gib, players (with the NPC
-- pack's Quake III movement on) by swapping the ragdoll for its gibs.
-- npcs that are not the NPC pack's bots: Half-Life 2's, VJ Base's and other scripted or NextBot ones
function Q3MAP.IsOtherNPC(e)
	return IsValid(e) and (e:IsNPC() or e:IsNextBot()) and not Q3NPC.IsBot(e) and e:Health() > 0
end

function Q3MAP.Hurt(ent, amount, dmgType, attacker, dir)
	local gib = ent:Health() - amount <= -40
	if gib and ent:IsPlayer() then ent.Q3MapGib = CurTime() + 0.3 end
	if gib and Q3MAP.IsOtherNPC(ent) then
		-- such an npc would leave a ragdoll: it is taken out here, counted as a kill, and bursts like a bot
		local pos = ent:WorldSpaceCenter()
		local killer = IsValid(attacker) and attacker or game.GetWorld()
		hook.Run("OnNPCKilled", ent, killer, killer)
		ent:Remove()
		Q3NPC.FXGibs(pos, Vector(0, 0, 0))
		return
	end
	if Q3NPC.IsBot(ent) or IsValid(attacker) then
		Q3NPC.Damage(ent, attacker, attacker, amount, dmgType, dir)
	else
		local d = DamageInfo()
		d:SetDamage(amount)
		d:SetDamageType(dmgType)
		d:SetAttacker(game.GetWorld())
		d:SetInflictor(game.GetWorld())
		ent:TakeDamageInfo(d)
	end
	if gib and IsValid(ent) and Q3NPC.IsBot(ent) and ent.GetDead and ent:GetDead() and ent.Gib and not ent:GetGibbed() then ent:Gib() end
end
hook.Add("PlayerDeath", "q3map_gib", function(ply)
	local t = ply.Q3MapGib
	ply.Q3MapGib = nil
	-- (every player: with or without the NPC pack's Quake III movement)
	if not t or t < CurTime() then return end
	Q3NPC.FXGibs(ply:GetPos() + Vector(0, 0, Q3NPC.ORIGIN_Z or 28), Vector(0, 0, 0))
	timer.Simple(0, function()
		local rag = IsValid(ply) and ply:GetRagdollEntity()
		if IsValid(rag) then rag:Remove() end
	end)
end)

local function entYaw(e)
	if e.angle then return tonumber(e.angle) or 0 end
	if e.angles then
		local _, yaw = Q3MAP.ParseVec(e.angles)
		return yaw
	end
	return 0
end

local function buildEntities(world)
	local bsp, S = world.bsp, world.scale
	local targets = {}
	for _, e in ipairs(bsp.entities) do
		if e.targetname then
			targets[e.targetname] = targets[e.targetname] or {}
			table.insert(targets[e.targetname], e)
		end
	end
	world.spawns, world.triggers, world.itemCount, world.skipped = {}, {}, 0, {}
	world.teamSpawns = { [2] = {}, [3] = {} }
	local feet = Vector(0, 0, -24 * S + 2) -- Quake III origins sit 24 units above the feet
	for _, e in ipairs(bsp.entities) do
		local class = e.classname or ""
		if class == "info_player_deathmatch" or class == "info_player_start" then
			-- (target: what a player gets or sets off by spawning here, usually a target_give with a weapon)
			local sp = { pos = spawnPos(world, e), ang = Angle(0, entYaw(e), 0), target = e.target }
			world.spawns[#world.spawns + 1] = sp
			-- a real spawn entity too: the game mode and the Quake III NPCs addon look for these
			local pe = ents.Create("info_player_deathmatch")
			if IsValid(pe) then
				pe:SetPos(sp.pos)
				pe:SetAngles(sp.ang)
				pe:Spawn()
				track(pe)
			end
		elseif string.find(string.lower(class), "^team_ctf_%a+spawn$") or string.find(string.lower(class), "^team_ctf_%a+player$") then
			-- CTF team spawn points for the NPC pack: world.teamSpawns[2] = red, [3] = blue (its team numbers)
			local team = string.find(string.lower(class), "red", 1, true) and 2 or 3
			world.teamSpawns[team][#world.teamSpawns[team] + 1] = { pos = spawnPos(world, e), ang = Angle(0, entYaw(e), 0),
				initial = string.find(string.lower(class), "player$") ~= nil, target = e.target }
		elseif string.sub(class, 1, 8) == "trigger_" and e.model and string.sub(e.model, 1, 1) == "*" then
			local model = bsp.models[tonumber(string.sub(e.model, 2)) or -1]
			if model and (class == "trigger_push" or class == "trigger_teleport" or class == "trigger_hurt" or (class == "trigger_multiple" and e.target)) then
				local t = { class = class, model = model, ent = e }
				local dest = e.target and targets[e.target] and targets[e.target][1]
				if dest then
					t.destPos = entOrigin(world, dest)
					t.destAng = Angle(0, entYaw(dest), 0)
					if class == "trigger_teleport" then
						-- where the feet land: 24 units under the exit point (TeleportPlayer), lifted out of the floor
						-- where the map put the point too low for a Garry's Mod player. Quake III's collision lets a
						-- box that starts a little inside a brush move out of it; Source's leaves it stuck there
						-- (q3tourney2's exit). The same lift as the spawn points (spawnPos).
						t.destFeet = spawnPos(world, dest)
					end
				end
				local mn, mx = model.mins, model.maxs
				t.center = Q3MAP.ToWorld(world, (mn[1] + mx[1]) * 0.5, (mn[2] + mx[2]) * 0.5, (mn[3] + mx[3]) * 0.5)
				t.dmg = tonumber(e.dmg) or 5
				t.slow = bit.band(tonumber(e.spawnflags) or 0, 16) ~= 0
				if class == "trigger_multiple" then
					-- touched: fires its targets (doors, target_give...), then waits
					t.wait = math.max(tonumber(e.wait) or 0.5, 0.1)
					t.random = math.min(math.max(tonumber(e.random) or 0, 0), t.wait - 0.05) -- (multi_trigger: wait + crandom() * random)
					world.triggers[#world.triggers + 1] = t
				elseif class == "trigger_hurt" or t.destPos then
					world.triggers[#world.triggers + 1] = t
					if class ~= "trigger_hurt" then
						-- tell the NPC pack's bots about it (they plan over Q3NPC.JumpPads: GetPos + LandPos)
						t.top = Vector(t.center.x, t.center.y, Q3MAP.ToWorld(world, 0, 0, mx[3]).z)
						local marker = ents.Create("q3map_trigger")
						if IsValid(marker) then
							marker:SetPos(t.top)
							marker:Spawn()
							if class == "trigger_push" then
								local g = 800 * S
								marker.LandPos = Q3NPC.JumpPadArc(t.top + Vector(0, 0, 8), Q3NPC.JumpPadVelocity(t.center, t.destPos, g), g, { marker })
							else
								marker.LandPos = t.destPos + feet
							end
							track(marker)
						end
					end
				end
			end
		else
			local ic = itemClass(class)
			if ic and e.targetname then
				-- an item with a targetname is not in the world (FinishSpawningItem): it is what a target_give
				-- hands to whoever triggers it. (q3ctf4's shotgun and ammo hung in the air next to a launch pad.)
				world.givenItems = (world.givenItems or 0) + 1
			elseif ic then
				local ent = ents.Create(ic)
				if IsValid(ent) then
					-- spawnflags 1 (suspended): stays where the map put it; the others drop to the floor
					if bit.band(tonumber(e.spawnflags) or 0, 1) ~= 0 then ent.Q3Suspended = true end
					ent:SetPos(entOrigin(world, e))
					ent:Spawn()
					ent:Activate()
					ent.Q3MapItem = true
					track(ent)
					world.itemCount = world.itemCount + 1
				end
			elseif string.find(class, "^weapon_") or string.find(class, "^ammo_") or string.find(class, "^item_") or string.find(class, "^holdable_") then
				world.skipped[class] = (world.skipped[class] or 0) + 1
			end
		end
		Q3MAP.Breath()
	end
end

-- A physics object that is frozen while its entity spawns stops players and traces but not physics props:
-- crates and barrels fell through the map's floor on the server (and seemed to bounce, the client holding them
-- up). Letting it move for an instant after the spawn puts it into the physics world properly.
local function settle(ent)
	local phys = ent:GetPhysicsObject()
	if not IsValid(phys) then return end
	phys:EnableMotion(true)
	phys:Wake()
	phys:EnableMotion(false)
end

local function spawnMovers(world)
	-- (world.moverByModel[BSP model number] = its q3map_mover entity: the NPC pack's bots ride platforms by it)
	world.moverByModel = {}
	for id, m in ipairs(world.movers or {}) do
		local ent = ents.Create("q3map_mover")
		world.moverByModel[m.modelIndex] = ent
		ent:SetPos(world.moverChunks[id].center)
		ent:SetChunk(id)
		ent:SetSerial(world.serial)
		ent:Spawn()
		ent:Activate()
		settle(ent)
		track(ent)
	end
end

-- Capture the Flag: the map's flag spots get the NPC pack's flags (q3npc_flag_red / _blue), which carry its whole
-- CTF game: pickup, capture, return, scores, bot roles
local FLAG_CLASS = { team_ctf_redflag = "q3npc_flag_red", team_ctf_blueflag = "q3npc_flag_blue" }
local function spawnFlags(world)
	world.flags = 0
	for _, e in ipairs(world.bsp.entities) do
		local class = FLAG_CLASS[string.lower(e.classname or "")]
		if class and scripted_ents.GetStored(class) then
			local x, y, z = Q3MAP.ParseVec(e.origin)
			local pos = Q3MAP.ToWorld(world, x, y, z)
			-- FinishSpawningItem: the item's 30 unit box falls from the spot's origin (the box centre is the origin,
			-- so its feet start 15 units below it) until it rests on the map's solid brushes. A thin line trace
			-- from just above the origin slipped past gratings / thin floors and put ctfcorel's red flag below its hut.
			local S = world.scale
			local tr = util.TraceHull({ start = pos - Vector(0, 0, 15 * S), endpos = pos - Vector(0, 0, (15 + 512) * S),
				mins = Vector(-15 * S, -15 * S, 0), maxs = Vector(15 * S, 15 * S, 30 * S), mask = MASK_SOLID_BRUSHONLY })
			local base = (tr.Hit and not tr.StartSolid) and (tr.HitPos + Vector(0, 0, 1)) or (pos - Vector(0, 0, 15 * S))
			local f = ents.Create(class)
			if IsValid(f) then
				f:SetPos(base)
				f.BasePos, f.BaseAng = base, Angle(0, tonumber(e.angle) or 0, 0)
				f:Spawn()
				f:Activate()
				track(f)
				world.flags = world.flags + 1
			end
		end
	end
end

-- Quake III's own bot route data (maps/<name>.aas): every reachability in host map coordinates, for the nav mesh
-- and for the NPC pack's bots (world.reach = { { type = "jump", from = Vector, to = Vector, time = n } ... })
local function loadReachabilities(world)
	world.reach, world.camps = {}, {}
	for _, e in ipairs(world.bsp.entities) do
		if e.classname == "info_camp" then
			local x, y, z = Q3MAP.ParseVec(e.origin)
			world.camps[#world.camps + 1] = { pos = Q3MAP.ToWorld(world, x, y, z), ang = Angle(0, tonumber(e.angle) or 0, 0) }
		end
	end
	local data = Q3MAP.FS.Read("maps/" .. world.name .. ".aas")
	local aas = data and Q3MAP.ParseAAS(data)
	if not aas then return end
	world.aasReach = aas.reach
	-- the area graph for a route search: world.aas.areas[n] = { center / mins / maxs (Quake III units), flags
	-- (1 = grounded), contents, cluster, reach = { indices into world.reach } }; Q3MAP.AreaAt(world, pos) finds
	-- the area of a host-map position
	world.aas = aas
	for i, r in ipairs(aas.reach) do
		world.reach[i] = { type = Q3MAP.TRAVEL_NAMES[r.type] or tostring(r.type), time = r.time, fromArea = r.fromArea, toArea = r.toArea, face = r.face, edge = r.edge,
			from = Q3MAP.ToWorld(world, r.sx, r.sy, r.sz), to = Q3MAP.ToWorld(world, r.ex, r.ey, r.ez) }
		if i % 500 == 0 then Q3MAP.Breath() end
	end
end

-- AAS area number of a host-map position (feet of a player / bot, or any point); 0 when it is in no area
function Q3MAP.AreaAt(world, pos, isFeet)
	if not world or not world.aas then return 0 end
	local x, y, z = Q3MAP.ToQ3(world, pos)
	return Q3MAP.AASFindArea(world.aas, x, y, isFeet == false and z or z + 24)
end

local function spawnChunks(world)
	for id in ipairs(world.chunks) do
		local ent = ents.Create("q3map_brush")
		ent:SetPos(world.chunks[id].center)
		ent:SetChunk(id)
		ent:SetSerial(world.serial)
		ent:Spawn()
		ent:Activate()
		settle(ent)
		track(ent)
		Q3MAP.Breath()
	end
end

-- ---- spawning players in the map ----
-- The spawn points a team may use (SelectCTFSpawnPoint, g_team.c): on a CTF map a red / blue player starts the match
-- on the team_CTF_*player points and returns after every death on the team_CTF_*spawn ones, never on the other
-- team's. Anyone else (and a map without team points) uses the deathmatch points.
-- first = the player's first spawn of this map. Returns the list and whether it is a team's.
function Q3MAP.SpawnPointsFor(team, first)
	local w = Q3MAP.World
	if not w or not w.ready then return nil end
	local ts = w.teamSpawns and w.teamSpawns[team]
	if ts and #ts > 0 then
		local wanted, other = {}, {}
		for _, sp in ipairs(ts) do
			if (sp.initial or false) == (first and true or false) then wanted[#wanted + 1] = sp else other[#other + 1] = sp end
		end
		return #wanted > 0 and wanted or other, true
	end
	return w.spawns, false
end

function Q3MAP.RandomSpawn(team, first)
	local list = Q3MAP.SpawnPointsFor(team, first)
	if not list or #list == 0 then
		local w = Q3MAP.World
		if not w or not w.ready or #w.spawns == 0 then return nil end
		list = w.spawns
	end
	local best
	for _ = 1, 8 do
		local s = list[math.random(#list)]
		best = best or s
		local busy = false
		for _, p in ipairs(player.GetAll()) do
			if p:Alive() and p:GetPos():DistToSqr(s.pos) < 64 * 64 then busy = true break end
		end
		if not busy then return s end
	end
	return best
end

-- the team of a player on a CTF map (the NPC pack's numbers: 2 red, 3 blue)
local function playerTeam(ply)
	if Q3NPC and Q3NPC.PlayerTeam and IsValid(ply) then return Q3NPC.PlayerTeam(ply) end
	return 0
end

function Q3MAP.PlacePlayer(ply)
	if not IsValid(ply) then return false end
	local w = Q3MAP.World
	local first = w and ply.Q3MapSpawnSerial ~= w.serial
	local s = Q3MAP.RandomSpawn(playerTeam(ply), first)
	if not s then return false end
	if w then ply.Q3MapSpawnSerial = w.serial end
	if ply:GetMoveType() == MOVETYPE_NOCLIP and ply.Q3MapHeld then ply:SetMoveType(MOVETYPE_WALK) end
	ply.Q3MapHeld = nil
	ply:SetPos(s.pos)
	ply:SetEyeAngles(s.ang)
	ply:SetLocalVelocity(vector_origin)
	Q3MAP.SpawnGive(ply, s)
	return true
end

-- Spawning on a spawn point uses the point's target (G_UseTargets in ClientSpawn): on some maps a target_give
-- that hands out a weapon. spot = nil: the spawn point the entity stands on (bots of the NPC pack).
function Q3MAP.SpawnGive(ent, spot)
	local w = Q3MAP.World
	if not w or not w.ready or not IsValid(ent) then return end
	if not spot then
		-- (the NPC pack moves a bot up to 160 units aside when its spawn point is taken)
		local pos, best = ent:GetPos(), 200 * 200
		local function look(list)
			for _, s in ipairs(list or {}) do
				local d = (s.pos - pos):Length2DSqr()
				if d < best and math.abs(s.pos.z - pos.z) < 96 then spot, best = s, d end
			end
		end
		look(w.spawns)
		look(w.teamSpawns and w.teamSpawns[2])
		look(w.teamSpawns and w.teamSpawns[3])
	end
	if not spot or not spot.target then return end
	local serial, target = w.serial, spot.target
	-- (after the game mode / the NPC pack has given the starting weapons)
	timer.Simple(0.2, function()
		if IsValid(ent) and Q3MAP.World and Q3MAP.World.serial == serial then Q3MAP.FireTargets(target, ent) end
	end)
end
hook.Add("OnEntityCreated", "q3map_spawngive", function(ent)
	if not Q3MAP.IsLoaded or not Q3MAP.IsLoaded() then return end
	timer.Simple(0.1, function()
		if IsValid(ent) and (ent:GetClass() == "q3npc_bot" or ent:GetClass() == "q3npc_bot_npc") then Q3MAP.SpawnGive(ent) end
	end)
end)

hook.Add("PlayerSpawn", "q3map_spawn", function(ply)
	if not Q3MAP.IsLoaded() then
		-- the carrier level is empty space: nothing to stand on until a Quake III map is built in it
		if GetGlobalBool("q3map_void", false) then
			timer.Simple(0, function()
				if IsValid(ply) and not Q3MAP.IsLoaded() then
					ply:SetMoveType(MOVETYPE_NOCLIP)
					ply.Q3MapHeld = true
				end
			end)
		end
		return
	end
	timer.Simple(0, function() Q3MAP.PlacePlayer(ply) end)
end)

-- ---- load / unload ----
local function setGlobals(world)
	SetGlobalString("q3map_name", world and world.name or "")
	SetGlobalVector("q3map_origin", world and world.origin or vector_origin)
	SetGlobalFloat("q3map_scale", world and world.scale or 0)
	SetGlobalInt("q3map_serial", world and world.serial or 0)
end

function Q3MAP.Unload(quiet)
	Q3MAP.CancelJob("load")
	for _, ent in ipairs(Q3MAP.Spawned) do
		if IsValid(ent) then ent:Remove() end
	end
	Q3MAP.Spawned = {}
	if Q3MAP.RemoveNav then Q3MAP.RemoveNav() end
	local had = Q3MAP.World ~= nil
	Q3MAP.World = nil
	setGlobals(nil)
	if had and not quiet then notify(nil, "Quake III map unloaded") end
end

function Q3MAP.Load(name, ply)
	name = string.lower(string.gsub(name or "", "%.bsp$", ""))
	if not (Q3NPC and Q3NPC.Loaded) then
		notify(ply, "Quake III maps need the Quake III NPC pack (Quake 3 Full Pack): subscribe to it and restart")
		return false
	end
	if not Q3MAP.FS.Mounted and not Q3MAP.FS.Mount() then
		notify(ply, "No Quake III maps found (the addon's packed maps are missing)")
		return false
	end
	if not Q3MAP.FS.Exists("maps/" .. name .. ".bsp") then
		notify(ply, "No such Quake III map: " .. name)
		return false
	end
	Q3MAP.Unload(true)
	Q3MAP.Serial = Q3MAP.Serial + 1
	local serial = Q3MAP.Serial
	notify(nil, "Loading Quake III map " .. name .. "...")
	Q3MAP.RunJob("load", function()
		local world = Q3MAP.BuildWorld(name, serial, Q3MAP.DefaultScale())
		Q3MAP.World = world
		spawnChunks(world)
		spawnMovers(world)
		buildEntities(world)
		spawnFlags(world)
		loadReachabilities(world)
		world.ready = true
		setGlobals(world)
		if Q3MAP.BuildNav then Q3MAP.BuildNav(world) end
		return world
	end, function(ok, world)
		if not ok then
			Q3MAP.Unload(true)
			notify(nil, "Loading " .. name .. " failed (see the console)")
			return
		end
		local skipped = table.Count(world.skipped)
		notify(nil, string.format("%s loaded: %d collision chunks, %d movers, %d spawn points, %d items, %d flags, %d triggers, %d nav areas%s (%.1fs)", name,
			#world.chunks, #world.movers, #world.spawns, world.itemCount, world.flags or 0, #world.triggers, world.nav and world.nav.areas or 0,
			skipped > 0 and (", " .. skipped .. " item types unknown to the NPC pack") or "", world.buildTime))
		-- the carrier level's own start point is in the middle of nowhere: it moves onto a Quake III spawn point
		-- (it has to exist, a level without any spawn point cannot take a player in)
		if GetGlobalBool("q3map_void", false) and world.spawns[1] then
			for _, e in ipairs(ents.FindByClass("info_player_start")) do
				e:SetPos(world.spawns[1].pos)
				e:SetAngles(world.spawns[1].ang)
			end
		end
		for _, p in ipairs(player.GetAll()) do Q3MAP.PlacePlayer(p) end
		Q3MAP.StartTimers(world)
		hook.Run("Q3MapLoaded", world)
	end)
	return true
end

-- trigger_always (fires its targets once, 300 ms into the level: trigger_always_think) and func_timer (fires its
-- targets every wait + crandom() * random seconds while on: spawnflags 1 = on from the start; using it by name
-- turns it on / off, Use_Timer)
function Q3MAP.StartTimers(world)
	local serial = world.serial
	local function alive() return Q3MAP.World and Q3MAP.World.serial == serial end
	for _, e in ipairs(world.bsp.entities) do
		if e.classname == "trigger_always" and e.target then
			timer.Simple(0.3, function() if alive() then Q3MAP.FireTargets(e.target, nil) end end)
		elseif e.classname == "func_timer" and e.target then
			local wait = math.max(tonumber(e.wait) or 1, 0.05)
			local random = math.min(tonumber(e.random) or 0, wait - 0.05)
			local tm = { ent = e, on = bit.band(tonumber(e.spawnflags) or 0, 1) ~= 0 }
			world.timers = world.timers or {}
			world.timers[#world.timers + 1] = tm
			local function tick()
				if not alive() then return end
				if tm.on then Q3MAP.FireTargets(e.target, nil) end
				timer.Simple(wait + math.Rand(-1, 1) * random, tick)
			end
			timer.Simple(wait + math.Rand(-1, 1) * random, tick)
		end
	end
end

-- a func_timer used by name: on / off (Use_Timer)
function Q3MAP.ToggleTimers(name)
	local w = Q3MAP.World
	for _, tm in ipairs(w and w.timers or {}) do
		if tm.ent.targetname == name then tm.on = not tm.on end
	end
end

-- admin cleanup removes our entities: put the map back
hook.Add("PostCleanupMap", "q3map_restore", function()
	local w = Q3MAP.World
	if not w or not w.ready then return end
	Q3MAP.Spawned = {}
	Q3MAP.RunJob("load", function()
		spawnChunks(w)
		spawnMovers(w)
		buildEntities(w)
		spawnFlags(w)
	end)
end)

-- ---- direct loading ----
-- Every packed Quake III map has a GMod map entry of the same name (tools/build_content.py): a copy of the empty
-- carrier level maps/q3map_void.bsp, marked by an info_target named "q3map_void". Starting such a level builds the
-- Quake III map of that name in it at once, so "map q3dm17" plays q3dm17.
function Q3MAP.InCarrier()
	return #ents.FindByName("q3map_void") > 0
end
hook.Add("InitPostEntity", "q3map_direct", function()
	if not Q3MAP.InCarrier() then return end
	SetGlobalBool("q3map_void", true)

	if not Q3MAP.FS.Mounted then Q3MAP.FS.Mount() end
	local name = string.lower(game.GetMap())
	-- the plain carrier level plays the map asked for before the level change
	local pending = file.Read("q3map/next_map.txt", "DATA")
	if pending then file.Delete("q3map/next_map.txt") end
	-- (only the name's own characters: a file written by another program may carry a byte order mark or line ends)
	if pending then pending = string.gsub(pending, "[^%w_%-]", "") end
	if name == "q3map_void" and pending and pending ~= "" then name = pending end
	if Q3MAP.FS.Exists("maps/" .. name .. ".bsp") then
		Q3MAP.Load(name)
	else
		-- nothing to build: the client's map browser may open (a map that is still being built must not get it)
		SetGlobalBool("q3map_empty", true)
	end
end)
-- nothing is below a Quake III map in the carrier level: falling out of it is a death
timer.Create("q3map_void_fall", 0.5, 0, function()
	local w = Q3MAP.World
	if not w or not w.ready or not GetGlobalBool("q3map_void") then return end
	local floorZ = Q3MAP.ToWorld(w, 0, 0, w.bsp.mins[3]).z - 256
	for _, p in ipairs(player.GetAll()) do
		if p:Alive() and p:GetMoveType() == MOVETYPE_WALK and p:GetPos().z < floorZ then p:Kill() end
	end
end)

local function allowed(ply)
	return not IsValid(ply) or ply:IsSuperAdmin() or ply:IsListenServerHost()
end

concommand.Add("q3map_load", function(ply, _, args)
	if not allowed(ply) then return end
	if not args[1] then notify(ply, "usage: q3map_load <map>, e.g. q3map_load q3dm17") return end
	Q3MAP.Load(args[1], ply)
end)
concommand.Add("q3map_unload", function(ply)
	if allowed(ply) then Q3MAP.Unload() end
end)
net.Receive("q3map_request", function(_, ply)
	if not allowed(ply) then notify(ply, "Only the host / a superadmin can load Quake III maps") return end
	local name = string.lower(net.ReadString())
	local direct = net.ReadBool()
	if name == "" then
		Q3MAP.Unload()
	elseif direct and string.find(name, "^[%w_%-]+$") and file.Exists("maps/" .. name .. ".bsp", "GAME") then
		RunConsoleCommand("changelevel", name) -- its own level (see "direct loading")
	else
		if direct and file.Exists("maps/q3map_void.bsp", "GAME") and Q3MAP.FS.Exists("maps/" .. name .. ".bsp") then
			-- a custom map has no map-list entry of its own: it plays in the plain carrier level
			file.CreateDir("q3map")
			file.Write("q3map/next_map.txt", name)
			RunConsoleCommand("changelevel", "q3map_void")
		else
			Q3MAP.Load(name, ply)
		end
	end
end)

-- ---- triggers (trigger_push / trigger_teleport / trigger_hurt brush models) ----
-- the throw, the teleport and their sounds are the NPC pack's (Q3NPC.JumpPadVelocity, JumpPadLaunch, TeleportTo)
local function gravityOf(ent)
	if ent:IsPlayer() then
		local gs = ent:GetGravity()
		return GetConVar("sv_gravity"):GetFloat() * (gs ~= 0 and gs or 1)
	end
	-- (AimAtTarget, g_trigger.c, aims with g_gravity. A swimming bot's walker has gravity 0 (PM_WaterMove has
	-- none): its throw was 0 / NaN, and a bot in a pad's water areas, whose only reachability is the pad, was never
	-- thrown: coralctf.)
	-- (an HL2 NPC has no walker: the world's gravity)
	if ent:IsNPC() and not Q3NPC.IsBot(ent) then return GetConVar("sv_gravity"):GetFloat() end
	local g = ent.loco and ent.loco:GetGravity() or 0
	return g > 0 and g or 800 * Q3NPC.SCALE
end

local cooldown = setmetatable({}, { __mode = "k" })
local function touch(world, t, ent, now)
	local cd = cooldown[ent]
	if not cd then
		cd = {}
		cooldown[ent] = cd
	end
	if t.class == "trigger_push" then
		-- (BG_TouchJumpPad: Quake III hands out the pad's velocity again every frame the player is in the trigger,
		-- the event and sound only when it wasn't touched the frame before. A slanted or deep trigger, as q3ctf4's
		-- middle pads, entered at its low front edge holds the player at the throw's speed, without gravity, until
		-- it leaves it: the arc starts there. Thrown once on entering, bots came down 300 units short of the far
		-- platform, every time.)
		local last = cd[t]
		cd[t] = now
		local g = gravityOf(ent)
		-- (no Vector per tick: the throw is kept per trigger and gravity)
		if t.pushG ~= g then t.pushV, t.pushG = Q3NPC.JumpPadVelocity(t.center, t.destPos, g), g end
		local v = t.pushV
		if last and now - last < 0.1 then
			if ent:IsPlayer() then
				ent:SetVelocity(v - ent:GetVelocity())
			elseif ent.loco then
				-- (a bot's throw as it was given: clipped along a wall it leaned into, JumpPadLaunch)
				ent.loco:SetVelocity(ent.padVel or v)
			end
			return
		end
		if ent:IsPlayer() then
			ent:SetGroundEntity(NULL)
			ent:SetVelocity(v - ent:GetVelocity())
		elseif Q3NPC and Q3NPC.LaunchOther then
			Q3NPC.LaunchOther(ent, v)
		elseif ent.JumpPadLaunch then
			ent:JumpPadLaunch(v)
		end
		sound.Play(Q3NPC.Sound("world/jumppad.wav"), ent:GetPos(), 80, 100)
		-- (EV_JUMP_PAD: the pad boings and the thrown character calls out its own *jump1)
		if Q3NPC.CharacterSound then Q3NPC.CharacterSound(ent, "*jump1.wav") end
		return
	end
	if (cd[t] or 0) > now then return end
	if t.class == "trigger_teleport" then
		cd[t] = now + 0.5
		local pos = t.destFeet or (t.destPos + Vector(0, 0, -24 * world.scale + 2))
		Q3NPC.TeleportTo(ent, pos, t.destAng)
	elseif t.class == "trigger_multiple" then
		-- (one wait for everybody, as in Quake III: the trigger itself rests)
		if (t.nextFire or 0) > now then return end
		local rest = t.wait + math.Rand(-1, 1) * (t.random or 0)
		t.nextFire = now + rest
		cd[t] = now + rest
		Q3MAP.FireTargets(t.ent.target, ent)
	elseif t.class == "trigger_hurt" then
		cd[t] = now + (t.slow and 1 or 0.05)
		Q3MAP.Hurt(ent, t.dmg, DMG_GENERIC, nil, Vector(0, 0, 1))
	end
end

local bots, others, players, nextBots = {}, {}, {}, 0
local hookWorld, ux0, uy0, uz0, ux1, uy1, uz1
-- (no closure or table per tick: this runs every server tick, 50 bots made 4.4 KB of garbage a tick)
local function check(world, now, ent, hurtOnly)
	-- Quake III origin of the body: 24 units above the feet
	local x, y, z = Q3MAP.ToQ3(world, ent:GetPos())
	z = z + 24
	-- (nothing near any trigger: the common case)
	if x < ux0 or x > ux1 or y < uy0 or y > uy1 or z < uz0 or z > uz1 then return end
	local bsp = world.bsp
	local triggers = world.triggers
	-- (G_TouchTriggers' trap_EntityContact: the player's box, mins -15 -15 -24 / maxs 15 15 32, crouched 16,
	-- against the trigger's brushes. A jump pad can be a thin slanted sheet over a ramp, as coralctf's in
	-- the water: the two points below missed a box lying against it, while the AAS, made with that box,
	-- puts the bot in the pad's areas, whose only reachability is the pad itself.)
	local crouch = (isfunction(ent.Crouched) and ent:Crouched()) or (ent:IsPlayer() and ent:Crouching())
	local bz, bh = z + (crouch and -4 or 4), crouch and 20 or 28
	for ti = 1, #triggers do
		local t = triggers[ti]
		local m = t.model
		local mn, mx = m.mins, m.maxs
		if (not hurtOnly or t.class == "trigger_hurt") and x > mn[1] - 24 and x < mx[1] + 24 and y > mn[2] - 24 and y < mx[2] + 24 and z > mn[3] - 32 and z < mx[3] + 40 then
			local box = t.class == "trigger_push" or t.class == "trigger_teleport"
			-- (a trigger_multiple is often the door's own volume: touching the door must count)
			local grow = t.class == "trigger_multiple" and 22 or 16
			for i = m.brush, m.brush + m.numBrushes - 1 do
				local b = bsp.brushes[i]
				if Q3MAP.PointInBrush(bsp, b, x, y, z, grow) or Q3MAP.PointInBrush(bsp, b, x, y, z - 22, grow)
					or (box and Q3MAP.BoxInBrush(bsp, b, x, y, bz, 15, 15, bh)) then
					touch(world, t, ent, now)
					break
				end
			end
		end
	end
end

hook.Add("Think", "q3map_triggers", function()
	local world = Q3MAP.World
	if not world or not world.ready or #world.triggers == 0 then return end
	local now = CurTime()
	if hookWorld ~= world then
		-- (the box around all the triggers, with the margins of the per-trigger test)
		hookWorld = world
		ux0, uy0, uz0, ux1, uy1, uz1 = math.huge, math.huge, math.huge, -math.huge, -math.huge, -math.huge
		for _, t in ipairs(world.triggers) do
			local mn, mx = t.model.mins, t.model.maxs
			ux0, uy0, uz0 = math.min(ux0, mn[1] - 24), math.min(uy0, mn[2] - 24), math.min(uz0, mn[3] - 32)
			ux1, uy1, uz1 = math.max(ux1, mx[1] + 24), math.max(uy1, mx[2] + 24), math.max(uz1, mx[3] + 40)
		end
		nextBots = 0
	end
	if now > nextBots then
		nextBots = now + 0.5
		bots, others, players = {}, {}, {}
		for _, e in ipairs(ents.FindByClass("q3npc_bot*")) do
			if Q3NPC.IsBot(e) then bots[#bots + 1] = e end
		end
		for _, p in ipairs(player.GetAll()) do players[#players + 1] = p end
		-- other addons' and the game's own npcs: the map's trigger_hurt (lava, the void) reaches them too
		for _, e in ipairs(ents.GetAll()) do
			if Q3MAP.IsOtherNPC(e) then others[#others + 1] = e end
		end
	end
	for i = 1, #players do
		local p = players[i]
		if IsValid(p) and p:Alive() and p:GetMoveType() == MOVETYPE_WALK then check(world, now, p) end
	end
	for i = 1, #bots do
		local b = bots[i]
		if IsValid(b) and not (b.GetDead and b:GetDead()) then check(world, now, b) end
	end
	for i = 1, #others do
		local e = others[i]
		if IsValid(e) and Q3MAP.IsOtherNPC(e) then check(world, now, e, e.Q3NoPads == true) end
	end
end)
