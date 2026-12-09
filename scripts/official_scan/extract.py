"""Finds what Theseus's transcript code could depend on in the official bundles' text.

In the desktop app's JS, discovery rules look for code shapes that only real items take (a tag in a regex, a constant
in a template). The CLI ships compiled, so its text is a string pool: a classified name counts as present when the pool
spells it, and new names are found between known ones the pool lists together.
"""

import re
from collections import defaultdict

NAME = r"[a-zA-Z][\w-]*[a-zA-Z0-9]"
QUOTED = r"""["'`]"""


def constants(text):
  """A resolver from a minified identifier, or `module.export`, to the one string literal assigned to it anywhere in the bundle."""
  values = defaultdict(set)
  exports = defaultdict(set)

  for found in re.finditer(r"(?<![\w$.])([\w$]{2,})=\"(" + NAME + r")\"", text):
    values[found.group(1)].add(found.group(2))

  for found in re.finditer(r"exports\.([\w$]+)=([\w$]+)", text):
    exports[found.group(1)].add(found.group(2))

  def resolve(expression):
    if re.fullmatch(r"[\w$]+", expression):
      candidates = values.get(expression, set())
    elif re.fullmatch(r"[\w$]+\.[\w$]+", expression):
      candidates = {value for local in exports.get(expression.split(".")[1], ()) for value in values.get(local, ())}
    else:
      return None

    return next(iter(candidates)) if len(candidates) == 1 else None

  return resolve


def object_keys(text, start):
  """The keys of the object literal around `start`, read forward until that object closes."""
  keys = []
  depth = 0
  index = start
  quote = None

  while index < len(text):
    char = text[index]

    if quote:
      if char == "\\":
        index += 2
        continue

      if char == quote:
        quote = None

      index += 1
      continue

    if char in "\"'`":
      quote = char
    elif char in "({[":
      depth += 1
    elif char in ")}]":
      depth -= 1

      if depth < 0:
        return keys
    elif depth == 0 and (index == start or text[index - 1] in ",{"):
      key = re.match(r"([\w$]+):", text[index:index + 80])

      if key:
        keys.append(key.group(1))

    index += 1

  return keys


def tags(text, known):
  """Tags the desktop app's JS parses or writes, and the classified ones it still spells."""
  spelled = set(re.findall(r"(?:<\\?/?|[\"'`])([a-zA-Z][\w-]*)(?=[\"'`>\s/])", text))
  resolve = constants(text)
  closing = set(re.findall(r"<\\?/(" + NAME + r")", text))
  rules = defaultdict(set)

  # A literal that starts with the tag, such as "<bash-stdout>" or includes("<cc-memory"), when a closing form exists too.
  for match in re.finditer(r"(?<=" + QUOTED + r")<\\?/?(" + NAME + r")(?=[>\s\"'`/])", text):
    if match.group(1) in closing:
      rules[match.group(1)].add("literal")

  # Regex alternations and escaped closing tags only appear in code that parses tags.
  for match in re.finditer(r"<\\?/?\((?:\?:)?(" + NAME + r"(?:\|" + NAME + r")+)\)", text):
    for name in match.group(1).split("|"):
      rules[name].add("regex")

  for match in re.finditer(r"<\\/(" + NAME + r")>", text):
    rules[match.group(1)].add("regex")

  # Code that writes a tag around an interpolated value.
  for match in re.finditer(r"\}</(" + NAME + r")>|<(" + NAME + r")(?: [^<>]{0,80})?>\\?n?\$\{", text):
    rules[match.group(1) or match.group(2)].add("template")

  # A tag named by a constant, opened and closed in the same template.
  for match in re.finditer(r"<\$\{([\w$]+)\}", text):
    variable = match.group(1)

    if text.find("</${" + variable + "}>", match.start(), match.start() + 3000) >= 0 and resolve(variable):
      rules[resolve(variable)].add("constant")

  found = known & spelled

  for name, kinds in rules.items():
    # Without a hyphen or underscore, a name found by shape alone is HTML or prose far more often than a transcript tag.
    if "constant" in kinds or re.search(r"[-_]", name):
      found.add(name)

  return {"tag:" + name: {"desktop"} for name in found}


def desktop_tools(text):
  """MCP tool names the desktop app spells out or builds from its server and tool constants, so its servers can be told from the user's own."""
  resolve = constants(text)
  part = r"([\w-]+?|\$\{[^}]{1,60}\})"
  pairs = set()
  siblings = defaultdict(set)

  def piece(spelled, before):
    """A literal as is; a `${name}` as the nearest assignment to that name before the use, since minified names repeat across modules."""
    if not spelled.startswith("${"):
      return spelled

    name = spelled[2:-1]
    nearby = re.findall(r"(?<![\w$.])" + re.escape(name) + r"=\"(" + NAME + r")\"", before) if re.fullmatch(r"[\w$]+", name) else []
    return nearby[-1] if nearby else resolve(name)

  for match in re.finditer(r"mcp__" + part + r"__(\w+(?![\w$])|\$\{[^}]{1,60}\})", text):
    before = text[max(0, match.start() - 3000):match.start()]
    server, tool = piece(match.group(1), before), piece(match.group(2), before)

    if not server or len(server) < 3 or re.search(r"[0-9a-f]{8}-|^[A-Z_]+$|^\$", server):
      continue

    if tool and re.fullmatch(r"[a-z]\w*[a-z0-9]", tool):
      pairs.add((server, tool))

    # The tool constants declared beside a server constant, in the same var statement.
    if match.group(1).startswith("${"):
      statement = re.split(r"\b(?:var|let|const) ", before)[-1]
      siblings[server] |= set(re.findall(r"[\w$]+=\"([a-z][a-z0-9]*(?:_[a-z0-9]+)+)\"", statement))

  servers = {server for server, _ in pairs}
  owners = defaultdict(set)

  for server, tool in pairs:
    owners[tool].add(server)

  # A sibling is another server's name, or a tool some other server spells out, more often than one of this server's tools.
  pairs |= {(server, tool) for server, names in siblings.items() for tool in names if tool not in servers and owners[tool] <= {server}}
  return {f"tool:mcp__{server}__{tool}": {"desktop"} for server, tool in pairs}


def spells(text, name):
  """Whether the CLI's pool has the name other than as the start of a longer `_` or `-` name."""
  return name in text and re.search(re.escape(name) + r"(?![_-])", text) is not None


def cli_tags(text, known):
  """Tags the CLI's pool both opens and closes, and the classified ones it still spells."""
  opened = set(re.findall(r"<(" + NAME + r")[>\s]", text))
  closed = set(re.findall(r"<\\?/(" + NAME + r")>", text))
  found = {name for name in opened & closed if re.search(r"[-_]", name)} | {name for name in known if spells(text, name)}
  return {"tag:" + name: {"cli"} for name in found}


def between(text, prefix, names, everything):
  """Unclassified names the pool lists between two known names of one category.

  The pool keeps the literals of one schema near each other, either one per line or run together. A line between two
  known lines is a name; a run-together piece counts only when it starts with a word that begins one of the known names,
  since its edges cannot be told apart from the tail of a longer name.
  """
  leads = {re.split(r"[_-]", name)[0] for name in names if re.search(r"[_-]", name)}
  split = re.compile(r"(?<=[a-z0-9])(?=(?:" + "|".join(map(re.escape, sorted(leads))) + r")[_-])")
  shape = r"[a-z][a-z0-9]*(?:[_-][a-z0-9]+)*"
  found = set()
  previous = None

  for match in re.finditer("|".join(map(re.escape, sorted(names, key=len, reverse=True))), text):
    gap = text[previous.end():match.start()] if previous else ""

    if gap and len(gap) <= 60 and " " not in gap and previous.group() != match.group():
      listed = re.fullmatch(r"\s+" + shape + r"\s+", gap) and text[previous.start() - 1].isspace() and text[match.end()].isspace()

      for piece in gap.split():
        for part in split.split(piece):
          glued = re.search(r"[_-]", part) and re.split(r"[_-]", part)[0] in leads and len(part) <= 40

          if re.fullmatch(shape, part) and part not in everything and (listed or glued):
            found.add(f"{prefix}:{part}")

    previous = match

  return found


def initialize_fields(text):
  """Keys of the initialize request the desktop app sends."""
  found = set()

  for match in re.finditer(r"subtype:(?:[\w$]+\()?\"initialize\"\)?,", text):
    found |= {"init:" + key for key in object_keys(text, match.start()) if key != "subtype"}

  return {item: {"desktop"} for item in found}


# sdk-tools.d.ts names some tools' input interfaces after an older tool name.
SDK_TOOL_NAMES = {
  "FileEdit": "Edit", "FileRead": "Read", "FileWrite": "Write", "Mcp": None,
  "ListMcpResources": "ListMcpResourcesTool", "ReadMcpResource": "ReadMcpResourceTool", "ReadMcpResourceDir": "ReadMcpResourceDirTool",
}


def sdk_items(folder):
  """Items the Agent SDK's types and bundled JS name, and the direction of each control request the SDK sends or answers."""
  types = (folder / "sdk.d.ts").read_text(encoding="utf-8")
  script = (folder / "sdk.mjs").read_text(encoding="utf-8")
  tools = (folder / "sdk-tools.d.ts").read_text(encoding="utf-8")
  found = set()

  def body(name):
    match = re.search(r"\btype " + re.escape(name) + r" = \{(.*?)\n\};", types, re.S)
    return match.group(1) if match else ""

  def members(name):
    """The object types a union names, with nested unions such as SDKResultMessage opened up."""
    union = re.search(r"\btype " + re.escape(name) + r" = ([\w |]+);", types)
    return [shape for member in union.group(1).split(" | ") for shape in members(member)] if union else [name]

  for member in members("SDKMessage"):
    shape = body(member)
    kind = re.search(r"^\s*type: '([\w-]+)';", shape, re.M)
    subtype = re.search(r"^\s*subtype: '([\w-]+)';", shape, re.M)

    if kind and kind.group(1) == "system" and subtype:
      found.add(f"system:{subtype.group(1)}")
    elif kind:
      found.add(f"message:{kind.group(1)}")

  for member in members("SDKControlRequestInner"):
    subtype = re.search(r"^\s*subtype: '([\w-]+)';", body(member), re.M)

    if subtype:
      found.add(f"control:{subtype.group(1)}")

  hooks = re.search(r"HOOK_EVENTS: readonly \[([^\]]+)\]", types).group(1)
  found |= {f"hook:{name}" for name in re.findall(r"'(\w+)'", hooks)}

  for name in re.findall(r"^export interface (\w+)Input \{", tools, re.M):
    tool = SDK_TOOL_NAMES.get(name, name)

    if tool:
      found.add(f"tool:{tool}")

  directions = {name: "toHost" for name in re.findall(r'request\.subtype==="(\w+)"', script)}
  directions |= {name: "toCLI" for name in re.findall(r'request\(\{subtype:"(\w+)"', script) if name not in directions}
  found |= {f"control:{name}" for name in directions}
  return {item: {"sdk"} for item in found}, directions
