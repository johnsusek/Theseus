"""Renders downloads from the same data used by the site."""

import re
from datetime import date


def comparison(payload):
  scopes = {"Planned": "Yes", "Undecided": "Undecided", "No plan": "No"}
  updated = date.fromisoformat(payload["review"]["date"])
  lines = [
    "# Theseus Feature Comparison and Roadmap", "",
    f"Updated {updated:%B} {updated.day}, {updated.year}", "",
    "![Full][full] Full support · ![Partial][partial] Partial support · ![None][none] No current support",
  ]
  group = None
  notes = []

  def end_group():
    if notes:
      lines.extend(["", *(f"- [{number}] {note}" for number, note in enumerate(notes, 1))])

    notes.clear()

  for feature in payload["features"]:
    if feature["group"] != group:
      end_group()
      group = feature["group"]
      summary = payload["sections"].get(group)
      table = ["| Feature | Theseus | Claude Code Desktop | Planned |", "| --- | :---: | --- | --- |"]
      lines.extend(["", f"## {group}", "", *([summary] if summary else table)])

    if group in payload["sections"]:
      continue

    icon = f"![{feature['support'].title()}][{feature['support']}]"
    note = " ".join(feature.get("notes", []))

    if note:
      if note not in notes:
        notes.append(note)

      icon += f" [{notes.index(note) + 1}]"

    row = (feature["name"], icon, feature["desktop"] or "", scopes.get(feature["scope"], ""))
    lines.append("| " + " | ".join(value.replace("|", "\\|") for value in row) + " |")

  end_group()
  lines.extend(["", *(f"[{icon}]: icons/{icon}.svg" for icon in ("full", "partial", "none"))])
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
