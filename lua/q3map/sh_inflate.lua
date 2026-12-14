-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III Mount: DEFLATE decompressor (RFC 1951) in plain Lua, for reading .pk3 (zip) members.
-- GMod's util.Decompress is LZMA only, so the zip "deflate" method needs its own inflater.
-- Written for LuaJIT (bit library); tools/test runs it under stock Lua with a bit shim.

Q3MAP = Q3MAP or {}

local band, rshift, lshift = bit.band, bit.rshift, bit.lshift
local sbyte, schar, tconcat = string.byte, string.char, table.concat
local unpack = unpack or table.unpack

local LEN_BASE = { 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258 }
local LEN_EXTRA = { 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0 }
local DIST_BASE = { 1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577 }
local DIST_EXTRA = { 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13 }
local CL_ORDER = { 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 }

local FAST = 9 -- bits resolved by one table lookup

local function reverse(code, len)
	local r = 0
	for _ = 1, len do
		r = r * 2 + code % 2
		code = (code - code % 2) / 2
	end
	return r
end

-- canonical Huffman table from code lengths (lengths[0..n-1]).
-- fast[bits] = sym * 16 + len for codes up to FAST bits; longer codes walk count/symbol arrays.
local function build(lengths, n)
	local count, offs, syms = {}, {}, {}
	for i = 0, 15 do count[i] = 0 end
	for i = 0, n - 1 do count[lengths[i]] = count[lengths[i]] + 1 end
	count[0] = 0
	offs[1] = 0
	for i = 1, 14 do offs[i + 1] = offs[i] + count[i] end
	for i = 0, n - 1 do
		local l = lengths[i]
		if l ~= 0 then
			syms[offs[l]] = i
			offs[l] = offs[l] + 1
		end
	end
	local fast = {}
	local code, idx = 0, 0
	for len = 1, 15 do
		for _ = 1, count[len] do
			if len <= FAST then
				local r = reverse(code, len)
				local v = syms[idx] * 16 + len
				for k = r, lshift(1, FAST) - 1, lshift(1, len) do fast[k] = v end
			end
			code = code + 1
			idx = idx + 1
		end
		code = code * 2
	end
	return { count = count, syms = syms, fast = fast }
end

local fixedLit, fixedDist

-- data: the raw deflate stream; returns the decompressed string
function Q3MAP.Inflate(data, expected)
	local pos, bitbuf, bitcnt = 1, 0, 0
	local dlen = #data
	local win, wpos = {}, 0        -- 32K sliding window
	local pend, pn = {}, 0         -- bytes not yet turned into a string
	local parts, np = {}, 0

	local function need(n)
		while bitcnt < n do
			local b = sbyte(data, pos) or 0
			pos = pos + 1
			bitbuf = bitbuf + b * 2 ^ bitcnt
			bitcnt = bitcnt + 8
		end
	end
	local function getbits(n)
		if n == 0 then return 0 end
		need(n)
		local m = 2 ^ n
		local v = bitbuf % m
		bitbuf = (bitbuf - v) / m
		bitcnt = bitcnt - n
		return v
	end
	local function decode(h)
		need(1)
		if bitcnt < FAST and pos <= dlen then need(FAST) end
		local v = h.fast[bitbuf % 512]
		if v then
			local len = v % 16
			if len <= bitcnt then
				local m = 2 ^ len
				bitbuf = (bitbuf - bitbuf % m) / m
				bitcnt = bitcnt - len
				return (v - len) / 16
			end
		end
		-- slow path: bit by bit (codes longer than FAST, or the tail of the stream)
		local code, first, index = 0, 0, 0
		local count, syms = h.count, h.syms
		for len = 1, 15 do
			need(1)
			local b = bitbuf % 2
			bitbuf = (bitbuf - b) / 2
			bitcnt = bitcnt - 1
			code = code + b
			local c = count[len]
			if code - c < first then return syms[index + (code - first)] end
			index = index + c
			first = (first + c) * 2
			code = code * 2
		end
		error("inflate: bad Huffman code")
	end
	local function flush()
		if pn > 0 then
			np = np + 1
			parts[np] = schar(unpack(pend, 1, pn))
			pn = 0
		end
	end
	local function put(b)
		win[wpos] = b
		wpos = band(wpos + 1, 32767)
		pn = pn + 1
		pend[pn] = b
		if pn >= 4096 then flush() end
	end

	local final
	repeat
		final = getbits(1)
		local kind = getbits(2)
		if kind == 0 then
			-- drop the rest of the current byte; whole bytes read ahead go back to the stream
			pos = pos - (bitcnt - bitcnt % 8) / 8
			bitbuf, bitcnt = 0, 0
			local len = sbyte(data, pos) + sbyte(data, pos + 1) * 256
			pos = pos + 4
			flush()
			local s = string.sub(data, pos, pos + len - 1)
			pos = pos + len
			np = np + 1
			parts[np] = s
			-- keep the window in step (only the last 32K matters)
			local from = len > 32768 and len - 32767 or 1
			for i = from, len do
				win[wpos] = sbyte(s, i)
				wpos = band(wpos + 1, 32767)
			end
		elseif kind == 1 or kind == 2 then
			local lit, dist
			if kind == 1 then
				if not fixedLit then
					local l = {}
					for i = 0, 143 do l[i] = 8 end
					for i = 144, 255 do l[i] = 9 end
					for i = 256, 279 do l[i] = 7 end
					for i = 280, 287 do l[i] = 8 end
					fixedLit = build(l, 288)
					local d = {}
					for i = 0, 29 do d[i] = 5 end
					fixedDist = build(d, 30)
				end
				lit, dist = fixedLit, fixedDist
			else
				local hlit, hdist, hclen = getbits(5) + 257, getbits(5) + 1, getbits(4) + 4
				local cl = {}
				for i = 0, 18 do cl[i] = 0 end
				for i = 1, hclen do cl[CL_ORDER[i]] = getbits(3) end
				local clh = build(cl, 19)
				local lens, n = {}, 0
				while n < hlit + hdist do
					local sym = decode(clh)
					if sym < 16 then
						lens[n] = sym
						n = n + 1
					else
						local rep, val = 0, 0
						if sym == 16 then
							val = lens[n - 1]
							rep = 3 + getbits(2)
						elseif sym == 17 then
							rep = 3 + getbits(3)
						else
							rep = 11 + getbits(7)
						end
						for _ = 1, rep do
							lens[n] = val
							n = n + 1
						end
					end
				end
				local dl = {}
				for i = 0, hdist - 1 do dl[i] = lens[hlit + i] end
				lit, dist = build(lens, hlit), build(dl, hdist)
			end
			while true do
				local sym = decode(lit)
				if sym < 256 then
					put(sym)
				elseif sym == 256 then
					break
				else
					sym = sym - 256
					local len = LEN_BASE[sym] + getbits(LEN_EXTRA[sym])
					local ds = decode(dist) + 1
					local d = DIST_BASE[ds] + getbits(DIST_EXTRA[ds])
					local from = band(wpos - d, 32767)
					for _ = 1, len do
						local b = win[from]
						from = band(from + 1, 32767)
						win[wpos] = b
						wpos = band(wpos + 1, 32767)
						pn = pn + 1
						pend[pn] = b
					end
					if pn >= 4096 then flush() end
				end
			end
		else
			error("inflate: bad block type")
		end
	until final == 1
	flush()
	local out = tconcat(parts)
	if expected and #out ~= expected then error("inflate: size mismatch " .. #out .. " / " .. expected) end
	return out
end
