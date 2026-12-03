"""Builds the public dashboard data from reviewed source files."""

import json
import re
import subprocess
from collections import Counter, defaultdict
from datetime import date
from pathlib import Path

from official_scan import report
from parity_dashboard.capabilities import capability

ROOT = Path(__file__).resolve().parents[2]
DASHBOARD = ROOT / "dashboard"
DATA = DASHBOARD / "data"
UPSTREAM = DATA / "upstream"
REPO = "https://github.com/johnsusek/Theseus"
OFFICIAL_DOCS = "https://code.claude.com/docs/en/desktop"
VERSION = re.compile(r"[0-9]+(?:\.[0-9]+)+")
ITEM = re.compile(r"[A-Za-z0-9_./:*?$-]+")
BUNDLE_SOURCES = {"cli", "desktop"}
SUPPORT_LABELS = {"full": "Full", "partial": "Partial", "planned": "Planned", "undecided": "Undecided", "not-planned": "Not planned"}


def read_json(path):
  return json.loads(path.read_text(encoding="utf-8"))


def write_json(path, value):
  path.write_text(json.dumps(value, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


def git(*arguments):
  return subprocess.run(["git", *arguments], cwd=ROOT, check=True, capture_output=True, text=True).stdout.strip()


def sanitize(snapshot):
  desktop, cli = (snapshot[key] for key in ("desktop", "cli"))

  if not VERSION.fullmatch(desktop) or not VERSION.fullmatch(cli):
    raise ValueError("Invalid upstream version")

  items = {}

  for item, sources in snapshot["items"].items():
    prefix, _, name = item.partition(":")
    found = sorted(BUNDLE_SOURCES.intersection(sources))

    if not found and prefix != "sentence":
      continue

    if prefix not in report.CATEGORIES or not ITEM.fullmatch(name):
      raise ValueError(f"Unexpected inventory item {item!r}")

    items[item] = found

  return {"desktop": desktop, "cli": cli, "scanned": date.fromisoformat(snapshot["scanned"]).isoformat(), "items": dict(sorted(items.items()))}


def scan_name(scan):
  return f"desktop-{scan['desktop']}_cli-{scan['cli']}"


def reviewed_scans():
  scans = []

  for path in UPSTREAM.glob("*.json"):
    stored = read_json(path)
    scan = sanitize(stored)

    if stored != scan or path.stem != scan_name(scan):
      raise ValueError(f"Unexpected contents or name for reviewed scan {path.name}")

    scans.append((path, scan))

  if not scans:
    raise ValueError("No reviewed upstream scans")

  return sorted(scans, key=lambda entry: (
    entry[1]["scanned"], *(tuple(map(int, entry[1][key].split("."))) for key in ("desktop", "cli")),
  ))


def scan_history(scans):
  history = []
  previous = None

  for _, scan in scans:
    changes = report.changes(previous, scan)
    before = previous["items"] if previous else {}
    after = scan["items"]
    history.append({
      **{key: scan[key] for key in ("desktop", "cli", "scanned")},
      "id": scan_name(scan),
      "previous": scan_name(previous) if previous else None,
      "changes": [
        {"change": label, "id": item, "before": before.get(item, []), "after": after.get(item, [])}
        for label in report.LABELS for item in changes[label]
      ],
      "wording": {item.split(":", 1)[1]: bool(sources) for item, sources in after.items() if item.startswith("sentence:")},
      "counts": dict(Counter(item.split(":", 1)[0] for item in after)),
    })
    previous = scan

  return list(reversed(history))


def releases():
  results = []

  for tag in git("tag", "--merged", "HEAD", "--sort=-version:refname").splitlines():
    path = ROOT / "docs" / "releases" / f"{tag.removeprefix('v')}.md"

    if not path.is_file():
      continue

    notes = path.read_text(encoding="utf-8")
    results.append({
      "tag": tag, "date": git("show", "-s", "--format=%cs", f"{tag}^{{commit}}"),
      "url": f"{REPO}/releases/tag/{tag}",
      "highlights": [re.sub(r"\*\*|`", "", line[2:]) for line in notes.splitlines() if line.startswith("- ")][:5],
    })

  return results


def coverage_rows(entries):
  counts = defaultdict(Counter)

  for entry in entries:
    category, status = (entry[key] for key in ("category", "status"))
    counts[category, "All"][status] += 1

    if entry["importance"] == "common":
      counts[category, "Common"][status] += 1

  priority = {"XML tags": 0, "MCP tools": 1, "Built-in tools": 2}
  categories = sorted({entry["category"] for entry in entries}, key=lambda category: (priority.get(category, 3), category))

  return [
    {"category": category, "scope": scope, "counts": dict(counts[category, scope])}
    for category in categories for scope in ("All", "Common")
  ]


def capability_coverage(entries):
  return {
    page: coverage_rows([{**entry, "category": entry["capability"]} for entry in group])
    for page, group in (
      ("xml", [entry for entry in entries if entry["id"].startswith("tag:")]),
      ("tools", [entry for entry in entries if entry["id"].startswith("tool:")]),
    )
  }


def model():
  source = read_json(DATA / "features.json")
  ids = [feature["id"] for feature in source["features"]]

  if len(ids) != len(set(ids)):
    raise ValueError("Duplicate feature ID")

  features = []

  for feature in source["features"]:
    status = feature["support"]

    if status == "none":
      status = {"No plan": "not-planned", "Planned": "planned"}.get(feature["scope"], "undecided")

    if status == "full" and feature["id"] != "drive-your-own-browser-with-its-sign-ins":
      feature = {key: value for key, value in feature.items() if key not in {"notes", "highlight", "links", "reviewed"}}

    features.append({**feature, "supportStatus": status})

  scans = reviewed_scans()
  _, scan = scans[-1]
  classification = read_json(ROOT / "Tests/Fixtures/official-classification.json")
  entries = []

  for item, sources in scan["items"].items():
    prefix, name = item.split(":", 1)
    entry = classification.get(item, {})
    category = report.CATEGORIES[prefix]

    if prefix == "tool":
      category = "MCP tools" if name.startswith("mcp__") else "Built-in tools"

    entries.append({
      "id": item, "name": name, "category": category, "capability": capability(item), "sources": sources,
      "status": entry.get("status", "unclassified"), "importance": entry.get("importance"),
    })

  chart = report.chart_rows(classification, scan)
  payload = {
    "repository": REPO, "officialDocs": OFFICIAL_DOCS,
    "main": {"commit": git("rev-parse", "HEAD"), "date": git("show", "-s", "--format=%cs", "HEAD")},
    "review": source["review"], "features": features, "supportLabels": SUPPORT_LABELS, "inventory": entries,
    "coverage": coverage_rows(entries), "capabilityCoverage": capability_coverage(entries), "chartColors": report.CHART_COLORS,
    "scans": scan_history(scans), "releases": releases(),
  }
  return payload, chart
