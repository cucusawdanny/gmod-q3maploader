-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III Mount: one chunk of a loaded map's collision (a group of convex brushes), static.
-- The physics mesh is built on both realms from the locally parsed .bsp, so player movement predicts against it.
AddCSLuaFile()

ENT.Type = "anim"
ENT.Base = "base_anim"
ENT.PrintName = "Quake III map collision"
ENT.Spawnable = false
ENT.IsQ3MapPiece = true
ENT.PhysgunDisabled = true
ENT.DisableDuplicator = true
ENT.DoNotDuplicate = true

function ENT:SetupDataTables()
	self:NetworkVar("Int", 0, "Chunk")
	self:NetworkVar("Int", 1, "Serial")
end

-- the chunk this entity stands for, when the local copy of the map is ready
function ENT:ChunkData()
	local w = Q3MAP and Q3MAP.World
	if not w or w.serial ~= self:GetSerial() then return nil end
	local list = self.ChunkList and w[self.ChunkList] or w.chunks
	return list and list[self:GetChunk()]
end

-- A chunk of clip brushes (Quake III's CONTENTS_PLAYERCLIP): only what moves like a player or a bot is stopped
-- by it. Shots, missiles and lines of sight (MASK_SHOT, MASK_SOLID) go through, as in Quake III.
local CLIP_MASK = bit.bor(CONTENTS_PLAYERCLIP, CONTENTS_MONSTERCLIP)
local function clipTestCollision(_, _, _, _, _, mask)
	-- (true: the normal collision with the physics mesh; nothing: the trace does not hit)
	if bit.band(mask or 0, CLIP_MASK) ~= 0 then return true end
end

function ENT:InitCollision()
	local c = self:ChunkData()
	if not c then return false end
	if c.clip then
		self.q3clip = true
		self.TestCollision = clipTestCollision
	end
	if #c.convexes == 0 then return true end -- (a model without solid brushes)
	self:PhysicsInitMultiConvex(c.convexes)
	self:SetSolid(SOLID_VPHYSICS)
	-- (a static piece is a frozen physics object: with MOVETYPE_NONE physics props fell through it on the server.
	-- Movers stay MOVETYPE_NONE: their entity is moved by hand and the physics object follows.)
	self:SetMoveType(self.ChunkList and MOVETYPE_NONE or MOVETYPE_VPHYSICS)
	self:EnableCustomCollisions(true)
	local phys = self:GetPhysicsObject()
	if IsValid(phys) then
		phys:EnableMotion(false)
		phys:SetMaterial("concrete")
		-- a clip brush stops players and bots (their movement is traces, see TestCollision): props, ragdolls
		-- and gibs must fall through it, not lie on an invisible lid over a pit
		if c.clip then phys:EnableCollisions(false) end
	end
	if CLIENT then self:SetRenderBounds(c.mins, c.maxs) end
	return IsValid(phys)
end

-- The entity keeps a studio model on purpose. Traces whose mask has no CONTENTS_MONSTER (MASK_SOLID_BRUSHONLY and
-- the other *_BRUSHONLY masks) skip such entities, but borrowing a brush model ("*1") instead was tried and is
-- worse: the engine then ignores the custom physics mesh and nothing collides with the map at all. Code that
-- traces against a loaded map must use MASK_SOLID / PLAYERSOLID / NPCSOLID (the NPC pack's Q3NPC.WorldTr does).
function Q3MAP.PieceModel()
	return "models/hunter/blocks/cube025x025x025.mdl"
end

if SERVER then
	function ENT:Initialize()
		self:SetModel(Q3MAP.PieceModel())
		self:DrawShadow(false)
		self:SetNoDraw(true)
		self.q3ready = self:InitCollision()
	end

	function ENT:UpdateTransmitState() return TRANSMIT_ALWAYS end
else
	function ENT:Initialize()
		self.q3ready = self:InitCollision()
	end

	-- the client copy of the map may finish loading after the entity arrives, and a full update drops the physics
	function ENT:Think()
		local c = self:ChunkData()
		if not self.q3ready or (c and #c.convexes > 0 and not IsValid(self:GetPhysicsObject())) then
			self.q3ready = self:InitCollision()
			self.q3settled = nil
			self:SetNextClientThink(CurTime() + 0.25)
			return true
		end
		-- (as on the server, sv_world.lua settle: a physics object frozen while it is made does not stop physics
		-- objects. Here those are the client's own: ragdolls of the dead twitched and sank through the floor.)
		if not self.q3settled then
			local phys = self:GetPhysicsObject()
			if IsValid(phys) then
				self.q3settled = true
				phys:EnableMotion(true)
				phys:Wake()
				phys:EnableMotion(false)
			end
		end
		self:SetNextClientThink(CurTime() + 2)
		return true
	end

	function ENT:Draw() end
end
