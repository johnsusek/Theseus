"""Keeps the first snapshot and diff for each Desktop and CLI version pair."""

import json
import os
import tempfile
from datetime import datetime, timezone
from pathlib import Path

from . import report


def latest(folder):
  entries = (json.loads(path.read_text(encoding="utf-8")) for path in folder.glob("desktop-*_cli-*.json"))
  newest = max(entries, key=lambda entry: entry["archivedAt"], default=None)
  return newest["snapshot"] if newest else None


def record(folder, snapshot, previous=None):
  archive = folder / f"desktop-{snapshot['desktop']}_cli-{snapshot['cli']}.json"

  if archive.exists():
    return json.loads(archive.read_text(encoding="utf-8"))

  entry = {
    "archivedAt": datetime.now(timezone.utc).isoformat(timespec="microseconds"),
    "snapshot": snapshot,
    "changes": report.changes(previous, snapshot),
  }
  folder.mkdir(parents=True, exist_ok=True)

  with tempfile.TemporaryDirectory(dir=folder) as staging:
    pending = Path(staging) / archive.name
    pending.write_text(json.dumps(entry, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

    try:
      os.link(pending, archive)
    except FileExistsError:
      return json.loads(archive.read_text(encoding="utf-8"))

  return entry
