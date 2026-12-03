"""Downloads the latest Claude desktop app and Claude Code CLI into a per-version cache. Nothing downloaded is ever executed."""

import hashlib
import json
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

CACHE = Path.home() / "Library/Caches/TheseusOfficialScan"
DESKTOP_URL = "https://api.anthropic.com/api/desktop/darwin/universal/dmg/latest/redirect"
CLI_URL = "https://downloads.claude.ai/claude-code-releases"
ASARS = ("app.asar", "ion-dist.asar")


def curl(*arguments):
  return subprocess.run(["curl", "-fsS", *arguments], check=True, capture_output=True, text=True).stdout


def download(url, target):
  print(f"downloading {url}")
  subprocess.run(["curl", "-fL", "--progress-bar", "-o", str(target), url], check=True)


def replace_versions(kind, version, fill):
  """Fills a fresh folder for `version` and drops the cached folders of other versions."""
  root = CACHE / kind
  folder = root / version

  if folder.exists():
    return folder

  root.mkdir(parents=True, exist_ok=True)
  staging = Path(tempfile.mkdtemp(dir=root, prefix=".staging-"))

  try:
    fill(staging)
  except BaseException:
    shutil.rmtree(staging)
    raise

  for old in root.iterdir():
    if old != staging:
      shutil.rmtree(old)

  staging.rename(folder)
  return folder


def desktop_release():
  location = curl("-o", "/dev/null", "-w", "%{redirect_url}", DESKTOP_URL).strip()
  found = re.fullmatch(r"https://downloads\.claude\.ai/releases/darwin/universal/(\d+(?:\.\d+)+)/Claude-[0-9a-f]+\.dmg", location)

  if not found:
    raise SystemExit(f"unexpected desktop redirect: {location!r}")

  return found.group(1), location


def desktop(version, location):
  """Returns the folder holding this desktop release's asar archives."""
  def fill(staging):
    image = staging / "Claude.dmg"
    mount = Path(tempfile.mkdtemp(prefix="claude-dmg-"))
    download(location, image)
    subprocess.run(["hdiutil", "attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", str(mount), str(image)], check=True, capture_output=True)

    try:
      resources = mount / "Claude.app/Contents/Resources"

      for name in ASARS:
        shutil.copyfile(resources / name, staging / name)
    finally:
      subprocess.run(["hdiutil", "detach", str(mount)], check=True, capture_output=True)
      mount.rmdir()

    image.unlink()

  return replace_versions("desktop", version, fill)


def cli_release():
  version = curl(f"{CLI_URL}/latest").strip()

  if not re.fullmatch(r"\d+(?:\.\d+)+", version):
    raise SystemExit(f"unexpected CLI version: {version!r}")

  return version


def cli(version):
  """Returns this CLI release's darwin-arm64 binary, which stays non-executable."""
  def fill(staging):
    entry = json.loads(curl(f"{CLI_URL}/{version}/manifest.json"))["platforms"]["darwin-arm64"]
    binary = staging / "claude"
    download(f"{CLI_URL}/{version}/darwin-arm64/claude", binary)
    binary.chmod(0o444)
    digest = hashlib.sha256()

    with binary.open("rb") as stream:
      for block in iter(lambda: stream.read(1 << 20), b""):
        digest.update(block)

    if digest.hexdigest() != entry["checksum"] or binary.stat().st_size != entry["size"]:
      raise SystemExit(f"CLI {version} failed its checksum or size check")

  return replace_versions("cli", version, fill) / "claude"
