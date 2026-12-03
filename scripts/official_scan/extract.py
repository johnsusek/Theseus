"""Finds what Theseus's transcript code could depend on in the official bundles' text.

Each finder returns {item id: set of bundle names}. Discovery rules look for code shapes that only real items take
(a tag in a regex, a zod literal, a constant in a template); classified names are also kept when their bundle still
mentions them, since minified code often hides a known item from every discovery rule.
"""

import re
from collections import defaultdict

NAME = r"[a-zA-Z][\w-]*[a-zA-Z0-9]"
QUOTED = r"""["'`]"""


def words(text):
  """Every identifier-like word in the text, hyphens included, so a name check is a set lookup instead of a scan."""
  return {match.group(0) for match in re.finditer(r"[\w$][\w$-]*", text)}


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


def tags(texts, known):
  found = defaultdict(set)

  for bundle, text in texts.items():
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

    for name, kinds in rules.items():
      # Without a hyphen or underscore, a name found by shape alone is HTML or prose far more often than a transcript tag.
      if "constant" in kinds or re.search(r"[-_]", name):
        found["tag:" + name].add(bundle)

    for name in known & spelled:
      found["tag:" + name].add(bundle)

  return found


def desktop_tools(text):
  """MCP tool names the desktop app spells out or builds from its server and tool constants."""
  resolve = constants(text)
  part = r"([\w-]+?|\$\{[^}]{1,60}\})"
  pairs = set()
  siblings = defaultdict(set)

  def piece(spelled):
    return resolve(spelled[2:-1]) if spelled.startswith("${") else spelled

  for match in re.finditer(r"mcp__" + part + r"__(\w+(?![\w$])|\$\{[^}]{1,60}\})", text):
    server, tool = piece(match.group(1)), piece(match.group(2))

    if not server or len(server) < 3 or re.search(r"[0-9a-f]{8}-|^[A-Z_]+$|^\$", server):
      continue

    if tool and re.fullmatch(r"[a-z]\w*[a-z0-9]", tool):
      pairs.add((server, tool))

    # The tool constants declared beside a server constant, in the same var statement.
    if match.group(1).startswith("${"):
      statement = re.split(r"\b(?:var|let|const) ", text[max(0, match.start() - 3000):match.start()])[-1]
      siblings[server] |= set(re.findall(r"[\w$]+=\"([a-z][a-z0-9]*(?:_[a-z0-9]+)+)\"", statement))

  servers = {server for server, _ in pairs}
  owners = defaultdict(set)

  for server, tool in pairs:
    owners[tool].add(server)

  # A sibling is another server's name, or a tool some other server spells out, more often than one of this server's tools.
  pairs |= {(server, tool) for server, names in siblings.items() for tool in names if tool not in servers and owners[tool] <= {server}}
  return {f"tool:mcp__{server}__{tool}": {"desktop"} for server, tool in pairs}


def cli_tools(vocabulary, names):
  return {"tool:" + name: {"cli"} for name in names if name in vocabulary}


def system_subtypes(text):
  return {"system:" + name for name in re.findall(r"type:[\w$]+\(\"system\"\),subtype:[\w$]+\(\"(\w+)\"\)", text)}


def control_subtypes(text):
  """Zod literals for subtypes that no system or result frame uses: the control protocol's requests."""
  every = set(re.findall(r"subtype:[\w$]+\(\"(\w+)\"\)", text))
  framed = set(re.findall(r"type:[\w$]+\(\"\w+\"\),subtype:[\w$]+\(\"(\w+)\"\)", text))
  return {"control:" + name for name in every - framed if not re.match(r"success$|error", name)}


def initialize_fields(texts):
  found = defaultdict(set)

  for bundle, text in texts.items():
    for match in re.finditer(r"subtype:(?:[\w$]+\()?\"initialize\"\)?,", text):
      for key in object_keys(text, match.start()):
        if key != "subtype":
          found["init:" + key].add(bundle)

  return found


def task_statuses(text):
  found = set()

  for match in re.finditer(r"subtype:[\w$]+\(\"task_(?:started|progress|updated|notification)\"\)", text):
    for values in re.findall(r"status:[\w$]+\(\[([^\]]*)\]\)", text[match.end():match.end() + 1500]):
      found |= {"task-status:" + value for value in re.findall(r"\"([\w-]+)\"", values)}

  return found


def denial_kinds(text):
  found = set()

  for values in re.findall(r"\[((?:\"[\w-]+\",)*\"[\w-]+\")\]", text):
    members = re.findall(r"\"([\w-]+)\"", values)

    if "user-rejected" in members and "permission-rule" in members:
      found |= {"denial:" + member for member in members}

  return found


def origin_kinds(text):
  pattern = r"origin:\{kind:\"([\w-]+)\"|origin\??\.kind[!=]==?\"([\w-]+)\""
  return {"origin:" + (match.group(1) or match.group(2)) for match in re.finditer(pattern, text)}


def turn_origins(text):
  return {"turn-origin:" + name for name in re.findall(r"turnOrigin(?::|[!=]==?)\"(\w+)\"", text)}


def desktop_env(desktop, vocabulary):
  """Environment variables in the CLI's namespaces that the desktop app sets to a literal value, kept when the CLI's words include them too."""
  pattern = r"(?<![\w.])((?:CLAUDE|ANTHROPIC|MCP|DISABLE|ENABLE|API)_[A-Z0-9_]{2,}):(?:\"[^\"\s]{0,60}\"|String\()"
  return {"env:" + name for name in set(re.findall(pattern, desktop)) & vocabulary}


def desktop_flags(desktop, cli):
  """CLI options the desktop app pushes onto an argument list, or lists beside its stream-json options, kept when the CLI spells them too."""
  flag = r"--[a-z][a-z0-9]*(?:-[a-z0-9]+)*"
  defined = set(re.findall(r"(?m)^(" + flag + r")\t?$", cli)) | set(re.findall(r"\"(" + flag + r")\"", cli))
  passed = set(re.findall(r"\.push\((?:[\w$]+\()?[\"'`](" + flag + r")[\"'`=]", desktop))

  for members in re.findall(r"\[((?:[\"'`][^\"'`\[\]]{1,60}[\"'`],?)+)\]", desktop):
    listed = set(re.findall(r"[\"'`](" + flag + r")(?:=[^\"'`]*)?[\"'`]", members))

    if listed & {"--input-format", "--output-format", "--replay-user-messages", "--include-partial-messages", "--await-claim"}:
      passed |= listed

  return {"flag:" + name for name in passed & defined}
