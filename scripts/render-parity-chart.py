#!/usr/bin/env python3
"""Render four support bars from a parity audit Markdown file. Requires Graphviz with Cairo."""

import argparse
from collections import Counter
from html import escape
from pathlib import Path
import subprocess

COLORS = {
  "Yes": "#27815d",
  "Yes, renamed": "#6dac83",
  "By origin": "#4c86ab",
  "Partial": "#cc923e",
  "Transcript only": "#9879b8",
  "No": "#ba6575",
  "Unverified": "#929cae",
}
BAR_WIDTH = 556
OUTPUT = Path(__file__).resolve().parents[1] / "docs" / "parity.svg"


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


def chart_row(scope, counts):
  total = sum(counts.values())
  segments = []
  labels = []
  cumulative = 0
  edge = 0

  for status, color in COLORS.items():
    count = counts[status]

    if not count:
      continue

    cumulative += count
    next_edge = round(BAR_WIDTH * cumulative / total)
    width = next_edge - edge
    edge = next_edge

    if width:
      segments.append(f'<TD FIXEDSIZE="TRUE" WIDTH="{width}" HEIGHT="14" BGCOLOR="{color}"></TD>')

    labels.append(f'<FONT COLOR="{color}">&#9632;</FONT> {escape(status)} <B>{count}</B>')

  if not segments:
    labels.append("No entries")
    segments.append(f'<TD WIDTH="{BAR_WIDTH}" HEIGHT="14" BGCOLOR="#e5e7eb"></TD>')

  bar = '<TABLE BORDER="0" CELLBORDER="0" CELLPADDING="0" CELLSPACING="0"><TR>' + "".join(segments) + "</TR></TABLE>"
  return (
    f'<TR><TD ALIGN="LEFT" WIDTH="124"><B>{scope}</B> ({total})</TD><TD ALIGN="LEFT">{bar}</TD></TR>'
    f'<TR><TD></TD><TD ALIGN="LEFT"><FONT POINT-SIZE="12">{"     ".join(labels)}</FONT></TD></TR>'
  )


def render(inventories):
  rows = []
  description = []

  for table in ("XML tags", "MCP tools"):
    rows.append(f'<TR><TD COLSPAN="2" ALIGN="LEFT" HEIGHT="36" VALIGN="BOTTOM"><FONT POINT-SIZE="19"><B>{table}</B></FONT></TD></TR>')

    for scope in ("Common", "All"):
      counts = Counter(status for status, importance in inventories[table].values() if scope == "All" or importance == "Common")
      rows.append(chart_row(scope, counts))
      breakdown = ", ".join(f"{counts[status]} {status}" for status in COLORS if counts[status])
      description.append(f"{table}, {scope.lower()} ({sum(counts.values())}): {breakdown}.")

  title = "Claude Code support in Theseus"
  heading = f'<TR><TD COLSPAN="2" ALIGN="LEFT"><FONT POINT-SIZE="24"><B>{title}</B></FONT></TD></TR>'
  graph = f'''digraph {{
    graph [bgcolor="#ffffff", pad="0.22", margin="0", dpi=96];
    node [shape=plain, fontname="Helvetica", fontsize=14, fontcolor="#19263b"];
    chart [label=<<TABLE BORDER="0" CELLBORDER="0" CELLSPACING="0" CELLPADDING="4">{heading}{"".join(rows)}</TABLE>>];
  }}'''
  svg = subprocess.run(["dot", "-Tsvg:cairo"], input=graph, capture_output=True, text=True, check=True).stdout
  return svg.replace("<svg ", '<svg role="img" aria-labelledby="title description" ', 1).replace(
    "<defs>", f"<title id=\"title\">{title}</title>\n<desc id=\"description\">{escape(' '.join(description))}</desc>\n<defs>", 1
  )


if __name__ == "__main__":
  parser = argparse.ArgumentParser(description=__doc__)
  parser.add_argument("audit", type=Path, help="Markdown file containing the two inventory tables")
  parser.add_argument("--output", type=Path, default=OUTPUT, help="output SVG (default: docs/parity.svg)")
  arguments = parser.parse_args()

  try:
    graphic = render(read_inventories(arguments.audit))
    arguments.output.write_text(graphic, encoding="utf-8")
  except (OSError, ValueError, IndexError, subprocess.CalledProcessError) as error:
    parser.exit(1, f"{parser.prog}: {getattr(error, 'stderr', None) or error}\n")
