#!/usr/bin/env python3
"""
generateDefaultTracks.py — generate DefaultTracks.lua, the game music the addon
lists out of the box.

Default mode reads the local WoW install's CASC storage directly (via CascLib,
see scripts/casclib.py), so nothing has to be exported first:
  - The community listfile names every file under sound/music/ with its
    FileDataID.
  - Each product's storage (default: retail "wow" and WoW Forever "wowf") says
    which of those files the game actually ships.
  - The duration is read from the first few KB of each MP3 (the end, for Ogg).

--export keeps the older mode: scan a wow.export music folder of MP3s, with
resource IDs from its TrackPaths.txt.

Either way, a track already in DefaultTracks.lua keeps its name, title, artist
and album: players' event assignments refer to tracks by name, so renaming one
would silently unassign it. Tracks already listed but no longer found are kept
as they are (pass --prune to drop them).

Call format (6th param is the numeric resource ID):
    Soundtrack.Library.AddDefaultTrack("folder\\name", <seconds>, "name", "artist", "album", <id>)

Usage (from project root):
    python scripts/generateDefaultTracks.py --casclib PATH/libCascLib.dll
    python scripts/generateDefaultTracks.py --export [--music PATH]

Options:
    --casclib PATH   CascLib shared library (default: $CASCLIB_DLL)
    --wow-path PATH  WoW root folder (default per OS, as in package.py)
    --products LIST  Comma-separated CASC products (default: wow,wowf)
    --listfile PATH  Community listfile CSV (default: download to
                     ~/.cache/soundtrack/community-listfile.csv, reused after)
    --refresh-listfile  Download the listfile again even if cached
    --prune          Drop listed tracks no product ships any more
    --export         Use a wow.export folder instead of CASC
    --music PATH     wow.export music folder (default: ~/wow.export/sound/music)
    --lua   PATH     Output DefaultTracks.lua (default: src/Soundtrack/DefaultTracks.lua)
"""

import argparse
import os
import re
import sys
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).parent.parent

DEFAULT_MUSIC_DIR = Path.home() / "wow.export" / "sound" / "music"
DEFAULT_TRACKS_LUA = ROOT / "src" / "Soundtrack" / "DefaultTracks.lua"
DEFAULT_LISTFILE = Path.home() / ".cache" / "soundtrack" / "community-listfile.csv"
LISTFILE_URL = "https://github.com/wowdev/wow-listfile/releases/latest/download/community-listfile.csv"
DEFAULT_WOW_PATH = {
    "darwin": "/Applications/World of Warcraft",
    "win32": r"C:\World of Warcraft",
    "linux": "/mnt/c/World of Warcraft",
}
MUSIC_PREFIX = "sound/music/"

TRACK_RE = re.compile(
    r'Soundtrack\.Library\.AddDefaultTrack\("([^"]+)",\s*(\d+),\s*"([^"]*)",\s*"([^"]*)",\s*"([^"]*)"(?:,\s*(\d+))?\)'
)


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

def normalise_key(path: str) -> str:
    """Lowercase, no spaces, forward slashes, no leading sound/music/, no extension."""
    p = path.replace('\\', '/')
    p = re.sub(r'^sound/music/', '', p, flags=re.IGNORECASE)
    p = re.sub(r'\.(mp3|ogg)$', '', p, flags=re.IGNORECASE)
    return p.lower().replace(' ', '')


def infer_album(rel_path: str) -> str:
    """'WoW12.0' from a version in the path, 'WoW Forever' for Forever's folder."""
    if rel_path.replace('\\', '/').lower().startswith("forever/"):
        return "WoW Forever"
    m = re.search(r'(\d+\.\d+(?:\.\d+)?)', rel_path)
    return f"WoW{m.group(1)}" if m else "None"


def escape_lua_string(s: str) -> str:
    """Escape characters incompatible with Lua double-quoted strings."""
    s = s.replace('\\', '\\\\')  # Must be first
    s = s.replace('"', '\\"')
    s = s.replace('\n', '\\n')
    s = s.replace('\r', '\\r')
    s = s.replace('\0', '\\0')
    return s


def lua_key(rel_no_ext: str) -> str:
    """The track name as written in the Lua source: backslash-separated, escaped."""
    return rel_no_ext.replace('/', '\\').replace('\\', '\\\\')


class Track:
    __slots__ = ("key", "length", "title", "artist", "album", "res_id")

    def __init__(self, key, length, title, artist, album, res_id):
        self.key, self.length, self.title = key, length, title
        self.artist, self.album, self.res_id = artist, album, res_id


def load_existing(lua_path: Path) -> list:
    """Tracks already in DefaultTracks.lua, in file order (key stays Lua-escaped)."""
    if not lua_path.exists():
        return []
    tracks = []
    for m in TRACK_RE.finditer(lua_path.read_text(encoding="utf-8")):
        tracks.append(Track(m.group(1), int(m.group(2)), m.group(3), m.group(4),
                            m.group(5), int(m.group(6) or 0)))
    return tracks


def walk_order(key: str):
    """Sort key matching a sorted os.walk: a folder's files before its subfolders."""
    parts = key.split('\\\\')
    return [(1, p) for p in parts[:-1]] + [(0, parts[-1])]


def write_lua(lua_path: Path, tracks: list) -> None:
    lines = ["function Soundtrack_LoadDefaultTracks()"]
    for t in tracks:
        lines.append(
            f'    Soundtrack.Library.AddDefaultTrack("{t.key}", {t.length}, "{escape_lua_string(t.title)}", '
            f'"{escape_lua_string(t.artist)}", "{escape_lua_string(t.album)}", {t.res_id})'
        )
    lines.append("end")
    lines.append("")
    lua_path.write_text("\n".join(lines), encoding="utf-8")


# ---------------------------------------------------------------------------
# CASC mode
# ---------------------------------------------------------------------------

def load_music_listfile(path: Path, refresh: bool) -> dict:
    """FileDataID -> path under sound/music/ (without the prefix), from the listfile."""
    if refresh or not path.exists():
        path.parent.mkdir(parents=True, exist_ok=True)
        print(f"Downloading community listfile to {path}...")
        tmp = path.with_suffix(".part")
        urllib.request.urlretrieve(LISTFILE_URL, tmp)
        tmp.replace(path)
    music = {}
    with path.open(encoding="utf-8", errors="replace") as fh:
        for line in fh:
            fid, _, name = line.rstrip("\n").partition(";")
            if name.startswith(MUSIC_PREFIX) and name.endswith((".mp3", ".ogg")) and fid.isdigit():
                music[int(fid)] = name[len(MUSIC_PREFIX):]
    return music


def generate_from_casc(args, existing: list) -> list:
    sys.path.insert(0, str(Path(__file__).parent))
    import casclib

    dll = args.casclib or os.environ.get("CASCLIB_DLL")
    if not dll:
        sys.exit("ERROR: pass --casclib or set CASCLIB_DLL to CascLib's shared library "
                 "(build steps are in scripts/casclib.py), or use --export.")
    if not Path(dll).exists():
        sys.exit(f"ERROR: CascLib not found: {dll}")
    wow_root = args.wow_path or DEFAULT_WOW_PATH.get(sys.platform, DEFAULT_WOW_PATH["linux"])
    products = [p.strip() for p in args.products.split(",") if p.strip()]

    music = load_music_listfile(Path(args.listfile), args.refresh_listfile)
    print(f"  {len(music)} music files named in the listfile")
    lib = casclib.load(os.path.abspath(dll))

    by_id = {t.res_id: t for t in existing if t.res_id}
    taken_keys = {t.key.lower() for t in existing}
    wanted = set(music) | set(by_id)
    lengths, shipped, failed = {}, set(), []

    for product in products:
        start = time.time()
        with casclib.CascStorage(lib, wow_root, product) as storage:
            present = storage.file_ids()
            todo = sorted(f for f in wanted if f in present and f not in lengths)
            shipped.update(f for f in wanted if f in present)
            print(f"{product}: {len(present)} files, {len(todo)} music files to measure")
            for fid in todo:
                f = storage.open(fid)
                if f is None:
                    continue  # listed but not downloaded locally; another product may have it
                with f:
                    try:
                        lengths[fid] = max(0, round(casclib.audio_duration(f)))
                    except (OSError, ValueError, KeyError, IndexError) as e:
                        failed.append((fid, str(e)))
        print(f"  done in {time.time() - start:.0f}s")

    tracks, added, updated, kept_missing, pruned = [], 0, 0, 0, 0
    for t in existing:
        if t.res_id and t.res_id in shipped:
            new_len = lengths.get(t.res_id, t.length)
            if new_len and new_len != t.length:
                updated += 1
                t.length = new_len
            tracks.append(t)
        elif args.prune and t.res_id:
            pruned += 1
        else:
            kept_missing += 1
            tracks.append(t)

    unmeasured = []
    for fid in sorted(set(music) - set(by_id)):
        if fid not in shipped:
            continue
        if not lengths.get(fid):
            # The root lists it but it isn't stored locally (or can't be read):
            # a 0-second track would break playlist timing, so leave it out.
            unmeasured.append(f"{fid} {music[fid]}")
            continue
        rel = music[fid].rsplit(".", 1)[0]
        key = lua_key(rel)
        if key.lower() in taken_keys:  # same path, different file: keep both
            key = lua_key(f"{rel}_{fid}")
        taken_keys.add(key.lower())
        stem = rel.rsplit("/", 1)[-1]
        tracks.append(Track(key, lengths[fid], stem, "None", infer_album(rel), fid))
        added += 1

    tracks.sort(key=lambda t: walk_order(t.key))
    print(f"\n{added} new tracks, {updated} lengths corrected, "
          f"{kept_missing} listed tracks not found in {'/'.join(products)} (kept)"
          + (f", {pruned} pruned" if pruned else ""))
    if failed:
        print(f"WARNING: could not read the audio of {len(failed)} files:")
        for fid, err in failed[:10]:
            print(f"  {fid}: {err}")
    if unmeasured:
        print(f"Skipped {len(unmeasured)} new tracks with no measurable length (not stored locally?):")
        for line in unmeasured[:10]:
            print(f"  {line}")
    zero = sum(1 for t in tracks if t.length == 0)
    if zero:
        print(f"WARNING: {zero} listed tracks still have length 0")
    return tracks


# ---------------------------------------------------------------------------
# wow.export mode
# ---------------------------------------------------------------------------

def load_track_ids(music_dir: Path) -> dict:
    """Load TrackPaths.txt -> normalised_key: resource_id."""
    txt = music_dir / "TrackPaths.txt"
    if not txt.exists():
        print(f"WARNING: TrackPaths.txt not found at {txt}. Resource IDs will be 0.")
        return {}
    ids = {}
    with txt.open(encoding="utf-8", errors="replace") as fh:
        for line in fh:
            m = re.match(r'^(.+);(\d+)$', line.rstrip("\n"))
            if m:
                ids.setdefault(normalise_key(m.group(1)), int(m.group(2)))
    return ids


def generate_from_export(args, existing: list) -> list:
    try:
        from mutagen.mp3 import MP3
    except ImportError:
        sys.exit("ERROR: --export needs mutagen. Install it with: pip install mutagen")

    music_dir = Path(args.music)
    if not music_dir.exists():
        sys.exit(f"ERROR: Music folder not found: {music_dir}")
    track_ids = load_track_ids(music_dir)
    print(f"  {len(track_ids)} entries in TrackPaths.txt")
    meta = {normalise_key(re.sub(r'////.*$', '', t.key.replace('\\\\', '\\'))): t for t in existing}

    tracks = []
    for root, dirs, files in os.walk(music_dir):
        dirs.sort()
        for fname in sorted(files):
            if not fname.lower().endswith(".mp3"):
                continue
            abs_path = Path(root) / fname
            rel_no_ext = str(abs_path.relative_to(music_dir).with_suffix(""))
            norm = normalise_key(rel_no_ext)
            try:
                duration = max(0, round(MP3(str(abs_path)).info.length))
            except Exception:
                duration = 0
            album = infer_album(rel_no_ext)
            if norm in meta:
                title, artist, old_album = meta[norm].title, meta[norm].artist, meta[norm].album
                album = album if old_album == "None" else old_album
            else:
                title, artist = re.sub(r'_\d+$', '', Path(rel_no_ext).name), "None"
            tracks.append(Track(lua_key(rel_no_ext.replace(os.sep, "/")), duration, title,
                                artist, album, track_ids.get(norm, 0)))
    return tracks


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--casclib", help="CascLib shared library (default: $CASCLIB_DLL)")
    parser.add_argument("--wow-path", help="WoW root folder")
    parser.add_argument("--products", default="wow,wowf", help="CASC products to read")
    parser.add_argument("--listfile", default=str(DEFAULT_LISTFILE), help="Community listfile CSV")
    parser.add_argument("--refresh-listfile", action="store_true", help="Re-download the listfile")
    parser.add_argument("--prune", action="store_true", help="Drop tracks no product ships")
    parser.add_argument("--export", action="store_true", help="Read a wow.export folder instead of CASC")
    parser.add_argument("--music", default=str(DEFAULT_MUSIC_DIR), help="wow.export sound/music folder")
    parser.add_argument("--lua", default=str(DEFAULT_TRACKS_LUA), help="Output DefaultTracks.lua")
    args = parser.parse_args()

    lua_path = Path(args.lua)
    existing = load_existing(lua_path)
    print(f"{len(existing)} tracks in {lua_path.name}")

    tracks = generate_from_export(args, existing) if args.export else generate_from_casc(args, existing)

    write_lua(lua_path, tracks)
    print(f"Wrote {len(tracks)} tracks to {lua_path}")


if __name__ == "__main__":
    main()
