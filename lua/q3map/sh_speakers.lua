-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III Mount: map sounds (g_target.c target_speaker, the movers' "noise" loops).
-- target_speaker spawnflags: 1 LOOPED_ON, 2 LOOPED_OFF, 4 GLOBAL, 8 ACTIVATOR. A looped speaker plays all the time
-- (on) or once used; using it again turns it off / on. Any other speaker plays its sound once each time it is used
-- (by a trigger, a button or a func_timer: Q3MAP.FireTargets), where it stands, everywhere (GLOBAL) or only for whoever
-- used it (ACTIVATOR). The sounds are the NPC pack's (sound/q3npc/<quake path>) or this addon's packed ones
-- (sound/q3map/<quake path>, tools/build_content.py).
-- Looping sounds are played on the client through BASS (sound.PlayFile: it loops any wav, Source only wavs with loop
-- points), at Quake III's loudness for the distance (S_SpatializeOrigin: full within 80 units, silent at 1330), the
-- nearest MAX_LOOPS of them.

Q3MAP = Q3MAP or {}

-- sound/<quake path> -> the path to play, relative to sound/ (nil: the sound is not shipped)
local resolved = {}
function Q3MAP.SoundPath(noise)
	if not noise or noise == "" or string.sub(noise, 1, 1) == "*" then return nil end
	local r = resolved[noise]
	if r ~= nil then return r or nil end
	local rel = string.gsub(string.lower(noise), "\\", "/")
	-- (SP_target_speaker: a noise without a '.' gets ".wav")
	if not string.find(rel, ".", 1, true) then rel = rel .. ".wav" end
	rel = string.gsub(rel, "^sound/", "")
	if file.Exists("sound/q3npc/" .. rel, "GAME") then r = "q3npc/" .. rel
	elseif file.Exists("sound/q3map/" .. rel, "GAME") then r = "q3map/" .. rel
	else r = false end
	resolved[noise] = r
	return r or nil
end

local function isSpeaker(e) return e.classname == "target_speaker" and e.noise end

if SERVER then
	util.AddNetworkString("q3map_speaker")

	-- a speaker used (Q3MAP.FireTargets): index = its place in the map's entity list (the same on the clients)
	function Q3MAP.SpeakerUse(world, index, activator)
		local e = world.bsp.entities[index]
		if not e or not isSpeaker(e) then return end
		-- a "*name.wav" noise is the activator's own character sound (Quake III maps use "*falling1.wav" behind pits):
		-- the NPC pack plays it from the player or bot that used the speaker
		if string.sub(e.noise, 1, 1) == "*" then
			if Q3NPC and Q3NPC.CharacterSound then Q3NPC.CharacterSound(activator, e.noise) end
			return
		end
		local flags = tonumber(e.spawnflags) or 0
		if bit.band(flags, 3) ~= 0 then
			-- looped: on <-> off for everybody
			world.speakerToggled = world.speakerToggled or {}
			world.speakerToggled[index] = not world.speakerToggled[index]
			net.Start("q3map_speaker")
			net.WriteUInt(world.serial % 65536, 16)
			net.WriteUInt(index, 16)
			net.WriteBool(true)
			net.Broadcast()
			return
		end
		-- (Use_Target_Speaker: ACTIVATOR puts the event on the activator, so whoever is near him hears it there, a bot's
		-- too; only a speaker used with no activator at all plays where it stands)
		local atActivator = bit.band(flags, 8) ~= 0 and IsValid(activator)
		net.Start("q3map_speaker")
		net.WriteUInt(world.serial % 65536, 16)
		net.WriteUInt(index, 16)
		net.WriteBool(false)
		net.WriteBool(atActivator)
		if atActivator then net.WriteVector(activator:WorldSpaceCenter()) end
		net.Broadcast()
	end

	-- a late joiner gets the looped speakers that were switched
	hook.Add("PlayerInitialSpawn", "q3map_speakers", function(ply)
		local w = Q3MAP.World
		if not w or not w.speakerToggled then return end
		for index, on in pairs(w.speakerToggled) do
			if on then
				net.Start("q3map_speaker")
				net.WriteUInt(w.serial % 65536, 16)
				net.WriteUInt(index, 16)
				net.WriteBool(true)
				net.Send(ply)
			end
		end
	end)
	return
end

-- ---- client ----
local cvVol = CreateClientConVar("q3map_mapsounds", "1", true, false, "Volume of the Quake III maps' own sounds (fire, wind, machines, doors; 0 = off)")
local MAX_LOOPS = 16
local FULL, ATTEN = 80, 0.0008      -- SOUND_FULLVOLUME, SOUND_ATTENUATE (Quake III units)
local LOOP_GAIN = 0.7               -- (BASS plays louder than Source's mix: the loops brought to the level of the rest)

local loops = {}                    -- { pos = Vector or nil, ent = mover or nil, path, on, global, ch, loading }
local loopWorld
local periodic = {}              -- speakers with a random: { pos, path, wait, random, nextTime }

local function stopAll()
	for _, l in ipairs(loops) do
		if IsValid(l.ch) then l.ch:Stop() end
		l.ch, l.loading = nil, nil
	end
	loops, loopWorld = {}, nil
end

local function build(world)
	stopAll()
	loopWorld = world
	periodic = {}
	world.speakerLoop = {}
	for index, e in ipairs(world.bsp.entities) do
		if isSpeaker(e) then
			local flags = tonumber(e.spawnflags) or 0
			local path = Q3MAP.SoundPath(e.noise)
			if path and bit.band(flags, 3) ~= 0 then
				-- (a looped GLOBAL speaker is still heard by its distance: SVF_BROADCAST only keeps it in every
				-- snapshot, and its loop is spatialized like any other, S_AddLoopSounds)
				local l = { pos = Q3MAP.ToWorld(world, Q3MAP.ParseVec(e.origin)), path = path, on = bit.band(flags, 1) ~= 0 }
				loops[#loops + 1] = l
				world.speakerLoop[index] = l
			end
			-- CG_Speaker: a speaker with a "random" plays its sound again and again, wait + crandom() * random seconds
			-- apart (looped or not, switched on or not), while it is within earshot; the first time as soon as it is
			local rnd = tonumber(e.random) or 0
			if path and rnd ~= 0 then
				periodic[#periodic + 1] = { pos = Q3MAP.ToWorld(world, Q3MAP.ParseVec(e.origin)), path = path,
					wait = tonumber(e.wait) or 0, random = rnd, nextTime = 0 }
			end
		end
	end
	-- the movers' loops (InitMover: "noise" = s.loopSound), following the moving piece
	for id, m in ipairs(world.movers or {}) do
		local path = m.ent and Q3MAP.SoundPath(m.ent.noise)
		-- (gain: AddLoopingSound has base volume 127, a speaker's real loop 90)
		if path then loops[#loops + 1] = { mover = id, path = path, on = true, gain = 127 / 90 } end
	end
end
hook.Add("Q3MapLoaded", "q3map_speakers", function(world) build(world) end)

net.Receive("q3map_speaker", function()
	local serial, index, toggle = net.ReadUInt(16), net.ReadUInt(16), net.ReadBool()
	local w = Q3MAP.World
	if not w or not w.bsp or w.serial % 65536 ~= serial then return end
	if toggle then
		local l = w.speakerLoop and w.speakerLoop[index]
		if l then l.on = not l.on end
		return
	end
	local atPos = net.ReadBool() and net.ReadVector() or nil
	local e = w.bsp.entities[index]
	local path = e and Q3MAP.SoundPath(e.noise)
	local vol = cvVol:GetFloat()
	if not path or vol <= 0 then return end
	if atPos then
		sound.Play(path, atPos, 80, 100, math.min(vol, 1))
	elseif bit.band(tonumber(e.spawnflags) or 0, 4) ~= 0 then
		-- GLOBAL (EV_GLOBAL_SOUND): everywhere at full volume, as a sound of the listener
		sound.Play(path, EyePos(), 75, 100, math.min(vol, 1))
	else
		sound.Play(path, Q3MAP.ToWorld(w, Q3MAP.ParseVec(e.origin)), 80, 100, math.min(vol, 1))
	end
end)

-- (for the autotest) looping sounds of the map, of them switched on, wanted now, playing now; the playing paths
function Q3MAP.SpeakerStats()
	local on, want, playing, paths = 0, 0, 0, {}
	for _, l in ipairs(loops) do
		if l.on then on = on + 1 end
		if l.want then want = want + 1 end
		if IsValid(l.ch) then
			playing = playing + 1
			paths[l.path] = (paths[l.path] or 0) + 1
		end
	end
	return #loops, on, want, playing, paths
end

local moverEnts, nextScan = {}, 0
local function loopPos(l)
	if l.pos then return l.pos end
	local e = moverEnts[l.mover]
	return IsValid(e) and e:WorldSpaceCenter() or nil
end

-- every 0.2 s: the nearest MAX_LOOPS looping sounds in earshot play, at Quake III's loudness for their distance
timer.Create("q3map_speakers", 0.2, 0, function()
	local w = Q3MAP.World
	if not w or not w.ready or w ~= loopWorld then
		if loopWorld and w ~= loopWorld then stopAll() end
		if w and w.ready and w.bsp and not loopWorld then build(w) end
		return
	end
	local master = cvVol:GetFloat()
	local now = RealTime()
	if now > nextScan then
		nextScan = now + 1
		moverEnts = {}
		for _, e in ipairs(ents.FindByClass("q3map_mover")) do moverEnts[e:GetChunk()] = e end
	end
	local eye = EyePos()
	local S = w.scale
	-- the repeating speakers
	if master > 0 then
		for _, p in ipairs(periodic) do
			if now >= p.nextTime then
				local d = eye:Distance(p.pos) / S
				if 1 - math.max(d - FULL, 0) * ATTEN > 0.01 then
					sound.Play(p.path, p.pos, 80, 100, math.min(master, 1))
					-- (a negative interval, wait 0 with a random: Quake III plays again at once; at least 0.5 s here)
					p.nextTime = now + math.max(p.wait + math.Rand(-1, 1) * p.random, 0.5)
				end
			end
		end
	end
	local cands = {}
	for _, l in ipairs(loops) do
		l.want = nil
		if l.on and master > 0 then
			local p = loopPos(l)
			if p then
				local d = eye:Distance(p) / S
				local v = 1 - math.max(d - FULL, 0) * ATTEN
				if v > 0.01 then
					l.vol, l.p = v, p
					cands[#cands + 1] = l
				end
			end
		end
	end
	table.sort(cands, function(a, b) return a.vol > b.vol end)
	for i = 1, math.min(#cands, MAX_LOOPS) do cands[i].want = true end
	for _, l in ipairs(loops) do
		if l.want then
			if IsValid(l.ch) then
				l.ch:SetPos(l.p)
				l.ch:SetVolume(l.vol * master * LOOP_GAIN * (l.gain or 1))
			elseif not l.loading then
				l.loading = true
				sound.PlayFile("sound/" .. l.path, "3d noplay", function(ch)
					l.loading = nil
					if not IsValid(ch) then return end
					if not l.want or loopWorld ~= Q3MAP.World then ch:Stop() return end
					l.ch = ch
					ch:EnableLooping(true)
					-- (BASS's own distance fade off: the volume above is Quake III's)
					ch:Set3DFadeDistance(100000, 1000000)
					ch:SetPos(l.p)
					ch:SetVolume(l.vol * master * LOOP_GAIN * (l.gain or 1))
					-- (the same sound everywhere would start in step: a random point of the loop)
					local len = ch:GetLength()
					if len and len > 0.2 then ch:SetTime(math.Rand(0, len)) end
					ch:Play()
				end)
			end
		elseif IsValid(l.ch) then
			l.ch:Stop()
			l.ch = nil
		end
	end
end)
