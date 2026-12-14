-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).


-- Quake III Mount (client): the view rides up and down stairs smoothly, as in Quake III (cg_view.c / cg_event.c:
-- a step moves the view only over STEP_TIME 200 ms, CG_StepEvent / CG_OffsetFirstPersonView).
-- The engine does this itself (C_BasePlayer::SmoothViewOnStairs) only when the ground entity is MOVETYPE_NONE; the
-- map's collision pieces (q3map_brush) are frozen physics objects (MOVETYPE_VPHYSICS: props fell through
-- MOVETYPE_NONE ones), so on a Quake III map every step snapped the view up or down by the full step height.
-- Same hook pattern as the NPC pack's landing dip (sh_movement.lua): the view is built by the other hooks from the
-- shifted eye.

local cvSmooth = CreateClientConVar("q3map_stairsmooth", "1", true, false, "Smooth the view on Quake III stairs (Quake III's step smoothing)")

local STEP_TIME = 0.2       -- seconds (STEP_TIME 200)
local MAX_CHANGE = 32 * 1.2 -- the most the view lags behind (MAX_STEP_CHANGE 32, in Quake III units at the map scale)

local lastZ, lastX, lastY, lastOn
local groundZ, groundT = nil, -100
local stepChange, stepTime = 0, -1
local busy = false
local down = Vector(0, 0, 64)
local AIR_MAX = 0.4 -- seconds off the ground that still count as walking off a step (not a jump or a fall)

local function addStep(now, step)
	local d = now - stepTime
	local left = d < STEP_TIME and stepChange * (STEP_TIME - d) / STEP_TIME or 0
	stepChange = math.Clamp(left + step, -MAX_CHANGE, MAX_CHANGE)
	stepTime = now
end

-- A step is seen by two sources that must not both count it. The player's origin (GetPos): in a predicted game it jumps by
-- the step at once; without prediction (single player, a listen server's host) it is the interpolated snapshot position and
-- runs the step over one tick, 0.5-2 units a frame at a few hundred fps, below any per-frame threshold. The network origin:
-- it jumps by the whole step once, when the server's position arrives (a tick later than a predicted origin). Each source
-- adds a step unless the other one has already counted it (credits, valid 0.25 s).
local credP, credN, credPT, credNT = 0, 0, -100, -100
-- Without prediction the origin follows a network step over one tick (and overshoots it by a unit or two): for that moment
-- the eye is taken from the network origin, which is where the origin ends up, so that adding the step does not dip the view.
local netWin, netSign = -100, 1
local lastNX, lastNY, lastNZ

local function consume(cred, credT, now, s)
	if cred ~= 0 and now - credT < 0.25 and (cred > 0) == (s > 0) then
		local take = math.min(math.abs(s), math.abs(cred))
		if s < 0 then take = -take end
		return cred - take, s - take
	end
	return cred, s
end

local function posStep(now, s)
	credP, s = consume(credP, credPT, now, s)
	if math.abs(s) > 1 then
		addStep(now, s)
		credN, credNT = math.Clamp(credN + s, -MAX_CHANGE, MAX_CHANGE), now
	end
end

local function netStep(now, s)
	credN, s = consume(credN, credNT, now, s)
	if math.abs(s) > 1 then
		addStep(now, s)
		credP, credPT = math.Clamp(credP + s, -MAX_CHANGE, MAX_CHANGE), now
		netWin, netSign = now + 0.06, s > 0 and 1 or -1
	end
end

local cacheFrame, cacheOffset = -1, 0

-- how far the eye is moved this frame (negative: below the real eye)
local function stepOffset(ply)
	-- (CalcView can run more than once a frame: the step detection must run once)
	local frame = FrameNumber()
	if frame == cacheFrame then return cacheOffset end
	cacheFrame = frame
	local now = RealTime()
	local pos = ply:GetPos()
	local net = ply:GetNetworkOrigin()
	local ground = ply:GetGroundEntity()
	local on = IsValid(ground) and ground:GetClass() == "q3map_brush" and ply:GetMoveType() == MOVETYPE_WALK
		and not ply:InVehicle() and ply:WaterLevel() < 2
	if on then
		if lastOn and lastZ then
			local dz = pos.z - lastZ
			local limit = ply:GetStepSize() + 4
			local netMoved = lastNZ ~= nil and net.z ~= lastNZ and math.abs(net.z - lastNZ) <= limit
			local posMoved = dz ~= 0 and math.abs(dz) <= limit
			if posMoved or netMoved then
				-- a slope moves the player up / down too: only what the ground's slope does not explain is a step
				local tr = util.TraceHull({ start = pos + Vector(0, 0, 2), endpos = pos - down, mins = ply:OBBMins(), maxs = ply:OBBMaxs(),
					filter = ply, mask = MASK_PLAYERSOLID })
				local n = tr.Hit and tr.HitNormal or vector_up
				if posMoved then
					local expected = n.z > 0.1 and -(n.x * (pos.x - lastX) + n.y * (pos.y - lastY)) / n.z or 0
					local step = dz - expected
					if math.abs(step) > 2 then posStep(now, step) end
				end
				if netMoved then
					local expected = n.z > 0.1 and -(n.x * (net.x - lastNX) + n.y * (net.y - lastNY)) / n.z or 0
					local step = net.z - lastNZ - expected
					if math.abs(step) > 2 then netStep(now, step) end
				end
			end
		elseif groundZ and now - groundT < AIR_MAX then
			-- landed after a moment in the air no deeper than a step: walked off a step going down. (Quake III's steps
			-- are 19.2 units here, more than Garry's Mod's 18-unit step, so the player leaves each one and drops onto
			-- the next instead of being kept on the ground: every step jolted the view by its full height.)
			local dz = pos.z - groundZ
			if dz < -2 and dz >= -(ply:GetStepSize() * 1.5 + 4) then posStep(now, dz) end
		end
		groundZ, groundT = pos.z, now
	end
	-- (in the air a smoothing in progress runs on: cutting it there snapped the view at each step going down)
	lastZ, lastX, lastY, lastOn = pos.z, pos.x, pos.y, on
	lastNX, lastNY, lastNZ = net.x, net.y, net.z
	local d = now - stepTime
	cacheOffset = (d < 0 or d >= STEP_TIME) and 0 or -stepChange * (STEP_TIME - d) / STEP_TIME
	if now < netWin then
		local ex = (net.z - pos.z) * netSign
		if ex > 0 and ex <= ply:GetStepSize() + 4 then cacheOffset = cacheOffset + ex * netSign end
	end
	return cacheOffset
end

hook.Add("CalcView", "q3map_stairs", function(ply, origin, angles, fov, znear, zfar)
	if busy or not Q3MAP.World or not cvSmooth:GetBool() or ply ~= LocalPlayer() or ply:ShouldDrawLocalPlayer() then return end
	local dz = stepOffset(ply)
	Q3MAP.StairOffset = dz
	if dz == 0 then return end
	busy = true
	local view = hook.Run("CalcView", ply, origin + Vector(0, 0, dz), angles, fov, znear, zfar)
	busy = false
	return view
end)
