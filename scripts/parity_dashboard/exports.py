"""Renders downloads from the same data used by the site."""

import re


def comparison(payload):
  review = payload["review"]
  commit = review["commit"]
  lines = [
    "# Theseus and Claude Code Desktop", "",
    f"Theseus main `{payload['main']['commit'][:7]}`. [Feature audit]({payload['repository']}/tree/{commit}) from {review['date']}.",
    "", f"[Claude Code Desktop documentation]({payload['officialDocs']})", "",
  ]
  group = section = None

  for feature in payload["features"]:
    if feature["group"] != group:
      group, section = feature["group"], None
      lines.extend(["", f"## {group}", ""])

    if feature["section"] != section:
      section = feature["section"]
      lines.extend(["", f"### {section}", "", "| Feature | Theseus | Claude Code Desktop | Scope | Notes |", "| --- | --- | --- | --- | --- |"])

    note = " ".join(feature.get("notes", []))
    status = feature["supportStatus"]
    scope = "" if feature["support"] == "none" else (feature["scope"] or "")
    row = (feature["name"], payload["supportLabels"][status], feature["desktop"] or "Unverified", scope, note)
    lines.append("| " + " | ".join(value.replace("|", "\\|") for value in row) + " |")

  return "\n".join(lines) + "\n"


def official(payload):
  scan = payload["scans"][0]
  lines = [
    "# Official app report", "",
    f"Claude Desktop {scan['desktop']} and Claude Code CLI {scan['cli']}, scanned {scan['scanned']}.", "",
    "The scan counts names found in the Desktop and CLI bundles. Handled includes tools with their own label in the transcript.",
    "For individual names, see the [full inventory](data.json).", "",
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

  statuses = ("handled", "pinned", "ignored", "unclassified")

  for title, page, label in (("XML tags", "xml", "Context"), ("Tools", "tools", "Capability")):
    lines.extend([
      f"## {title}", "",
      f"| {label} | Total | Handled | Pinned | Ignored | Unclassified |",
      "| --- | ---: | ---: | ---: | ---: | ---: |",
    ])

    for row in payload["capabilityCoverage"][page]:
      if row["scope"] != "All":
        continue

      counts = row["counts"]
      cells = [row["category"], sum(counts.values()), *(counts.get(status, 0) for status in statuses)]
      lines.append("| " + " | ".join(map(str, cells)) + " |")

    lines.append("")

  inventory = [entry for entry in payload["inventory"] if entry["capability"] is None]
  categories = dict.fromkeys(entry["category"] for entry in inventory)

  for category in categories:
    lines.extend([f"## {category}", "", "| Item | Theseus | Importance | Source |", "| --- | --- | --- | --- |"])

    for entry in inventory:
      if entry["category"] != category:
        continue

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
