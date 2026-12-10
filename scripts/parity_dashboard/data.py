"""Builds the public dashboard data from reviewed source files."""

import json
from pathlib import Path

from official_scan import report

ROOT = Path(__file__).resolve().parents[2]
DASHBOARD = ROOT / "dashboard"
FIXTURES = ROOT / "Tests/Fixtures"
REPO = "https://github.com/johnsusek/Theseus"
TRACKER = "https://johnsusek.github.io/claude-code-tracker/"
BUNDLES = {"cli", "desktop", "sdk"}


def read_json(path):
  return json.loads(path.read_text(encoding="utf-8"))


def write_json(path, value):
  path.write_text(json.dumps(value, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


def shipped(snapshot):
  """The snapshot without items only local transcripts carry, as the README chart counts what the products ship."""
  return {**snapshot, "items": {item: sources for item, sources in snapshot["items"].items() if BUNDLES.intersection(sources)}}


def model():
  source = read_json(DASHBOARD / "data/features.json")
  ids = [feature["id"] for feature in source["features"]]

  if len(ids) != len(set(ids)):
    raise ValueError("Duplicate feature ID")

  features = []

  for feature in source["features"]:
    if feature["support"] == "full" and feature["id"] != "drive-your-own-browser-with-its-sign-ins":
      feature = {key: value for key, value in feature.items() if key not in {"notes", "highlight", "links", "reviewed"}}

    features.append(feature)

  snapshot = shipped(read_json(FIXTURES / "official-snapshot.json"))
  chart = report.chart_rows(read_json(FIXTURES / "official-classification.json"), snapshot)
  payload = {"repository": REPO, "tracker": TRACKER, "review": source["review"], "sections": source["sections"], "features": features}
  return payload, chart
