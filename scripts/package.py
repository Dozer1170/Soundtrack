#!/usr/bin/env python3
"""
package.py — build the Soundtrack addon zip and optionally install or publish it.

Usage:
    python scripts/package.py [options]

Options:
    --install               Extract the zip into the WoW AddOns directory.
    --flavor FLAVOR         WoW flavor: retail (default), classic, classic-era, forever.
    --wow-path PATH         Path to the WoW root directory.
                            Auto-detected from the platform when omitted:
                              macOS   → /Applications/World of Warcraft
                              Windows → C:\\World of Warcraft
                              Linux   → /mnt/c/World of Warcraft
    --publish               Upload the zip to CurseForge.
    --cf-token TOKEN        CurseForge API token (or set CF_API_TOKEN env var).
    --release-type TYPE     CurseForge release type: release (default), beta, alpha.
    --changelog TEXT        Changelog for the CurseForge upload. Defaults to the
                            in-game What's New popup text, read out of
                            Core/UI/ChangelogDialogUI.lua. Publishing is refused
                            unless that file's CHANGELOG_VERSION is the version
                            being uploaded, so a bump cannot ship the previous
                            release's notes.

Every build checks that the What's New notes have not changed since the last
commit that bumped CHANGELOG_VERSION or CHANGELOG_REVISION, so edited notes
always reach players who have already seen this version's popup.
    --skip-tests            Skip running the unit test suite.
    --skip-localization     Skip the localization consistency check.
"""

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import urllib.error
import urllib.request
import zipfile
from pathlib import Path

# ---------------------------------------------------------------------------
# Paths
# ---------------------------------------------------------------------------

ROOT = Path(__file__).parent.parent
SRC = ROOT / "src"
SOUNDTRACK_SRC = SRC / "Soundtrack"
TOC_FILE = SOUNDTRACK_SRC / "Soundtrack-Mainline.toc"
LOCALIZATION_DIR = SOUNDTRACK_SRC / "Core" / "Localization"
CHANGELOG_FILE = SOUNDTRACK_SRC / "Core" / "UI" / "ChangelogDialogUI.lua"
REFERENCE_LOCALE = LOCALIZATION_DIR / "Localization.en.lua"
TEST_SCRIPT      = ROOT / "scripts" / "test.py"

FLAVOR_FOLDERS = {
    "retail":      "_retail_",
    "classic":     "_classic_",
    "classic-era": "_classic_era_",
    "forever":     "_forever_",
}

FLAVOR_TOC = {
    "retail":      SOUNDTRACK_SRC / "Soundtrack-Mainline.toc",
    "classic":     SOUNDTRACK_SRC / "Soundtrack-Classic.toc",
    "classic-era": SOUNDTRACK_SRC / "Soundtrack-Classic.toc",
    # Forever runs the modern Mainline API and loads _Mainline.toc as its
    # family fallback, so it shares the retail TOC (interface 16001 is listed there).
    "forever":     SOUNDTRACK_SRC / "Soundtrack-Mainline.toc",
}

DEFAULT_WOW_PATH = {
    "darwin": "/Applications/World of Warcraft",
    "win32":  r"C:\World of Warcraft",
    "linux":  "/mnt/c/World of Warcraft",
}

CF_API_BASE = "https://wow.curseforge.com/api"
CF_PROJECT_ID = "1759"

# Patterns matched against the relative path inside the zip (forward slashes).
EXCLUDE_PATTERNS = [
    re.compile(r"\.iml$"),
    re.compile(r"\.hexdumptmp"),
    re.compile(r"MyTracks\.lua$"),
    re.compile(r"\.pyc$"),
    re.compile(r"LegacyLibraryGeneration/(META-INF|src)/"),
    re.compile(r"\.DS_Store$"),
    re.compile(r"(^|/)\.git(/|$)"),
    re.compile(r"\.gitignore$"),
    re.compile(r"\.gitattributes$"),
]

# ---------------------------------------------------------------------------
# Test runner
# ---------------------------------------------------------------------------

def run_tests() -> bool:
    """Run scripts/test.py. Returns True if all tests pass."""
    result = subprocess.run([sys.executable, str(TEST_SCRIPT)], cwd=ROOT)
    return result.returncode == 0


# ---------------------------------------------------------------------------
# Localization check (mirrors scripts/checkLocalization)
# ---------------------------------------------------------------------------

KEY_PATTERN = re.compile(r"^\t([A-Z_][A-Z0-9_]+)\s*=")


def _extract_keys(path: Path) -> set:
    keys: set = set()
    with path.open(encoding="utf-8", errors="replace") as fh:
        for line in fh:
            m = KEY_PATTERN.match(line)
            if m:
                keys.add(m.group(1))
    return keys


def check_localization() -> bool:
    """Return True if all locale files match the reference. Prints differences."""
    if not REFERENCE_LOCALE.exists():
        print(f"ERROR: Reference locale not found: {REFERENCE_LOCALE}", file=sys.stderr)
        return False

    reference_keys = _extract_keys(REFERENCE_LOCALE)
    print(f"Reference ({REFERENCE_LOCALE.name}): {len(reference_keys)} keys\n")

    other_files = sorted(
        p for p in LOCALIZATION_DIR.glob("*.lua")
        if p != REFERENCE_LOCALE and p.name != "SoundtrackLocalization.lua"
    )

    ok = True
    for locale_file in other_files:
        locale_keys = _extract_keys(locale_file)
        missing = reference_keys - locale_keys
        extra   = locale_keys - reference_keys

        if not missing and not extra:
            print(f"  OK  {locale_file.name} ({len(locale_keys)} keys)")
        else:
            ok = False
            print(f"  FAIL  {locale_file.name} ({len(locale_keys)} keys)")
            for k in sorted(missing):
                print(f"          missing: {k}")
            for k in sorted(extra):
                print(f"          extra:   {k}")

    return ok


# ---------------------------------------------------------------------------
# Version
# ---------------------------------------------------------------------------

def _read_toc_version(toc: Path) -> str:
    if not toc.exists():
        sys.exit(f"ERROR: TOC file not found: {toc}")
    for line in toc.read_text(encoding="utf-8").splitlines():
        if line.startswith("## Version:"):
            return line.split(":", 1)[1].strip()
    sys.exit(f"ERROR: Version not found in {toc.name}.")


def read_version() -> str:
    """The version being packaged.

    One zip carries every flavor's TOC, so they all have to name the same
    version — otherwise a file uploaded as 7.0.1 installs as 7.0.0 on the
    flavor whose TOC was missed.
    """
    version = _read_toc_version(TOC_FILE)
    for toc in sorted(set(FLAVOR_TOC.values()), key=lambda p: p.name):
        other = _read_toc_version(toc)
        if other != version:
            sys.exit(
                f"ERROR: {toc.name} says version {other} but {TOC_FILE.name} says "
                f"{version}.\nOne zip carries both, so bump every TOC together."
            )
    return version


# ---------------------------------------------------------------------------
# Changelog
# ---------------------------------------------------------------------------

CHANGELOG_BODY_RE = re.compile(
    r"^local CHANGELOG_BODY = \[\[\n(.*?)^\]\]", re.DOTALL | re.MULTILINE)
CHANGELOG_VERSION_RE = re.compile(
    r'^local CHANGELOG_VERSION = "([^"]*)"', re.MULTILINE)
CHANGELOG_REVISION_RE = re.compile(
    r'^local CHANGELOG_REVISION = (\d+)', re.MULTILINE)


def changelog_stamp(source: str):
    """Return (version, revision, body) from a ChangelogDialogUI.lua source."""
    source = source.replace("\r\n", "\n")
    version = CHANGELOG_VERSION_RE.search(source)
    revision = CHANGELOG_REVISION_RE.search(source)
    body = CHANGELOG_BODY_RE.search(source)
    return (version and version.group(1), revision and int(revision.group(1)),
            body and body.group(1).strip())


def check_changelog_revision() -> None:
    """Refuse to build when the notes changed but CHANGELOG_REVISION did not.

    The popup only reappears for a player who has seen this version's notes
    when the revision goes up, so notes edited without a bump would never be
    seen. The notes are compared with the last commit that changed the version
    or revision line; a bump still uncommitted counts.
    """
    current = changelog_stamp(CHANGELOG_FILE.read_text(encoding="utf-8"))
    if current[1] is None:
        sys.exit(f"ERROR: No CHANGELOG_REVISION = <number> line found in {CHANGELOG_FILE}.")

    rel = CHANGELOG_FILE.relative_to(ROOT).as_posix()

    def git(*args):
        result = subprocess.run(["git", *args], cwd=ROOT, capture_output=True,
                                text=True, encoding="utf-8")
        return result.stdout if result.returncode == 0 else None

    head = git("show", f"HEAD:{rel}")
    if head is None:
        return  # not a git checkout: nothing to compare against
    if changelog_stamp(head)[:2] != current[:2]:
        return  # version or revision already bumped in the working copy

    commit = (git("log", "-1", "--format=%H",
                  "-G", "^local CHANGELOG_(VERSION|REVISION) = ", "--", rel) or "").strip()
    stamped = git("show", f"{commit}:{rel}") if commit else None
    if stamped is None:
        return
    if changelog_stamp(stamped)[2] != current[2]:
        sys.exit(
            f"ERROR: The What's New notes in {CHANGELOG_FILE.name} changed since "
            f"revision {current[1]} of the {current[0]} notes ({commit[:7]}).\n"
            f"Bump CHANGELOG_REVISION to {current[1] + 1} so players who have seen "
            "them get the popup again."
        )


def read_changelog(version: str) -> str:
    """Return the release notes shown by the in-game What's New popup.

    The popup is the single source of truth, so the notes on the CurseForge
    file are the same words a player sees on first login after upgrading.

    The notes carry the release they were written for, and this refuses to
    publish unless that is the release being uploaded. Bumping the version and
    shipping the previous release's notes is the mistake worth catching here:
    nothing else about a stale changelog looks wrong, and by the time anyone
    notices the file is already on CurseForge.
    """
    if not CHANGELOG_FILE.exists():
        sys.exit(f"ERROR: Changelog file not found: {CHANGELOG_FILE}")
    source = CHANGELOG_FILE.read_text(encoding="utf-8")

    match = CHANGELOG_BODY_RE.search(source)
    if not match:
        sys.exit(
            f"ERROR: No CHANGELOG_BODY = [[ ... ]] block found in {CHANGELOG_FILE}.\n"
            "Pass --changelog to supply the release notes directly."
        )
    body = match.group(1).strip()
    if not body:
        sys.exit(
            f"ERROR: CHANGELOG_BODY in {CHANGELOG_FILE} is empty — "
            f"write the {version} release notes before publishing."
        )

    version_match = CHANGELOG_VERSION_RE.search(source)
    if not version_match:
        sys.exit(
            f'ERROR: No CHANGELOG_VERSION = "..." line found in {CHANGELOG_FILE}.\n'
            "It says which release the notes below it are for, so that a version\n"
            "bump cannot ship the previous release's notes. Add one saying "
            f'"{version}".'
        )
    notes_version = version_match.group(1).strip()
    if notes_version != version:
        sys.exit(
            f"ERROR: {CHANGELOG_FILE.name} holds the {notes_version} release notes, "
            f"but {version} is what is being uploaded.\n"
            f"Write the {version} notes in CHANGELOG_BODY and set CHANGELOG_VERSION "
            f'to "{version}" before publishing.'
        )

    return f"What's new in {version}:\n\n{body}\n"


# ---------------------------------------------------------------------------
# Packaging
# ---------------------------------------------------------------------------

def _should_exclude(rel: str) -> bool:
    return any(p.search(rel) for p in EXCLUDE_PATTERNS)


def build_zip(out_path: Path) -> None:
    out_path.unlink(missing_ok=True)
    count = 0
    with zipfile.ZipFile(out_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for file in sorted(SOUNDTRACK_SRC.rglob("*")):
            if not file.is_file():
                continue
            rel = "Soundtrack/" + file.relative_to(SOUNDTRACK_SRC).as_posix()
            if _should_exclude(rel):
                continue
            zf.write(file, rel)
            count += 1
    print(f"Packaged {count} files → {out_path.name}")


# ---------------------------------------------------------------------------
# Install
# ---------------------------------------------------------------------------

def install(zip_path: Path, game_folder: str, wow_root: Path) -> None:
    addon_dir = wow_root / game_folder / "Interface" / "Addons"
    if not addon_dir.exists():
        print(f"Creating addon directory: {addon_dir}")
        addon_dir.mkdir(parents=True)

    # Remove stale installations
    for name in ("Soundtrack", "BlizzardInterfaceCode"):
        target = addon_dir / name
        if target.exists():
            print(f"Removing existing {name}...")
            shutil.rmtree(target)

    # Extract
    print(f"Extracting {zip_path.name} → {addon_dir}")
    with zipfile.ZipFile(zip_path) as zf:
        zf.extractall(addon_dir)

    print("Installed successfully.")


# ---------------------------------------------------------------------------
# Publish (CurseForge)
# ---------------------------------------------------------------------------

def _cf_request(path: str, token: str, data: bytes = None, content_type: str = None) -> dict:
    headers = {"X-Api-Token": token}
    if content_type:
        headers["Content-Type"] = content_type
    req = urllib.request.Request(
        f"{CF_API_BASE}{path}",
        data=data,
        headers=headers,
        method="POST" if data is not None else "GET",
    )
    try:
        with urllib.request.urlopen(req) as resp:
            return json.loads(resp.read())
    except urllib.error.HTTPError as e:
        body = e.read().decode(errors="replace")
        sys.exit(f"ERROR: CurseForge API {e.code}: {body}")


def _iface_to_version_name(iface: int) -> str:
    return f"{iface // 10000}.{(iface % 10000) // 100}.{iface % 100}"


def _read_toc_interfaces(flavor: str) -> list:
    toc = FLAVOR_TOC[flavor]
    for line in toc.read_text(encoding="utf-8").splitlines():
        if line.startswith("## Interface:"):
            return [int(x.strip()) for x in line.split(":", 1)[1].split(",")]
    return []


def publish(zip_path: Path, flavor: str, project_id: str, token: str,
            release_type: str, changelog: str) -> None:
    print("Fetching CurseForge game versions...")
    cf_versions = _cf_request("/game/versions", token)
    version_by_name = {v["name"]: v["id"] for v in cf_versions}

    iface_versions = _read_toc_interfaces(flavor)
    game_version_ids = []
    for iface in iface_versions:
        name = _iface_to_version_name(iface)
        vid = version_by_name.get(name)
        if vid:
            game_version_ids.append(vid)
            print(f"  Matched {name} → CurseForge ID {vid}")
        else:
            print(f"  Warning: no CurseForge game version found for {name}, skipping")

    if not game_version_ids:
        sys.exit("ERROR: No matching CurseForge game versions found — cannot publish.")

    metadata = json.dumps({
        "changelog": changelog,
        "changelogType": "text",
        "displayName": zip_path.stem,
        "gameVersions": game_version_ids,
        "releaseType": release_type,
    }).encode()

    boundary = b"SoundtrackBoundary"
    body = (
        b"--" + boundary + b"\r\n"
        b'Content-Disposition: form-data; name="metadata"\r\n'
        b"Content-Type: application/json\r\n\r\n"
        + metadata
        + b"\r\n--" + boundary + b"\r\n"
        b'Content-Disposition: form-data; name="file"; filename="'
        + zip_path.name.encode()
        + b'"\r\nContent-Type: application/zip\r\n\r\n'
        + zip_path.read_bytes()
        + b"\r\n--" + boundary + b"--\r\n"
    )

    print(f"Uploading {zip_path.name} to CurseForge project {project_id}...")
    result = _cf_request(
        f"/projects/{project_id}/upload-file",
        token,
        data=body,
        content_type=f"multipart/form-data; boundary={boundary.decode()}",
    )
    print(f"Published! CurseForge file ID: {result.get('id')}")


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

def main() -> None:
    parser = argparse.ArgumentParser(
        description="Package (and optionally install or publish) the Soundtrack addon.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=__doc__,
    )
    parser.add_argument("--install", action="store_true",
                        help="Install the zip into the WoW AddOns directory after packaging.")
    parser.add_argument("--flavor", choices=list(FLAVOR_FOLDERS), default="retail",
                        help="WoW flavor to install into (default: retail).")
    parser.add_argument("--wow-path", default=None,
                        help="Path to the WoW root directory (auto-detected if omitted).")
    parser.add_argument("--publish", action="store_true",
                        help="Upload the zip to CurseForge after packaging.")
    parser.add_argument("--cf-token", default=None,
                        help="CurseForge API token (or set CF_API_TOKEN env var).")
    parser.add_argument("--release-type", choices=["release", "beta", "alpha"], default="release",
                        help="CurseForge release type (default: release).")
    parser.add_argument("--changelog", default="",
                        help="Changelog text for the CurseForge upload "
                             "(defaults to the in-game What's New popup text).")
    parser.add_argument("--skip-tests", action="store_true",
                        help="Skip running the unit test suite.")
    parser.add_argument("--skip-localization", action="store_true",
                        help="Skip the localization consistency check.")
    args = parser.parse_args()

    # --- Unit tests ---
    if not args.skip_tests:
        print("Running unit tests...\n")
        if not run_tests():
            sys.exit("\nPackaging aborted: unit tests failed.")
        print()

    # --- Localization check ---
    if not args.skip_localization:
        print("Checking localization files...")
        ok = check_localization()
        print()
        if not ok:
            sys.exit("Packaging aborted: fix localization mismatches first.")

    # --- What's New revision ---
    check_changelog_revision()

    # --- Version & output path ---
    version = read_version()
    zip_path = ROOT / f"Soundtrack.{version}.zip"

    # --- Package ---
    print(f"Packaging Soundtrack {version}...")
    build_zip(zip_path)

    # --- Install ---
    if args.install:
        wow_root_str = args.wow_path or DEFAULT_WOW_PATH.get(sys.platform, DEFAULT_WOW_PATH["linux"])
        wow_root = Path(wow_root_str)
        if not wow_root.exists():
            sys.exit(
                f"ERROR: WoW root path not found: {wow_root}\n"
                "Pass --wow-path to specify a custom path."
            )
        game_folder = FLAVOR_FOLDERS[args.flavor]
        print(f"\nInstalling into {wow_root / game_folder}...")
        install(zip_path, game_folder, wow_root)

    # --- Publish ---
    if args.publish:
        token = args.cf_token or os.environ.get("CF_API_TOKEN")
        if not token:
            sys.exit("ERROR: CurseForge API token required. Pass --cf-token or set CF_API_TOKEN.")
        changelog = args.changelog.strip()
        if args.changelog and not changelog:
            sys.exit(
                "ERROR: --changelog is blank — supply the release notes for "
                f"{version}, or drop the flag to use the in-game What's New text."
            )
        if not changelog:
            changelog = read_changelog(version)
            print(f"Using the in-game What's New text from {CHANGELOG_FILE.name} "
                  "as the changelog:")
            for line in changelog.rstrip().splitlines():
                print(f"  | {line}")
        print()
        publish(zip_path, args.flavor, CF_PROJECT_ID, token, args.release_type, changelog)


if __name__ == "__main__":
    main()
