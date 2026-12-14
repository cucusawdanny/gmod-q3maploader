-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III maps: the virtual file system. Quake III files come from three places, first hit wins:
--   1. loose files the user put in garrysmod/data/q3map/ (e.g. maps/mymap.bsp), untouched originals
--   2. .pk3 archives the user put in garrysmod/data/q3map/ (or data/q3map/baseq3/): custom maps as released.
--      They are only read (zip + inflate in Lua), never converted or rewritten
--   3. the content packed in the addon (tools/build_content.py): data_static/q3map/<path>.dat (LZMA) or .txt
-- Map textures packed in the addon / the NPC pack are ordinary materials and do not go through here
-- (see Q3MAP.TexturePath in cl_textures.lua).

Q3MAP = Q3MAP or {}
local FS = Q3MAP.FS or {}
Q3MAP.FS = FS

local sbyte, ssub, lower = string.byte, string.sub, string.lower

local function u16(s, o)
	local a, b = sbyte(s, o, o + 1)
	return a + b * 256
end
local function u32(s, o)
	local a, b, c, d = sbyte(s, o, o + 3)
	return a + b * 256 + c * 65536 + d * 16777216
end

FS.Packed = "data_static/q3map/"                      -- GAME
FS.UserDir = "q3map/"                                 -- DATA
FS.PakDirs = FS.PakDirs or { { "maps/", "GAME" }, { "q3map/", "DATA" }, { "q3map/baseq3/", "DATA" } }  -- folders searched for .pk3

FS.Paks = FS.Paks or {}     -- { path, pathID, name, count }
FS.Index = FS.Index or {}   -- lower-case file name -> { pak, offset(local header), csize, usize, method }
FS.Mounted = FS.Mounted or false

local function readAt(f, pos, n)
	f:Seek(pos)
	return f:Read(n)
end

-- reads the central directory of one pk3; returns the number of files indexed, or nil + error
local function indexPak(pak)
	local f = file.Open(pak.path, "rb", pak.pathID)
	if not f then return nil, "cannot open" end
	local size = f:Size()
	local tailLen = math.min(size, 65557)
	local tail = readAt(f, size - tailLen, tailLen)
	if not tail or #tail < 22 then f:Close() return nil, "too short" end
	local eocd
	for i = #tail - 21, 1, -1 do
		if sbyte(tail, i) == 0x50 and sbyte(tail, i + 1) == 0x4B and sbyte(tail, i + 2) == 0x05 and sbyte(tail, i + 3) == 0x06 then
			eocd = i
			break
		end
	end
	if not eocd then f:Close() return nil, "no zip directory" end
	local total = u16(tail, eocd + 10)
	local cdSize, cdOffset = u32(tail, eocd + 12), u32(tail, eocd + 16)
	local cd = readAt(f, cdOffset, cdSize)
	f:Close()
	if not cd or #cd < cdSize then return nil, "truncated directory" end
	local o, n = 1, 0
	for _ = 1, total do
		if u32(cd, o) ~= 0x02014B50 then break end
		local method = u16(cd, o + 10)
		local csize, usize = u32(cd, o + 20), u32(cd, o + 24)
		local nlen, elen, clen = u16(cd, o + 28), u16(cd, o + 30), u16(cd, o + 32)
		local name = lower(ssub(cd, o + 46, o + 45 + nlen))
		name = string.gsub(name, "\\", "/")
		if ssub(name, -1) ~= "/" then
			FS.Index[name] = { pak = pak, offset = u32(cd, o + 42), csize = csize, usize = usize, method = method }
			n = n + 1
		end
		o = o + 46 + nlen + elen + clen
	end
	return n
end

local function norm(path)
	path = lower(string.gsub(path, "\\", "/"))
	if ssub(path, 1, 1) == "/" then path = ssub(path, 2) end
	return path
end

-- (re)scan for user .pk3 archives. Returns true when there is anything to play.
function FS.Mount()
	FS.Paks, FS.Index = {}, {}
	for _, dir in ipairs(FS.PakDirs) do
		local found = file.Find(dir[1] .. "*.pk3", dir[2]) or {}
		table.sort(found, function(a, b) return lower(a) < lower(b) end)
		for _, name in ipairs(found) do
			local pak = { path = dir[1] .. name, pathID = dir[2], name = name }
			local n, err = indexPak(pak)
			if n then
				pak.count = n
				FS.Paks[#FS.Paks + 1] = pak
			else
				print("[Q3 Maps] skipped " .. pak.path .. ": " .. tostring(err))
			end
		end
	end
	FS.FileCount = 0
	for _ in pairs(FS.Index) do FS.FileCount = FS.FileCount + 1 end
	FS.PackedMaps = #(file.Find(FS.Packed .. "maps/*.bsp.dat", "GAME") or {})
	FS.Mounted = FS.PackedMaps > 0 or #FS.Paks > 0 or #(file.Find(FS.UserDir .. "maps/*.bsp", "DATA") or {}) > 0
	return FS.Mounted
end

local function readWhole(path, id)
	local f = file.Open(path, "rb", id)
	if not f then return nil end
	local s = f:Read(f:Size()) or ""
	f:Close()
	return s
end

function FS.Exists(path)
	path = norm(path)
	return file.Exists(FS.UserDir .. path, "DATA") or FS.Index[path] ~= nil
		or file.Exists(FS.Packed .. path .. ".dat", "GAME") or file.Exists(FS.Packed .. path .. ".txt", "GAME")
		or (ssub(path, -4) == ".txt" and file.Exists(FS.Packed .. path, "GAME"))
end

-- the whole file as a string, or nil
function FS.Read(path)
	path = norm(path)
	if file.Exists(FS.UserDir .. path, "DATA") then
		local s = readWhole(FS.UserDir .. path, "DATA")
		if s then return s end
	end
	local e = FS.Index[path]
	if e then
		local f = file.Open(e.pak.path, "rb", e.pak.pathID)
		if not f then return nil end
		local hdr = readAt(f, e.offset, 30)
		if not hdr or #hdr < 30 or u32(hdr, 1) ~= 0x04034B50 then f:Close() return nil end
		local dataPos = e.offset + 30 + u16(hdr, 27) + u16(hdr, 29)
		local raw = e.csize > 0 and readAt(f, dataPos, e.csize) or ""
		f:Close()
		if e.method == 0 then return raw end
		if e.method == 8 then
			local ok, out = pcall(Q3MAP.Inflate, raw, e.usize)
			if ok then return out end
			print("[Q3 Maps] " .. path .. ": " .. tostring(out))
		end
		return nil
	end
	-- packed in the addon
	if file.Exists(FS.Packed .. path .. ".dat", "GAME") then
		local s = readWhole(FS.Packed .. path .. ".dat", "GAME")
		return s and util.Decompress(s) or nil
	end
	if file.Exists(FS.Packed .. path .. ".txt", "GAME") then return readWhole(FS.Packed .. path .. ".txt", "GAME") end
	if ssub(path, -4) == ".txt" and file.Exists(FS.Packed .. path, "GAME") then return readWhole(FS.Packed .. path, "GAME") end
	return nil
end

-- an image inside the user's files / pk3s: a texture named without extension, or with the wrong one, is tried
-- as .tga then .jpg (Quake III's rule). Packed textures are materials, see Q3MAP.TexturePath.
function FS.FindImage(name)
	name = norm(name)
	local stem = string.match(name, "^(.*)%.[a-z0-9]+$") or name
	for _, ext in ipairs({ ".tga", ".jpg" }) do
		if FS.Index[stem .. ext] or file.Exists(FS.UserDir .. stem .. ext, "DATA") then return stem .. ext end
	end
	return nil
end

-- names (lower case, full path) in folder `prefix` ("maps/", "scripts/") ending with suffix, sorted
function FS.Find(prefix, suffix)
	prefix, suffix = norm(prefix), lower(suffix or "")
	local seen, out, pl, sl = {}, {}, #prefix, #suffix
	local function add(name)
		if not seen[name] and (sl == 0 or ssub(name, -sl) == suffix) then
			seen[name] = true
			out[#out + 1] = name
		end
	end
	for name in pairs(FS.Index) do
		if ssub(name, 1, pl) == prefix then add(name) end
	end
	for _, f in ipairs(file.Find(FS.UserDir .. prefix .. "*", "DATA") or {}) do add(prefix .. lower(f)) end
	for _, f in ipairs(file.Find(FS.Packed .. prefix .. "*", "GAME") or {}) do
		f = lower(f)
		if ssub(f, -4) == ".dat" then f = ssub(f, 1, -5)
		elseif ssub(f, -4) == ".txt" and (ssub(f, -11) == ".shader.txt" or ssub(f, -10) == ".arena.txt") then f = ssub(f, 1, -5) end
		add(prefix .. f)
	end
	table.sort(out)
	return out
end

-- playable maps: { name, bsp, thumb (material path of the map-list icon) or levelshot (image in a pk3),
-- longname, type, custom = true when it is not one of the packed maps, entry = true when GMod's map list has it }
function FS.Maps()
	local arena = {}
	local function parseArenas(text)
		for block in string.gmatch(text, "%b{}") do
			local info = {}
			for k, v in string.gmatch(block, "([%w_]+)%s+\"([^\"]*)\"") do info[lower(k)] = v end
			if info.map then arena[lower(info.map)] = info end
		end
	end
	local txt = FS.Read("scripts/arenas.txt")
	if txt then parseArenas(txt) end
	for _, f in ipairs(FS.Find("scripts/", ".arena")) do
		local t = FS.Read(f)
		if t then parseArenas(t) end
	end
	local maps = {}
	for _, bsp in ipairs(FS.Find("maps/", ".bsp")) do
		local name = string.match(bsp, "^maps/([^/]+)%.bsp$")
		if name then
			local a = arena[name] or {}
			local custom = FS.Index[bsp] ~= nil or file.Exists(FS.UserDir .. bsp, "DATA")
			maps[#maps + 1] = { name = name, bsp = bsp, longname = a.longname, type = a.type, bots = a.bots, custom = custom,
				thumb = file.Exists("maps/thumb/" .. name .. ".png", "GAME") and ("maps/thumb/" .. name .. ".png") or nil,
				levelshot = FS.FindImage("levelshots/" .. name),
				entry = file.Exists("maps/" .. name .. ".bsp", "GAME") }
		end
	end
	return maps
end
