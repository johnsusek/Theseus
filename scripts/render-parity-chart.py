#!/usr/bin/env python3
"""Regenerate the README support charts from the two Markdown audit tables."""

import argparse
from collections import Counter
from pathlib import Path

COLORS = {
  "Yes": "#27815d",
  "Yes, renamed": "#6dac83",
  "By origin": "#4c86ab",
  "Partial": "#cc923e",
  "Transcript only": "#9879b8",
  "No": "#ba6575",
  "Unverified": "#929cae",
}
ROOT = Path(__file__).resolve().parents[1]
START = "<!-- parity-charts:start -->"
END = "<!-- parity-charts:end -->"


def read_inventories(source):
  inventories = {}
  headings = {"Tag": "XML tags", "MCP tool": "MCP tools"}
  table = None

  for number, line in enumerate(source.read_text(encoding="utf-8").splitlines(), 1):
    if not line.startswith("|"):
      table = None
      continue

    fields = [cell.strip() for cell in line.strip().strip("|").split("|")]

    if fields[0] in headings:
      table = headings[fields[0]]
      if table in inventories:
        raise ValueError(f"Line {number}: duplicate {table} table")
      inventories[table] = {}
      support_column = fields.index("Theseus support")
      importance_column = fields.index("Importance")
      continue

    if table is None or fields[0].strip(":-") == "":
      continue

    name = fields[0].strip("`")
    status = fields[support_column]
    importance = fields[importance_column]

    if not name or name in inventories[table] or status not in COLORS or importance not in {"Common", "Occasional", "Niche"}:
      raise ValueError(f"Line {number}: invalid or duplicate inventory row for {name!r}")

    inventories[table][name] = (status, importance)

  if not all(inventories.get(table) for table in headings.values()):
    raise ValueError("Expected populated XML tags and MCP tools tables")

  return inventories


def bar_svg(counts, legend):
  total = sum(counts.values())
  elements = [f'<svg xmlns="http://www.w3.org/2000/svg" width="720" height="42" viewBox="0 0 720 42">', f'  <svg width="720" height="14" viewBox="0 0 {total or 1} 1" preserveAspectRatio="none">']
  offset = 0

  for status, color in COLORS.items():
    count = counts[status]

    if count:
      elements.append(f'  <rect x="{offset}" width="{count}" height="1" fill="{color}"/>')
      offset += count

  elements.extend(['  </svg>', '  <style>text { fill: #24292f } @media (prefers-color-scheme: dark) { text { fill: #e6edf3 } }</style>', f'  <text x="0" y="34" font-family="Helvetica, Arial, sans-serif" font-size="14">{legend}</text>', "</svg>"])
  return "\n".join(elements) + "\n"


def update_charts(inventories):
  readme = ROOT / "README.md"
  original = readme.read_text(encoding="utf-8")

  if original.count(START) != 1 or original.count(END) != 1 or original.index(END) < original.index(START):
    raise ValueError("Expected one marked parity chart section in README.md")

  paragraphs = ["### Claude Code support"]
  graphics = {}

  for title, slug in (("XML tags", "xml"), ("MCP tools", "mcp")):
    paragraphs.append(f"#### {title}")

    for scope in ("Common", "All"):
      counts = Counter(status for status, importance in inventories[title].values() if scope == "All" or importance == "Common")
      relative = f"docs/parity-{slug}-{scope.lower()}.svg"
      legend = " &#183; ".join(f"{status}: {counts[status]}" for status in COLORS if counts[status])
      legend = legend or "No entries"
      graphics[relative] = bar_svg(counts, legend)
      paragraphs.extend([
        f"**{scope} ({sum(counts.values())})**",
        f"![{legend.replace(' &#183; ', '; ')}]({relative})",
      ])

  for relative, graphic in graphics.items():
    (ROOT / relative).write_text(graphic, encoding="utf-8")

  section = "\n\n".join(paragraphs)
  before = original[:original.index(START) + len(START)]
  after = original[original.index(END):]
  readme.write_text(f"{before}\n\n{section}\n\n{after}", encoding="utf-8")


if __name__ == "__main__":
  parser = argparse.ArgumentParser(description=__doc__)
  parser.add_argument("audit", type=Path, help="Markdown file containing the two inventory tables")
  arguments = parser.parse_args()

  try:
    update_charts(read_inventories(arguments.audit))
  except (OSError, ValueError, IndexError) as error:
    parser.exit(1, f"{parser.prog}: {error}\n")
