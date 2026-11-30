#!/usr/bin/env python3
"""Regenerate the README support chart from the two Markdown audit tables."""

import argparse
from collections import Counter
from pathlib import Path

INVENTORY_TITLES = {"Tag": "XML tags", "MCP tool": "MCP tools"}
STATUSES = {
  "Yes": ("#27815d", 38),
  "Yes, renamed": ("#6dac83", 94),
  "By origin": ("#4c86ab", 68),
  "Partial": ("#cc923e", 59),
  "Transcript only": ("#9879b8", 105),
  "No": ("#ba6575", 34),
  "Unverified": ("#929cae", 74),
}
ROOT = Path(__file__).resolve().parents[1]


def read_inventories(source):
  inventories = {}
  table = None

  for number, line in enumerate(source.read_text(encoding="utf-8").splitlines(), 1):
    if not line.startswith("|"):
      table = None
      continue

    fields = [cell.strip() for cell in line.strip().strip("|").split("|")]

    if fields[0] in INVENTORY_TITLES:
      table = INVENTORY_TITLES[fields[0]]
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

    if not name or name in inventories[table] or status not in STATUSES or importance not in {"Common", "Occasional", "Niche"}:
      raise ValueError(f"Line {number}: invalid or duplicate inventory row for {name!r}")

    inventories[table][name] = (status, importance)

  if not all(inventories.get(table) for table in INVENTORY_TITLES.values()):
    raise ValueError("Expected populated XML tags and MCP tools tables")

  return inventories


def chart_svg(inventories):
  rows = [
    (title, scope, Counter(status for status, importance in inventories[title].values() if scope == "All" or importance == "Common"))
    for title in INVENTORY_TITLES.values()
    for scope in ("Common", "All")
  ]
  columns = []
  column_left = 348

  for status, (color, width) in STATUSES.items():
    if any(counts[status] for _, _, counts in rows):
      columns.append((status, color, column_left + width // 2))
      column_left += width

  width = column_left + 8
  descriptions = []
  elements = [
    f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="140" viewBox="0 0 {width} 140" role="img" aria-labelledby="title description">',
    '  <title id="title">Claude Code support in Theseus</title>',
    '  <style>',
    '    text { fill: #24292f }',
    '    line { stroke: #d0d7de }',
    '    .zero { fill: #57606a }',
    '    @media (prefers-color-scheme: dark) {',
    '      text { fill: #e6edf3 }',
    '      line { stroke: #30363d }',
    '      .zero { fill: #8b949e }',
    '    }',
    '  </style>',
    '  <g font-family="Helvetica, Arial, sans-serif" font-size="13">',
    '    <g text-anchor="middle">',
    '      <text x="174" y="17">Total</text>',
  ]

  for status, color, center in columns:
    elements.append(f'      <text x="{center}" y="17">{status}</text>')
    elements.append(f'      <circle cx="{center}" cy="27" r="3" fill="{color}"/>')

  elements.append('    </g>')

  for divider in (36, 85):
    elements.append(f'    <line x1="12" x2="{width - 12}" y1="{divider}" y2="{divider}"/>')

  for index, (title, scope, counts) in enumerate(rows):
    baseline = (54, 76, 103, 125)[index]
    total = sum(counts.values())
    breakdown = ", ".join(f"{status} {counts[status]}" for status, _, _ in columns if counts[status])
    descriptions.append(f"{title}, {scope.lower()} ({total} total). {breakdown}." if breakdown else f"{title}, {scope.lower()} (0 total).")

    if scope == "Common":
      elements.append(f'    <text x="12" y="{baseline + 11}" font-weight="bold">{title}</text>')

    elements.append(f'    <g transform="translate(0 {baseline})">')
    elements.append(f'      <text x="100">{scope}</text>')
    elements.append(f'      <text x="174" text-anchor="middle">{total}</text>')
    elements.append(f'      <svg x="205" y="-10" width="132" height="12" viewBox="0 0 {total or 1} 1" preserveAspectRatio="none">')
    offset = 0

    for status, color, _ in columns:
      count = counts[status]

      if count:
        elements.append(f'        <rect x="{offset}" width="{count}" height="1" fill="{color}"/>')
        offset += count

    elements.append('      </svg>')
    elements.append('      <g text-anchor="middle">')

    for status, _, center in columns:
      count = counts[status]
      zero_class = ' class="zero"' if not count else ""
      elements.append(f'        <text x="{center}"{zero_class}>{count}</text>')

    elements.extend(['      </g>', '    </g>'])

  elements.insert(2, f'  <desc id="description">{" ".join(descriptions)}</desc>')
  elements.extend(['  </g>', '</svg>'])
  return "\n".join(elements) + "\n"


if __name__ == "__main__":
  parser = argparse.ArgumentParser(description=__doc__)
  parser.add_argument("audit", type=Path, help="Markdown file containing the two inventory tables")
  arguments = parser.parse_args()

  try:
    chart = chart_svg(read_inventories(arguments.audit))
    (ROOT / "docs/parity.svg").write_text(chart, encoding="utf-8")
  except (OSError, ValueError, IndexError) as error:
    parser.exit(1, f"{parser.prog}: {error}\n")
