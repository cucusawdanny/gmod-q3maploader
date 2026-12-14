#!/usr/bin/env python3
# Quake III Arena Maps for Garry's Mod
# Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
# Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
# Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
# Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
# GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
# (in the addon package: data_static/q3map/license.txt and credits.txt).

"""Packs the Quake III Arena maps into this addon, so it runs them without a Quake III install.

    py -3 -I tools/build_content.py "<Quake 3 Arena>/baseq3" [--npc "<NPC pack folder>"]

Reads id Software's pak0.pk3 ... pak8.pk3 of the given folder (later ones override earlier ones, like the game;
custom map archives in the folder are ignored) and writes into the addon:

  data_static/q3map/maps/<name>.bsp.dat   the Quake III .bsp, LZMA (GMod's util.Decompress reads it)
  data_static/q3map/maps/<name>.aas.dat   the map's bot navigation file, LZMA
  data_static/q3map/scripts/*.txt         shader scripts and arena lists, as text
  materials/q3map/<quake path>.jpg|png    map textures (TGA becomes PNG). Images the NPC pack already ships
                                          (materials/q3npc/<same path>) are left out: the addon uses those.
  sound/q3map/<quake path>.wav            map sounds (target_speaker noises, sound/movers/), the same way left
                                          out when the NPC pack ships them (sound/q3npc/<same path>).
                                          --sounds-only rewrites only these.
  maps/<name>.bsp                         GMod map-list entry: a copy of the empty carrier level q3map_void.bsp
  maps/thumb/<name>.png                   its icon, from the level shot
  gamemodes/quake3/                       sandbox under the name "Quake 3": gives the map list that category

id Software's game data stays copyrighted; the addon's owner decides what is published.
"""
import argparse
import io
import lzma
import re
import os
import shutil
import sys
import zipfile

from PIL import Image

ADDON = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SKIP_MAPS = {"test_bigbox"}  # id's empty test box: no level shot, nothing to play
IMAGE_DIRS = ("textures/", "env/", "models/mapobjects/", "gfx/misc/", "sprites/")


def write(rel, data):
    path = os.path.join(ADDON, rel.replace("/", os.sep))
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(data)


def lzma_alone(data):
    # GMod's util.Decompress wants the uncompressed size in the header (bytes 5-12); Python writes "unknown" there
    out = lzma.compress(data, format=lzma.FORMAT_ALONE, preset=9)
    return out[:5] + len(data).to_bytes(8, "little") + out[13:]


def map_noises(bsp):
    """The sounds a map's entities name: every "noise" key (target_speaker, func_timer, movers' loops)."""
    if bsp[:4] != b"IBSP":
        return set()
    ofs = int.from_bytes(bsp[8:12], "little")
    ln = int.from_bytes(bsp[12:16], "little")
    text = bsp[ofs:ofs + ln].decode("latin-1", "replace")
    out = set()
    for m in re.finditer(r'"noise"\s+"([^"]+)"', text):
        n = m.group(1).lower().replace("\\", "/")
        if not n.startswith("*"):  # (*falling1.wav: the activator's own player sound)
            out.add(n if n.startswith("sound/") else "sound/" + n)
    return out


def pack_sounds(files, read, npc):
    """sound/q3map/<quake path>: the map sounds the NPC pack does not ship (sound/q3npc/<same path>): what the
    maps' entities name, and Quake III's mover sounds (doors, plats, buttons: sound/movers/)."""
    shutil.rmtree(os.path.join(ADDON, "sound", "q3map"), ignore_errors=True)
    wanted = set()
    for name in files:
        if name.startswith("maps/") and name.endswith(".bsp") and name.count("/") == 1 and name[5:-4] not in SKIP_MAPS:
            wanted |= map_noises(read(name))
        if name.startswith("sound/movers/") and name.endswith(".wav"):
            wanted.add(name)
    kept = shipped = missing = size = 0
    for s in sorted(wanted):
        rel = s[len("sound/"):]
        if os.path.exists(os.path.join(npc, "sound", "q3npc", rel.replace("/", os.sep))):
            shipped += 1
            continue
        if s not in files:
            missing += 1
            print("  sound not in the pk3s:", s)
            continue
        data = read(s)
        write("sound/q3map/" + rel, data)
        kept += 1
        size += len(data)
    print(f"{kept} sounds ({size / 1e6:.1f} MB), {shipped} already in the NPC pack, {missing} missing")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("baseq3")
    ap.add_argument("--npc", default=os.path.join(os.path.dirname(ADDON), "quake 3 npcs"),
                    help="the NPC pack's folder (its packed textures are not duplicated)")
    ap.add_argument("--sounds-only", action="store_true", help="only (re)write sound/q3map/ (map sounds)")
    args = ap.parse_args()

    files = {}  # lower-case name -> (zip, info)
    # only id Software's own archives (pak0.pk3 ... pak8.pk3): anything else in the folder is a custom map,
    # which is not packed (players add those themselves, see the README)
    for pk in sorted(f for f in os.listdir(args.baseq3) if re.fullmatch(r"pak\d+\.pk3", f.lower())):
        z = zipfile.ZipFile(os.path.join(args.baseq3, pk))
        for info in z.infolist():
            if not info.is_dir():
                files[info.filename.lower().replace("\\", "/")] = (z, info)
    if not files:
        sys.exit("no .pk3 in " + args.baseq3)

    def read(name):
        z, info = files[name]
        return z.read(info)

    pack_sounds(files, read, args.npc)
    if args.sounds_only:
        print("done (sounds only)")
        return

    for d in ("data_static/q3map", "materials/q3map", "maps/thumb"):
        shutil.rmtree(os.path.join(ADDON, d.replace("/", os.sep)), ignore_errors=True)
    for f in os.listdir(os.path.join(ADDON, "maps")):  # old map-list entries (all but the carrier level itself)
        if f.lower().endswith(".bsp") and f.lower() != "q3map_void.bsp":
            os.remove(os.path.join(ADDON, "maps", f))

    # maps + navigation
    maps, raw, packed = [], 0, 0
    for name in sorted(files):
        if name.startswith("maps/") and name.count("/") == 1 and (name.endswith(".bsp") or name.endswith(".aas"))                 and name[5:-4] not in SKIP_MAPS:
            data = read(name)
            out = lzma_alone(data)
            write("data_static/q3map/" + name + ".dat", out)
            raw += len(data)
            packed += len(out)
            if name.endswith(".bsp"):
                maps.append(name[5:-4])
    maps = [m for m in maps if m not in SKIP_MAPS]
    print(f"{len(maps)} maps: {raw / 1e6:.0f} MB -> {packed / 1e6:.0f} MB")

    # shader scripts, arena lists
    n = 0
    for name in sorted(files):
        if name.startswith("scripts/") and (name.endswith(".shader") or name.endswith(".arena") or name == "scripts/arenas.txt"):
            write("data_static/q3map/" + (name if name.endswith(".txt") else name + ".txt"), read(name))
            n += 1
    print(f"{n} scripts")

    # textures the NPC pack does not have
    kept = skipped = size = 0
    for name in sorted(files):
        if not name.startswith(IMAGE_DIRS) or not name.endswith((".jpg", ".tga")):
            continue
        stem = name[:-4]
        if any(os.path.exists(os.path.join(args.npc, "materials", "q3npc", (stem + e).replace("/", os.sep))) for e in (".jpg", ".png")):
            skipped += 1
            continue
        data = read(name)
        if name.endswith(".jpg"):
            if stem + ".tga" in files:
                continue  # Quake III prefers the .tga of a pair
            out, ext = data, ".jpg"
        else:
            try:
                img = Image.open(io.BytesIO(data))
                img = img.convert("RGBA" if img.mode in ("RGBA", "LA", "P") else "RGB")
                buf = io.BytesIO()
                img.save(buf, "PNG", optimize=True)
                out, ext = buf.getvalue(), ".png"
            except Exception as e:  # a broken image in the pk3: the map falls back to no texture
                print("  skipped", name, e)
                continue
        write("materials/q3map/" + stem + ext, out)
        kept += 1
        size += len(out)
    print(f"{kept} textures ({size / 1e6:.0f} MB), {skipped} already in the NPC pack")

    # map-list entries
    void = os.path.join(ADDON, "maps", "q3map_void.bsp")
    if not os.path.exists(void):
        sys.exit("maps/q3map_void.bsp is missing (build it from tools/void/q3map_void.vmf)")
    thumbs = 0
    for m in maps:
        shutil.copyfile(void, os.path.join(ADDON, "maps", m + ".bsp"))
        for ext in (".jpg", ".tga"):
            shot = "levelshots/" + m + ext
            if shot in files:
                img = Image.open(io.BytesIO(read(shot))).convert("RGB").resize((256, 256), Image.LANCZOS)
                buf = io.BytesIO()
                img.save(buf, "PNG", optimize=True)
                write("maps/thumb/" + m + ".png", buf.getvalue())
                thumbs += 1
                break
    # the one entry for all custom maps: opens the custom map menu (lua/q3map/cl_menu.lua, sh_custom.lua)
    shutil.copyfile(void, os.path.join(ADDON, "maps", "q3_custom_maps.bsp"))
    shutil.copyfile(os.path.join(ADDON, "tools", "q3_custom_maps.png"), os.path.join(ADDON, "maps", "thumb", "q3_custom_maps.png"))
    # (an earlier version shipped slot entries q3_custom_1 .. 8: gone)
    for n in range(1, 9):
        for p in (os.path.join(ADDON, "maps", f"q3_custom_{n}.bsp"), os.path.join(ADDON, "maps", "thumb", f"q3_custom_{n}.png")):
            if os.path.exists(p):
                os.remove(p)
    print(f"{len(maps)} map-list entries, {thumbs} icons")

    # the "Quake 3" map category
    # (^q3_ : the entries the addon makes at run time for the user's custom maps, lua/q3map/sh_custom.lua)
    patterns = "^q3_|" + "|".join("^" + m.replace("-", "%-") + "$" for m in maps)
    write("gamemodes/quake3/quake3.txt", (
        '"quake3"\r\n{\r\n\t"base"\t\t"sandbox"\r\n\t"title"\t\t"Quake 3 Arena"\r\n\t"category"\t"pvp"\r\n'
        f'\t"maps"\t\t"{patterns}"\r\n\t"menusystem"\t"1"\r\n}}\r\n').encode())
    # the gamemode code is in the repository (with its notices and later changes): only check it is there
    for f in ("shared.lua", "init.lua", "cl_init.lua"):
        if not os.path.exists(os.path.join(ADDON, "gamemodes", "quake3", "gamemode", f)):
            sys.exit("gamemodes/quake3/gamemode/" + f + " is missing (restore it from the repository)")
    icon = Image.new("RGBA", (24, 24), (60, 8, 4, 255))
    from PIL import ImageDraw
    d = ImageDraw.Draw(icon)
    d.ellipse((3, 2, 20, 17), outline=(230, 90, 20, 255), width=2)
    d.line((12, 1, 12, 23), fill=(230, 90, 20, 255), width=2)
    buf = io.BytesIO()
    icon.save(buf, "PNG")
    write("gamemodes/quake3/icon24.png", buf.getvalue())
    # the license and credits travel inside the .gma (gmad takes no LICENSE file)
    for src, dst in (("LICENSE", "license.txt"), ("CREDITS.txt", "credits.txt")):
        with open(os.path.join(ADDON, src), "rb") as f:
            write("data_static/q3map/" + dst, f.read())
    print("done")


if __name__ == "__main__":
    main()
