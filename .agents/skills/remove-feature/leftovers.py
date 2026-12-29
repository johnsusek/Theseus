#!/usr/bin/env -S python3 -I -B
"""Shows the strings and Swift declarations a removal left with nothing using them.

Usage, from the root of the checkout:
  leftovers.py save FILE     before the removal, records what is already unused
  leftovers.py compare FILE  after the removal and a build, prints what became unused since

Dead code comes from Periphery over the index of the last build in build/DerivedData, without test targets, so code only tests use counts as unused.
"""

import json
import re
import subprocess
import sys
from pathlib import Path

INDEX = Path("build/DerivedData/Index.noindex/DataStore")
SCAN = [
  "periphery", "scan", "--project", "Theseus.xcodeproj", "--schemes", "Theseus", "--index-store-path", str(INDEX),
  "--retain-codable-properties", "--retain-objc-accessible", "--disable-redundant-public-analysis", "--relative-results", "--quiet", "--format", "json",
]


def symbol(key):
  """The name Xcode generates for a string key: sync.error.offline becomes syncErrorOffline."""
  parts = [part for part in re.split(r"[^A-Za-z0-9]+", key) if part]
  name = "".join(part[0].upper() + part[1:] for part in parts)
  return name[:1].lower() + name[1:]


def unused_strings():
  listed = subprocess.run(["git", "ls-files", "--cached", "--others", "--exclude-standard"], capture_output=True, text=True, check=True)
  paths = [Path(line) for line in listed.stdout.splitlines() if Path(line).is_file()]
  source = "\n".join(path.read_text() for path in paths if path.suffix == ".swift")
  words = set(re.findall(r"\w+", source))
  unused = {}

  for path in paths:
    if path.suffix != ".xcstrings" or path.name == "InfoPlist.xcstrings": continue

    for key in json.loads(path.read_text())["strings"]:
      if symbol(key) not in words and f'"{key}"' not in source: unused[f"{path} {key}"] = f"{path}: {key}"

  return unused


def unused_code():
  if not INDEX.is_dir(): sys.exit(f"No index at {INDEX}. Build the app into build/DerivedData first.")

  scan = subprocess.run(SCAN, capture_output=True, text=True)
  if scan.returncode: sys.exit(f"Periphery failed:\n{scan.stderr}")

  unused = {}

  for row in json.loads(scan.stdout):
    if row["location"].startswith(("..", "/", "build/")): continue

    hints = ", ".join(row["hints"])
    unused[f"{' '.join(row['ids'])} {hints}"] = f"{row['location']}: {row['name']} ({hints})"

  return unused


def main():
  if len(sys.argv) != 3 or sys.argv[1] not in ("save", "compare"): sys.exit(__doc__)

  file = Path(sys.argv[2])
  found = {"strings": unused_strings(), "code": unused_code()}

  if sys.argv[1] == "save":
    file.write_text(json.dumps(found))
    print(f"Already unused: {len(found['strings'])} strings, {len(found['code'])} declarations.")
    return

  before = json.loads(file.read_text())

  for kind, items in found.items():
    new = [text for key, text in items.items() if key not in before[kind]]
    print(f"{len(new)} newly unused in {kind}")

    for text in sorted(new): print(f"  {text}")


main()
