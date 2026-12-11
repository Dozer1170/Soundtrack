#!/usr/bin/env python3
"""
generateBossList.py: generate the bosses the Encounters tab lists for each
version of the game, in every language the game ships.

Names come from the game's own tables, as exported by wago.tools for the
latest build of each product:
  - DungeonEncounter: every boss's encounter ID, name and map. ENCOUNTER_START
    reports the same ID, which is how the addon finds a listed boss in a fight.
  - Map: which maps are dungeons, raids or scenarios (delves included), and
    the continent names world bosses are listed under.
  - AreaTable: the instance's zone name. Saved keys use GetRealZoneText(), which
    is a zone name: "The Deadmines", where the map is called "Deadmines".

A local install only holds the client's own language, so the tables are
downloaded rather than read from CASC. They're cached under
~/.cache/soundtrack/wago/<build>/ and reused after that.

GROUPS below nests instances under further areas, any number deep. Each entry
is a list of AreaTable IDs, outermost first, translated like everything else.

Writes src/Soundtrack/Core/Encounters/BossData/<Version>.lua for each product.

Usage (from project root):
    python scripts/generateBossList.py [--products wow,wowf,wow_classic_era] [--refresh]
"""

import argparse
import csv
import json
import re
import sys
import urllib.request
from pathlib import Path

ROOT = Path(__file__).parent.parent
OUT_DIR = ROOT / "src" / "Soundtrack" / "Core" / "Encounters" / "BossData"
CACHE_DIR = Path.home() / ".cache" / "soundtrack" / "wago"
WAGO = "https://wago.tools"
USER_AGENT = "soundtrack-boss-list-generator"

# Must match Soundtrack.BossList.Locales in BossList.lua: names are stored by position.
LOCALES = ["enUS", "deDE", "esES", "esMX", "frFR", "itIT", "koKR", "ptBR", "ruRU", "zhCN", "zhTW"]

PRODUCTS = {
    "wow": "Retail",
    "wowf": "Forever",
    "wow_classic_era": "Classic",
}

# Map.InstanceType values that have bosses worth listing. World bosses are on
# continent maps ("0") and are listed under the continent: no table the game
# ships records which zone each one is in.
INSTANCE_TYPES = {"0": "world", "1": "dungeon", "2": "raid", "5": "scenario"}

# Encounters that only exist for testing, or are placeholders.
SKIP_WORDS = ("test", "dnt")
SKIP_NAMES = re.compile(r"^\d+\.\d|no longer in use| - world boss", re.IGNORECASE)

# Instances the game names by their map rather than any zone, as checked in-game:
# inside the Stockade, GetRealZoneText() says "Stormwind Stockade", while the
# zone table only has "The Stockade".
USE_MAP_NAME = {
    34,  # Stormwind Stockade
}

# product -> map ID -> AreaTable IDs to nest the instance under, outermost first.
GROUPS = {
    "wow": {},
    "wowf": {},
    "wow_classic_era": {},
}


def fetch(url: str, path: Path, refresh: bool) -> Path:
    if path.exists() and not refresh:
        return path
    path.parent.mkdir(parents=True, exist_ok=True)
    print(f"  downloading {url}")
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(request, timeout=120) as response:
        data = response.read()
    tmp = path.with_suffix(".tmp")
    tmp.write_bytes(data)
    tmp.replace(path)
    return path


def latest_build(product: str, refresh: bool) -> str:
    builds = json.loads(fetch(f"{WAGO}/api/builds", CACHE_DIR / "builds.json", refresh).read_text("utf-8"))
    versions = [b["version"] for b in builds.get(product, [])]
    if not versions:
        sys.exit(f"wago.tools has no builds for {product}")
    return max(versions, key=lambda v: tuple(int(p) for p in v.split(".")))


def read_table(table: str, build: str, locale: str, refresh: bool) -> list:
    path = fetch(f"{WAGO}/db2/{table}/csv?build={build}&locale={locale}",
                 CACHE_DIR / build / f"{table}-{locale}.csv", refresh)
    with open(path, encoding="utf-8", newline="") as f:
        return list(csv.DictReader(f))


def names_by_id(table: str, column: str, build: str, refresh: bool) -> dict:
    """ID -> [name per LOCALES], None where a language has no name of its own."""
    result = {}
    for i, locale in enumerate(LOCALES):
        for row in read_table(table, build, locale, refresh):
            names = result.setdefault(row["ID"], [None] * len(LOCALES))
            names[i] = row[column] or None
    for names in result.values():
        english = names[0]
        for i in range(1, len(names)):
            if names[i] == english:
                names[i] = None
    return result


def instance_area(map_row: dict, top_areas: list, area_names: dict) -> str:
    """The AreaTable ID whose name GetRealZoneText() gives inside this map, or None."""
    if len(top_areas) == 1:
        return top_areas[0]
    if map_row["AreaTableID"] in top_areas:
        return map_row["AreaTableID"]
    # A zone named like the map, or with "The" in front: inside the Deadmines
    # (map "Deadmines") the game says "The Deadmines"
    for name in (map_row["MapName_lang"], "The " + map_row["MapName_lang"]):
        for area_id in top_areas:
            if area_names[area_id][0] == name:
                return area_id
    return None


def escape(s: str) -> str:
    return (s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")
            .replace("\r", "\\r").replace("\0", "\\0"))


def lua_names(names: list) -> str:
    # Trailing languages that match English are left off; the addon falls back to English.
    while len(names) > 1 and names[-1] is None:
        names = names[:-1]
    return ", ".join("nil" if n is None else f'"{escape(n)}"' for n in names)


def generate(product: str, refresh: bool) -> None:
    version = PRODUCTS[product]
    build = latest_build(product, refresh)
    print(f"{version}: build {build}")

    maps = {r["ID"]: r for r in read_table("Map", build, "enUS", refresh)}
    map_names = names_by_id("Map", "MapName_lang", build, refresh)
    area_names = names_by_id("AreaTable", "AreaName_lang", build, refresh)
    area_rows = read_table("AreaTable", build, "enUS", refresh)
    encounter_names = names_by_id("DungeonEncounter", "Name_lang", build, refresh)

    top_areas = {}
    for area in area_rows:
        if area["ParentAreaID"] == "0":
            top_areas.setdefault(area["ContinentID"], []).append(area["ID"])

    encounters = {}
    for row in read_table("DungeonEncounter", build, "enUS", refresh):
        map_row = maps.get(row["MapID"])
        name = row["Name_lang"]
        if not map_row or map_row["InstanceType"] not in INSTANCE_TYPES or not name:
            continue
        if any(word in name.lower().split() or f"[{word}]" in name.lower() for word in SKIP_WORDS) \
                or SKIP_NAMES.search(name):
            continue
        if "/" in name:
            sys.exit(f"Encounter {row['ID']} has a '/' in its name, which would split its key: {name}")
        encounters[int(row["ID"])] = int(row["MapID"])

    groups = GROUPS.get(product, {})
    instances, areas_used = {}, {}
    for map_id in sorted(set(encounters.values())):
        map_row = maps[str(map_id)]
        area_id = None
        if map_row["InstanceType"] != "0" and map_id not in USE_MAP_NAME:
            area_id = instance_area(map_row, top_areas.get(str(map_id), []), area_names)
        names = area_names[area_id] if area_id else map_names[str(map_id)]
        parent = None
        for group_id in groups.get(map_id, []):
            areas_used[int(group_id)] = (parent, area_names[str(group_id)])
            parent = int(group_id)
        instances[map_id] = (parent, names)

    lines = [
        "-- Generated by scripts/generateBossList.py from build " + build + ". Do not edit.",
        "-- Names per language follow Soundtrack.BossList.Locales; nil means the English name.",
        "",
        f"Soundtrack.BossList.Data.{version} = {{",
        "\t-- AreaTable ID -> { parent area, names... }",
        "\tareas = {",
    ]
    for area_id, (parent, names) in sorted(areas_used.items()):
        lines.append(f"\t\t[{area_id}] = {{ {parent or 'nil'}, {lua_names(names)} }},")
    lines += ["\t},", "\t-- Map ID -> { parent area, names... }", "\tinstances = {"]
    for map_id, (parent, names) in sorted(instances.items()):
        lines.append(f"\t\t[{map_id}] = {{ {parent or 'nil'}, {lua_names(names)} }},")
    lines += ["\t},", "\t-- Encounter ID -> { map ID, names... }", "\tencounters = {"]
    for encounter_id, map_id in sorted(encounters.items()):
        lines.append(f"\t\t[{encounter_id}] = {{ {map_id}, {lua_names(encounter_names[str(encounter_id)])} }},")
    lines += ["\t},", "}", ""]

    OUT_DIR.mkdir(parents=True, exist_ok=True)
    out = OUT_DIR / f"{version}.lua"
    out.write_bytes("\n".join(lines).encode("utf-8"))
    print(f"  {len(encounters)} bosses in {len(instances)} instances -> {out.relative_to(ROOT)}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--products", default=",".join(PRODUCTS),
                        help="Comma-separated products (default: %(default)s)")
    parser.add_argument("--refresh", action="store_true", help="Download the tables again")
    args = parser.parse_args()
    for product in (p.strip() for p in args.products.split(",") if p.strip()):
        if product not in PRODUCTS:
            sys.exit(f"Unknown product {product}; expected one of {', '.join(PRODUCTS)}")
        generate(product, args.refresh)


if __name__ == "__main__":
    main()
