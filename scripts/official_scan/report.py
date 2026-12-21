"""Writes the official app report (Markdown and HTML), the README's support chart, and the scan's console summary."""

import html
from collections import Counter

CATEGORIES = {
  "tag": "XML tags",
  "tool": "Tools",
  "record": "JSONL record types",
  "attachment": "Attachment types",
  "system": "System subtypes",
  "origin": "Origin kinds",
  "origin-key": "Origin keys",
  "turn-origin": "Turn origins",
  "denial": "Denial kinds",
  "field": "Line fields",
  "control": "Control requests",
  "init": "Initialize fields",
  "task-status": "Task statuses",
  "sentence": "Pinned sentences",
  "message": "Message types",
  "hook": "Hook events",
}
STATUSES = {"handled": "#27815d", "pinned": "#4c86ab", "ignored": "#ba6575"}
LABELS = ("added", "removed", "sources changed")


def changes(previous, snapshot):
  """Versions and the items added, removed or found in other bundles since `previous`; the first snapshot has no changes."""
  before = previous["items"] if previous else snapshot["items"]
  after = snapshot["items"]
  return {
    "versions": [previous["desktop"], previous["cli"]] if previous else None,
    "added": sorted(set(after) - set(before)),
    "removed": sorted(set(before) - set(after)),
    "sources changed": sorted(item for item in set(after) & set(before) if after[item] != before[item]),
  }


def summary(archived, snapshot, classification, directions):
  changed = archived["changes"]
  lines = [f"Desktop app {snapshot['desktop']}, Claude Code {snapshot['cli']}, Agent SDK {snapshot['sdk']}"]

  if changed["versions"]:
    lines.append(f"Compared with desktop app {changed['versions'][0]} and Claude Code {changed['versions'][1]}")

  for label in LABELS:
    lines += [f"{label}: {item} {archived['snapshot']['items'].get(item, [])}" for item in changed[label]]

  lines += [f"unclassified: {item} {sources}" for item, sources in snapshot["items"].items() if item not in classification]
  lines += [f"pinned wording missing: {item}: {lacking}" for item, lacking in snapshot["missingWording"].items()]
  lines += [
    f"direction: control:{name} is {direction} in the SDK, classified {classification[f'control:{name}'].get('direction')}"
    for name, direction in sorted(directions.items())
    if f"control:{name}" in classification and classification[f"control:{name}"].get("direction") != direction
  ]
  return "\n".join(lines)


def sources(item, snapshot):
  return ", ".join(snapshot["items"].get(item, [])) or "missing"


def sections(snapshot, classification, archived, seen):
  """[(title, [paragraph], headers, rows)] shared by the Markdown and HTML renderings."""
  changed = archived["changes"]
  items = snapshot["items"]
  unclassified = [item for item in items if item not in classification]
  stale = [item for item in classification if item not in items]
  counts = Counter((item.split(":", 1)[0], entry["status"]) for item, entry in classification.items() if item in items)
  comparison = "This version pair is the baseline."

  if changed["versions"]:
    comparison = f"Compared with desktop app {changed['versions'][0]} and Claude Code {changed['versions'][1]}."

    if not any(changed[label] for label in LABELS):
      comparison += " Nothing changed."

  found = [
    (
      "Versions",
      [f"Desktop app {snapshot['desktop']}, Claude Code {snapshot['cli']} and Agent SDK {snapshot['sdk']}, scanned {snapshot['scanned']}. Sources: `cli` and `desktop` are the bundles, `sdk` is the Agent SDK's types and JS, `local` is the transcripts in ~/.claude/projects, where the Local column counts lines."],
      None,
      [],
    ),
    (
      "Changes since the previous version pair",
      [comparison],
      ("Change", "Item", "Source"),
      [(label, f"`{item}`", sources(item, archived["snapshot"])) for label in LABELS for item in changed[label]],
    ),
    (
      "Unclassified",
      ["Every item is classified."] if not unclassified else ["Add each to Packages/TheseusKit/Tests/TheseusAppTests/Fixtures/official-classification.json as handled, ignored or pinned."],
      ("Item", "Source", "Local"),
      [(f"`{item}`", sources(item, snapshot), str(seen.get(item, ""))) for item in unclassified],
    ),
    (
      "Pinned sentences",
      ["EnglishMarkers matchers and whether their bundle still has their wording."],
      ("Matcher", "Bundle", "Status", "Missing wording"),
      [(f"`{item}`", sources(item, snapshot), "missing" if item in snapshot["missingWording"] else "found", "; ".join(f"`{words!r}`" for words in snapshot["missingWording"].get(item, []))) for item in items if item.startswith("sentence:")],
    ),
    (
      "Coverage",
      [],
      ("Category", "Handled", "Pinned", "Ignored"),
      [(title, *(str(counts[(prefix, status)]) for status in ("handled", "pinned", "ignored"))) for prefix, title in CATEGORIES.items()],
    ),
  ]

  for prefix, title in CATEGORIES.items():
    # Pinned sentences have their own section above.
    if prefix == "sentence":
      continue

    rows = [
      (f"`{item.split(':', 1)[1]}`", entry["status"], sources(item, snapshot), str(seen.get(item, "")), entry["note"])
      for item, entry in classification.items() if item.startswith(prefix + ":") and item in items
    ]
    found.append((title, [], ("Item", "Theseus", "Source", "Local", "Notes"), rows))

  gap = [
    (f"`{item}`", entry["status"], entry["note"])
    for item, entry in classification.items()
    if item in items and "desktop" in items[item] and "cli" not in items[item] and entry["status"] == "ignored" and item.split(":", 1)[0] in ("init", "tool")
  ]
  found.append(("Desktop-only feature gap", ["Desktop app items Theseus does not handle."], ("Item", "Theseus", "Notes"), gap))
  found.append(("Classified but not found", ["Entries no scan rule found this time. Delete them once their feature is gone."], ("Item", "Theseus", "Notes"), [(f"`{item}`", classification[item]["status"], classification[item]["note"]) for item in stale]))
  return found


def markdown(found):
  lines = ["# Official app report"]

  for title, paragraphs, headers, rows in found:
    lines += ["", f"## {title}"] + [line for paragraph in paragraphs for line in ("", paragraph)]

    if headers and rows:
      lines += ["", "| " + " | ".join(headers) + " |", "|" + "---|" * len(headers)]
      lines += ["| " + " | ".join(cell.replace("|", "\\|") for cell in row) + " |" for row in rows]

  return "\n".join(lines) + "\n"


def inline(text):
  """Escapes text and turns `code` spans into <code>."""
  parts = html.escape(text).split("`")
  return "".join(f"<code>{part}</code>" if index % 2 else part for index, part in enumerate(parts))


def page(found):
  body = []

  for title, paragraphs, headers, rows in found:
    body.append(f"<h2>{html.escape(title)}</h2>")
    body += [f"<p>{inline(paragraph)}</p>" for paragraph in paragraphs]

    if headers and rows:
      body.append("<table><thead><tr>" + "".join(f"<th>{html.escape(header)}</th>" for header in headers) + "</tr></thead><tbody>")
      body += ["<tr>" + "".join(f"<td class=\"{html.escape(cell)}\">{inline(cell)}</td>" if cell in STATUSES else f"<td>{inline(cell)}</td>" for cell in row) + "</tr>" for row in rows]
      body.append("</tbody></table>")

  return f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Official app report</title>
<style>
  :root {{ --text: #24292f; --muted: #57606a; --line: #d0d7de; --back: #ffffff; --stripe: #f6f8fa; }}
  @media (prefers-color-scheme: dark) {{ :root {{ --text: #e6edf3; --muted: #8b949e; --line: #30363d; --back: #0d1117; --stripe: #161b22; }} }}
  body {{ font: 14px/1.5 -apple-system, BlinkMacSystemFont, sans-serif; color: var(--text); background: var(--back); margin: 0 auto; padding: 16px; max-width: 1200px; }}
  table {{ border-collapse: collapse; width: 100%; margin: 8px 0 24px; }}
  th, td {{ border-bottom: 1px solid var(--line); padding: 4px 8px; text-align: left; vertical-align: top; }}
  tr:nth-child(even) td {{ background: var(--stripe); }}
  code {{ font: 12px ui-monospace, SFMono-Regular, monospace; overflow-wrap: anywhere; }}
  .handled {{ color: {STATUSES["handled"]}; }} .pinned {{ color: {STATUSES["pinned"]}; }} .ignored {{ color: {STATUSES["ignored"]}; }}
</style>
</head>
<body>
<h1>Official app report</h1>
{chr(10).join(body)}
</body>
</html>
"""


def write(folder, snapshot, classification, archived, seen):
  found = sections(snapshot, classification, archived, seen)
  folder.mkdir(exist_ok=True)
  (folder / "official-app-report.md").write_text(markdown(found), encoding="utf-8")
  (folder / "official-app-report.html").write_text(page(found), encoding="utf-8")
