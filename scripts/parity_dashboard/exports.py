"""Renders downloads from the same data used by the site."""

import re
from collections import defaultdict
from datetime import date


def comparison(payload):
  scopes = {"Planned": "Yes", "Undecided": "Undecided", "No plan": "No"}
  updated = date.fromisoformat(payload["review"]["date"])
  lines = [
    "# Theseus Feature Comparison and Roadmap", "",
    f"Updated {updated:%B} {updated.day}, {updated.year}", "",
    "![Full][full] Full support · ![Partial][partial] Partial support · ![None][none] No current support",
  ]
  group = section = None
  notes = []

  def end_section():
    if notes:
      lines.extend(["", *(f"- [{number}] {note}" for number, note in enumerate(notes, 1))])

    notes.clear()

  for feature in payload["features"]:
    if feature["section"] != section:
      end_section()

    if feature["group"] != group:
      group = feature["group"]
      lines.extend(["", f"## {group}"])

    if feature["section"] != section:
      section = feature["section"]
      summary = payload["sections"].get(section)
      table = ["| Feature | Theseus | Claude Code Desktop | Planned |", "| --- | :---: | --- | --- |"]
      lines.extend(["", f"### {section}", "", *([summary] if summary else table)])

    if section in payload["sections"]:
      continue

    icon = f"![{feature['support'].title()}][{feature['support']}]"
    note = " ".join(feature.get("notes", []))

    if note:
      if note not in notes:
        notes.append(note)

      icon += f" [{notes.index(note) + 1}]"

    row = (feature["name"], icon, feature["desktop"] or "", scopes.get(feature["scope"], ""))
    lines.append("| " + " | ".join(value.replace("|", "\\|") for value in row) + " |")

  end_section()
  lines.extend(["", *(f"[{icon}]: icons/{icon}.svg" for icon in ("full", "partial", "none"))])
  return "\n".join(lines) + "\n"


def official(payload):
  scan = payload["scans"][0]
  lines = [
    "# Official app report", "",
    f"Claude Desktop {scan['desktop']} and Claude Code CLI {scan['cli']}, scanned {scan['scanned']}.", "",
    "## Changes", "",
  ]

  if scan["previous"] is None:
    lines.extend(["This scan is the baseline.", ""])
  else:
    previous = next(entry for entry in payload["scans"] if entry["id"] == scan["previous"])
    lines.extend([f"Compared with Desktop {previous['desktop']} and CLI {previous['cli']}.", ""])
    lines.extend(f"- {entry['change'].capitalize()} `{entry['id']}`" for entry in scan["changes"])
    if not scan["changes"]:
      lines.append("The scan found no inventory changes.")
    lines.append("")

  categories = defaultdict(lambda: defaultdict(list))

  for entry in payload["inventory"]:
    categories[entry["category"]][entry["group"] or ""].append(entry)

  for category, groups in categories.items():
    lines.extend([f"## {category}", "", "| Item | Theseus | Importance | Source |", "| --- | --- | --- | --- |"])

    for group in sorted(groups, key=str.casefold):
      if group and group != category:
        lines.append(f"| **{group}** | | | |")

      for entry in groups[group]:
        source = ", ".join(entry["sources"]) or "Wording missing"
        lines.append(f"| `{entry['name']}` | {entry['status']} | {entry['importance'] or ''} | {source} |")

    lines.append("")

  return "\n".join(lines) + "\n"


def standalone(folder):
  page = (folder / "index.html").read_text(encoding="utf-8")

  def inline_script(match):
    source = (folder / match[1]).read_text(encoding="utf-8")
    return '<script type="module">' + re.sub(r"</script", r"<\\/script", source, flags=re.IGNORECASE) + "</script>"

  def inline_style(match):
    return "<style>" + (folder / match[1]).read_text(encoding="utf-8") + "</style>"

  page, scripts = re.subn(r'<script\b[^>]* src="(\./[^" ]+)"[^>]*></script>', inline_script, page)
  page, styles = re.subn(r'<link[^>]* rel="stylesheet"[^>]* href="(\./[^" ]+)"[^>]*>', inline_style, page)

  if scripts != 1 or styles != 1:
    raise ValueError("Expected one JavaScript bundle and one stylesheet in the dashboard build")

  return page.replace('<html lang="en">', '<html lang="en" data-standalone>')
