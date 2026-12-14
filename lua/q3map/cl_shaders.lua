-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III Mount (client): Quake III shader scripts (scripts/*.shader) for world surfaces.
-- Parses every script from the mounted pk3s and turns a shader into GMod materials:
--   one base material (lightmapped, vertex lit, unlit, additive, alpha blended or filter)
--   plus additive overlay stages (glows, energy, scrolling layers) drawn over it.

Q3MAP = Q3MAP or {}
Q3MAP.ShaderDefs = Q3MAP.ShaderDefs or nil

local lower = string.lower

local BLEND_SHORT = {
	add = { "GL_ONE", "GL_ONE" },
	filter = { "GL_DST_COLOR", "GL_ZERO" },
	blend = { "GL_SRC_ALPHA", "GL_ONE_MINUS_SRC_ALPHA" },
}

-- text of one .shader file -> defs[name] = { parms = {}, cull, stages = { ... }, sky, editorimage }
function Q3MAP.ParseShaderScript(text, defs)
	text = string.gsub(text, "/%*.-%*/", "")
	local depth, cur, stage, pendingName = 0, nil, nil, nil
	for line in string.gmatch(text, "[^\r\n]+") do
		line = string.gsub(line, "//.*$", "")
		local tok = {}
		for w in string.gmatch(string.gsub(line, "([{}])", " %1 "), "%S+") do tok[#tok + 1] = w end
		local i = 1
		while i <= #tok do
			local w = tok[i]
			if w == "{" then
				depth = depth + 1
				if depth == 1 then
					cur = { name = pendingName or "?", parms = {}, stages = {} }
					if pendingName and defs[pendingName] == nil then defs[pendingName] = cur end -- first definition wins
					pendingName = nil
				elseif depth == 2 and cur then
					stage = {}
					cur.stages[#cur.stages + 1] = stage
				end
				i = i + 1
			elseif w == "}" then
				depth = math.max(depth - 1, 0)
				if depth == 1 then stage = nil elseif depth == 0 then cur = nil end
				i = i + 1
			elseif depth == 0 then
				pendingName = lower(string.gsub(w, "\\", "/"))
				i = i + 1
			else
				-- a directive: the rest of the line up to a brace
				local args = {}
				local j = i + 1
				while j <= #tok and tok[j] ~= "{" and tok[j] ~= "}" do
					args[#args + 1] = tok[j]
					j = j + 1
				end
				local key = lower(w)
				if depth == 1 and cur then
					if key == "surfaceparm" and args[1] then cur.parms[lower(args[1])] = true
					elseif key == "cull" and args[1] then cur.cull = lower(args[1])
					elseif key == "skyparms" then
						cur.sky = true
						cur.skyparms = { args[1] and lower(string.gsub(args[1], "\\", "/")) or "-", args[2], args[3] }
					elseif key == "qer_editorimage" and args[1] then cur.editorimage = lower(args[1])
					elseif key == "polygonoffset" then cur.polygonOffset = true
					elseif key == "portal" or (key == "sort" and args[1] and lower(args[1]) == "portal") then cur.portal = true
					elseif key == "fogparms" then
						cur.fog = true
						-- fogparms ( r g b ) depthForOpaque
						local nums = {}
						for a = 1, #args do
							local n = tonumber((string.gsub(args[a], "[()]", "")))
							if n then nums[#nums + 1] = n end
						end
						if #nums >= 4 then cur.fogColor, cur.fogDepth = { nums[1], nums[2], nums[3] }, nums[4] end
					elseif key == "deformvertexes" and args[1] then
						cur.deforms = cur.deforms or {}
						local d = { lower(args[1]) }
						for a = 2, #args do d[a] = tonumber(args[a]) or lower(args[a]) end
						cur.deforms[#cur.deforms + 1] = d
					end
				elseif depth == 2 and stage then
					if (key == "map" or key == "clampmap") and args[1] then
						stage.map = lower(string.gsub(args[1], "\\", "/"))
						stage.clamp = key == "clampmap"
					elseif key == "animmap" and args[2] then
						stage.map = lower(string.gsub(args[2], "\\", "/"))
						stage.anim = { freq = tonumber(args[1]) or 1 }
						for a = 2, #args do stage.anim[#stage.anim + 1] = lower(string.gsub(args[a], "\\", "/")) end
					elseif key == "blendfunc" and args[1] then
						local s = BLEND_SHORT[lower(args[1])]
						if s then stage.src, stage.dst = s[1], s[2]
						elseif args[2] then stage.src, stage.dst = string.upper(args[1]), string.upper(args[2]) end
					elseif key == "alphafunc" and args[1] then stage.alphaFunc = string.upper(args[1])
					elseif key == "rgbgen" and args[1] then
						stage.rgbGen = { lower(args[1]) }
						for a = 2, #args do stage.rgbGen[a] = tonumber(args[a]) or lower(args[a]) end
					elseif key == "alphagen" and args[1] then
						stage.alphaGen = { lower(args[1]) }
						for a = 2, #args do stage.alphaGen[a] = tonumber(args[a]) or lower(args[a]) end
					elseif key == "depthwrite" then stage.depthWrite = true
					elseif key == "depthfunc" and args[1] then stage.depthEqual = lower(args[1]) == "equal"
					elseif (key == "tcgen" or key == "texgen") and args[1] then stage.tcGen = lower(args[1])
					elseif key == "tcmod" and args[1] then
						stage.tcMods = stage.tcMods or {}
						local m = { lower(args[1]) }
						for a = 2, #args do m[a] = tonumber(args[a]) or lower(args[a]) end
						stage.tcMods[#stage.tcMods + 1] = m
					end
				end
				i = j
			end
		end
	end
end

function Q3MAP.LoadShaderScripts()
	local defs = {}
	local n = 0
	for _, path in ipairs(Q3MAP.FS.Find("scripts/", ".shader")) do
		local text = Q3MAP.FS.Read(path)
		if text then
			Q3MAP.ParseShaderScript(text, defs)
			n = n + 1
		end
		Q3MAP.Breath()
	end
	Q3MAP.ShaderDefs = defs
	Q3MAP.ShaderScriptCount = n
	return defs
end

-- ---- waves / texture coordinate animation ----
local function wave(func, base, amp, phase, freq, t)
	local x = (phase + t * freq) % 1
	local v
	if func == "sin" then v = math.sin(x * math.pi * 2)
	elseif func == "triangle" then v = x < 0.25 and x * 4 or (x < 0.75 and 2 - x * 4 or x * 4 - 4)
	elseif func == "square" then v = x < 0.5 and 1 or -1
	elseif func == "sawtooth" then v = x
	elseif func == "inversesawtooth" then v = 1 - x
	else v = math.sin(x * math.pi * 2) end
	return base + amp * v
end
Q3MAP.Wave = wave

-- $basetexturetransform for a stage's tcMods at time t (scroll, scale, rotate, stretch; turb is skipped)
local function tcMatrix(mods, t)
	local m = Matrix()
	for _, mod in ipairs(mods) do
		local kind = mod[1]
		if kind == "scroll" then
			local su, sv = (mod[2] or 0) * t, (mod[3] or 0) * t
			m:Translate(Vector(su - math.floor(su), sv - math.floor(sv), 0))
		elseif kind == "scale" then
			m:Scale(Vector(mod[2] or 1, mod[3] or 1, 1))
		elseif kind == "rotate" then
			m:Translate(Vector(0.5, 0.5, 0))
			m:Rotate(Angle(0, (mod[2] or 0) * t % 360, 0))
			m:Translate(Vector(-0.5, -0.5, 0))
		elseif kind == "stretch" then
			local p = wave(mod[2], mod[3] or 1, mod[4] or 0, mod[5] or 0, mod[6] or 1, t)
			if p ~= 0 then
				p = 1 / p
				m:Translate(Vector(0.5, 0.5, 0))
				m:Scale(Vector(p, p, 1))
				m:Translate(Vector(-0.5, -0.5, 0))
			end
		end
	end
	return m
end

-- ---- materials ----
local matCount = 0
local function newMaterial(shader, params)
	matCount = matCount + 1
	return CreateMaterial("q3map_" .. matCount .. "_" .. shader, shader, params)
end

local function isTexture(stage)
	return stage.map ~= nil and string.sub(stage.map, 1, 1) ~= "$"
end
local function blendKind(stage)
	local s, d = stage.src, stage.dst
	if not s or (s == "GL_ONE" and d == "GL_ZERO") then return "opaque" end
	if s == "GL_ONE" and d == "GL_ONE" then return "add" end
	if s == "GL_SRC_ALPHA" and d == "GL_ONE" then return "add" end
	if s == "GL_SRC_ALPHA" and d == "GL_ONE_MINUS_SRC_ALPHA" then return "alpha" end
	if (s == "GL_DST_COLOR" and (d == "GL_ZERO" or d == "GL_ONE_MINUS_DST_ALPHA")) or (s == "GL_ZERO" and d == "GL_SRC_COLOR") then return "filter" end
	if s == "GL_DST_COLOR" and (d == "GL_ONE" or d == "GL_SRC_COLOR") then return "add" end
	if s == "GL_ONE" and d == "GL_ONE_MINUS_SRC_COLOR" then return "add" end
	return "alpha"
end

local function alphaTest(params, stage)
	local af = stage and stage.alphaFunc
	if af == "GT0" then
		params["$alphatest"], params["$alphatestreference"] = 1, 0.01
	elseif af == "GE128" or af == "LT128" then
		params["$alphatest"], params["$alphatestreference"] = 1, 0.5
	end
end

local function overlayFor(stage, nocull)
	local tex = Q3MAP.GetTexture(stage.map, stage.clamp)
	if not tex then return nil end
	local params = { ["$additive"] = 1, ["$vertexcolor"] = 0, ["$color"] = "[1 1 1]" }
	if nocull then params["$nocull"] = 1 end
	local mat = newMaterial("UnlitGeneric", params)
	mat:SetTexture("$basetexture", tex)
	local o = { mat = mat, tcMods = stage.tcMods, rgbGen = stage.rgbGen, env = stage.tcGen == "environment" }
	if stage.anim and #stage.anim > 1 then
		o.frames, o.freq = {}, stage.anim.freq
		for i, name in ipairs(stage.anim) do o.frames[i] = Q3MAP.GetTexture(name, stage.clamp) or tex end
	end
	return o
end

Q3MAP.WorldMaterials = Q3MAP.WorldMaterials or {}

-- name: shader name from the bsp; lit: the surface has a lightmap; vertexLight: draw lightmapped surfaces from
-- their vertex colours instead (q3map_lightmode 0).
-- Returns { mode = "skip" | "lm" | "vertex" | "unlit" | "add" | "alpha" | "filter", mat, overlays = {}, translucent }
function Q3MAP.WorldMaterial(name, lit, vertexLight)
	local key = name .. (lit and "|l" or "|v") .. (vertexLight and "v" or "")
	local c = Q3MAP.WorldMaterials[key]
	if c then return c end
	local defs = Q3MAP.ShaderDefs or {}
	local def = defs[name]
	c = { name = name, mode = "skip", overlays = {} }
	Q3MAP.WorldMaterials[key] = c

	local main, mainKind, hasLM = nil, "opaque", false
	if def then
		if def.parms.nodraw or def.sky or def.parms.sky or def.fog then return c end
		local textured = {}
		for _, st in ipairs(def.stages) do
			if st.map == "$lightmap" then hasLM = true end
			if isTexture(st) and st.tcGen ~= "environment" then textured[#textured + 1] = st end
		end
		if hasLM then
			-- the diffuse layer: the first opaque or filter (texture x lightmap) stage
			for _, st in ipairs(textured) do
				local k = blendKind(st)
				if k == "opaque" or k == "filter" then main = st break end
			end
			main = main or textured[1]
			mainKind = "opaque"
		else
			main = textured[1]
			if main then mainKind = blendKind(main) end
		end
		for _, st in ipairs(def.stages) do
			if st ~= main and isTexture(st) and st.tcGen ~= "environment" and blendKind(st) == "add" then
				c.pendingOverlays = c.pendingOverlays or {}
				c.pendingOverlays[#c.pendingOverlays + 1] = st
			end
		end
	end

	local texName = main and main.map or (def and def.editorimage) or name
	local nocull = def and (def.cull == "none" or def.cull == "disable" or def.cull == "twosided") or false
	local tex = Q3MAP.GetTexture(texName, main and main.clamp)
	if not tex and def and def.editorimage and not main then tex = nil end

	if tex then
		local params = {}
		if nocull then params["$nocull"] = 1 end
		alphaTest(params, main)
		if mainKind == "opaque" and lit and not vertexLight and (hasLM or not def) then
			c.mode = "lm"
			c.mat = newMaterial("LightmappedGeneric", params)
		else
			local rg = main and main.rgbGen and main.rgbGen[1]
			if mainKind == "opaque" then
				-- lightmapped shaders on vertex lit surfaces (models baked into the map) and rgbGen vertex
				local useVertex = hasLM or not def or rg == "vertex" or rg == "exactvertex" or lit
				c.mode = useVertex and "vertex" or "unlit"
				params["$vertexcolor"] = useVertex and 1 or 0
			elseif mainKind == "add" then
				c.mode, c.translucent = "add", true
				params["$additive"] = 1
				params["$vertexcolor"] = (rg == "vertex" or rg == "exactvertex") and 1 or 0
			elseif mainKind == "alpha" then
				c.mode, c.translucent = "alpha", true
				params["$translucent"], params["$vertexalpha"], params["$vertexcolor"] = 1, 1, 1
			else
				c.mode, c.translucent = "filter", true
				params["$translucent"] = 1
			end
			c.mat = newMaterial("UnlitGeneric", params)
		end
		c.mat:SetTexture("$basetexture", tex)
		c.tcMods = main and main.tcMods
		c.rgbGen = main and main.rgbGen
		if main and main.anim and #main.anim > 1 then
			c.frames, c.freq = {}, main.anim.freq
			for i, n in ipairs(main.anim) do c.frames[i] = Q3MAP.GetTexture(n, main.clamp) or tex end
		end
	end
	if c.pendingOverlays then
		for _, st in ipairs(c.pendingOverlays) do
			local o = overlayFor(st, nocull)
			if o then c.overlays[#c.overlays + 1] = o end
		end
		c.pendingOverlays = nil
	end
	if c.mode == "skip" and #c.overlays > 0 then c.mode = "overlay" end
	c.timed = (c.tcMods or c.frames or (c.rgbGen and c.rgbGen[1] == "wave")) and true or false
	return c
end

-- per-frame animation of a material entry (base or overlay): texture transform, animMap frame, wave colour
function Q3MAP.AnimateStage(e, t)
	if e.tcMods then e.mat:SetMatrix("$basetexturetransform", tcMatrix(e.tcMods, t)) end
	if e.frames then
		local n = #e.frames
		e.mat:SetTexture("$basetexture", e.frames[math.floor(t * e.freq) % n + 1])
	end
	local rg = e.rgbGen
	if rg and rg[1] == "wave" then
		local v = math.Clamp(wave(rg[2], rg[3] or 1, rg[4] or 0, rg[5] or 0, rg[6] or 1, t), 0, 1)
		e.mat:SetVector("$color", Vector(v, v, v))
	end
end

function Q3MAP.ResetMaterials()
	Q3MAP.WorldMaterials = {}
end
