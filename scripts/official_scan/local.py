"""Counts the values local Claude Code transcripts actually carry, read-only."""

import json
import re
from collections import Counter
from pathlib import Path

PROJECTS = Path.home() / ".claude/projects"


def survey():
  """{item id: number of lines carrying it} over every transcript under ~/.claude/projects."""
  counts = Counter()

  for path in PROJECTS.rglob("*.jsonl"):
    with path.open("rb") as stream:
      for line in stream:
        try:
          record = json.loads(line)
        except ValueError:
          continue

        if isinstance(record, dict):
          counts.update(items(record))

  return counts


def items(record):
  kind = record.get("type")
  found = [f"record:{kind}"] + [f"field:{key}" for key in record]
  origin = record.get("origin")

  if kind == "system":
    found.append(f"system:{record.get('subtype')}")

  if kind == "attachment" and isinstance(record.get("attachment"), dict):
    found.append(f"attachment:{record['attachment'].get('type')}")

  if isinstance(origin, dict):
    found += [f"origin:{origin.get('kind')}"] + [f"origin-key:{key}" for key in origin]

  if "toolDenialKind" in record:
    found.append(f"denial:{record['toolDenialKind']}")

  if "turnOrigin" in record:
    found.append(f"turn-origin:{record['turnOrigin']}")

  content = (record.get("message") or {}).get("content") if kind in ("user", "assistant") else None
  blocks = content if isinstance(content, list) else [{"type": "text", "text": content}]

  for block in blocks if content else []:
    if not isinstance(block, dict):
      continue

    if block.get("type") == "tool_use":
      found.append(f"tool:{block.get('name')}")

    text = {"text": block.get("text"), "tool_result": block.get("content")}.get(block.get("type"))

    # Closed tags in what a user turn or a tool result carried; the scan keeps only names a bundle or the classification knows.
    if kind == "user" and isinstance(text, str) and "</" in text:
      found += {f"tag:{name}" for name in re.findall(r"</([a-zA-Z][\w-]*)>", text)}

  return found
