"""Builds the public dashboard data from reviewed source files."""

import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DASHBOARD = ROOT / "dashboard"
REPO = "https://github.com/johnsusek/Theseus"
TRACKER = "https://johnsusek.github.io/claude-code-tracker/"


def read_json(path):
  return json.loads(path.read_text(encoding="utf-8"))


def write_json(path, value):
  path.write_text(json.dumps(value, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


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

  return {"repository": REPO, "tracker": TRACKER, "review": source["review"], "sections": source["sections"], "features": features}
