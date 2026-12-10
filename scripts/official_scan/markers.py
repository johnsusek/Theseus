"""Reads the official wording EnglishMarkers matches, straight from its Swift source, and checks the bundles still ship it."""

import re
from pathlib import Path

SOURCE = Path(__file__).resolve().parents[2] / "Packages/ClaudeWorkspace/Sources/ClaudeWorkspace/Transcript/EnglishMarkers.swift"
BUNDLES = {"Claude Code": "cli", "The desktop app": "desktop"}
REGEX = re.compile(r"of: /((?:\\.|[^/\\\n])+)/\)")
STRING = re.compile(r"\"((?:\\.|[^\"\\\n])*)\"")


def unescape(literal):
  def replace(match):
    escaped = match.group(1)

    if escaped.startswith("u{"):
      return chr(int(escaped[2:-1], 16))

    return {"n": "\n", "t": "\t"}.get(escaped, escaped)

  return re.sub(r"\\(u\{[0-9A-Fa-f]+\}|.)", replace, literal)


def regex_fragments(pattern):
  """The runs of literal text in a regex, cut at every class, group, quantifier and character escape."""
  fragments = [""]
  index = 0

  while index < len(pattern):
    char = pattern[index]

    if char == "\\":
      escaped = pattern[index + 1]

      if escaped in "sSdDwWbB":
        fragments.append("")
      else:
        fragments[-1] += escaped

      index += 2
      continue

    if char == "[":
      index = pattern.index("]", index + 2) + 1
      fragments.append("")
      continue

    if char in "*+?{" and fragments[-1]:
      # The quantified character is not fixed text.
      fragments[-1] = fragments[-1][:-1]

    if char in "()|^$.*+?{}":
      fragments.append("")
    else:
      fragments[-1] += char

    index += 1

  return fragments


def group_end(pattern, index):
  """The index just past the group or class that opens at `index`, skipping escapes and nested groups."""
  depth = 0

  while True:
    char = pattern[index]

    if char == "\\":
      index += 2
      continue

    if char == "[" and depth >= 0:
      index = pattern.index("]", index + 2) + 1

      if depth == 0:
        return index

      continue

    depth += {"(": 1, ")": -1}.get(char, 0)
    index += 1

    if depth == 0:
      return index


def template(pattern):
  """The regex as the JS template literal that would write it: every group, class or character escape becomes one ${...}."""
  hole = r"\$\{[^}]*\}"
  parts = []
  index = 0

  while index < len(pattern):
    char = pattern[index]
    data = char in "([." or (char == "\\" and pattern[index + 1] in "sSdDwW")

    if not data:
      parts.append("" if char in "^$" else re.escape(pattern[index + 1] if char == "\\" else char))
      index += 2 if char == "\\" else 1
      continue

    whitespace = char == "\\" and pattern[index + 1] in "sS"
    index = group_end(pattern, index) if char in "([" else index + (2 if char == "\\" else 1)
    optional = index < len(pattern) and pattern[index] in "?*"

    while index < len(pattern) and pattern[index] in "?*+":
      index += 1

    parts.append(r"\s*" if whitespace else f"(?:{hole})?" if optional else hole)

  return "".join(parts)


def checks(literals, patterns):
  """What to look for: each literal as text; each regex as its fixed wording, or as a template when it has under 8 letters of wording."""
  found = [("text", literal) for literal in literals if re.search(r"[A-Za-z]", literal)]

  for pattern in patterns:
    cleaned = [fragment.strip(" \t()\"'.,;") for fragment in regex_fragments(pattern)]
    fragments = [fragment for fragment in cleaned if len(fragment) >= 4 and re.search(r"[A-Za-z]", fragment)]

    if sum(len(re.findall(r"[A-Za-z]", fragment)) for fragment in fragments) >= 8:
      found += [("text", fragment) for fragment in fragments]
    else:
      found.append(("template", template(pattern)))

  return found


def markers():
  """[(function name, bundle, [check])] for each matcher, its bundle named by the start of its doc comment."""
  found = []
  blocks = re.split(r"\n(?=  ///)", SOURCE.read_text(encoding="utf-8"))

  for block in blocks:
    function = re.search(r"public static func (\w+)", block)
    owner = re.match(r"\s*/// ([^:]+):", block)

    if not function:
      continue

    if not owner or owner.group(1) not in BUNDLES:
      raise SystemExit(f"{SOURCE.name}: {function.group(1)} needs a doc comment starting with one of {sorted(BUNDLES)}")

    code = "\n".join(line for line in block.splitlines() if not line.strip().startswith("//"))
    patterns = REGEX.findall(code)
    literals = [unescape(literal) for literal in STRING.findall(REGEX.sub("", code))]
    found.append((function.group(1), BUNDLES[owner.group(1)], checks(literals, patterns)))

  if not found:
    raise SystemExit(f"{SOURCE}: no matchers found")

  return found


def spellings(text):
  """The forms a piece of wording takes in JS source: as is, with escaped newlines, and with \\u escapes in either case."""
  escaped = text.replace("\n", "\\n")
  return {text, escaped} | {re.sub(r"[^\x00-\x7f]", lambda match: "\\u" + format(ord(match.group(0)), digits), escaped) for digits in ("04X", "04x")}


def missing(texts):
  """{"sentence:<function>": (bundle, [each check the bundle fails, as text])} for every matcher."""
  def passes(kind, value, text):
    return re.search(value, text) is not None if kind == "template" else any(form in text for form in spellings(value))

  return {f"sentence:{name}": (bundle, [value for kind, value in found if not passes(kind, value, texts[bundle])]) for name, bundle, found in markers()}
