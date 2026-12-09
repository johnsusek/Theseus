"""Reads the text of the official bundles: the JS in the desktop app's asar archives and the string pool of the CLI's compiled JS."""

import json
import re
import struct
from pathlib import Path

SOURCE_SUFFIXES = (".js", ".mjs", ".cjs", ".json")
# JavaScriptCore keeps a string as Latin-1 unless it needs UTF-16; runs of at least 6 characters of either.
LATIN1 = re.compile(rb"[\t\n\r\x20-\x7e\xa0-\xff]{6,}")
UTF16 = re.compile(rb"(?:[\t\n\r\x20-\x7e\xa0-\xff]\x00|[\x00-\xff][\x20-\x27]){6,}")


def asar_sources(archive):
  """Yields (path, text) for each script or JSON file outside node_modules."""
  with Path(archive).open("rb") as stream:
    head = stream.read(16)
    pickle_size, = struct.unpack_from("<I", head, 4)
    json_size, = struct.unpack_from("<I", head, 12)
    header = json.loads(stream.read(json_size))
    base = 8 + pickle_size

    def walk(node, prefix):
      for name, entry in node.get("files", {}).items():
        path = f"{prefix}/{name}"

        if name == "node_modules":
          continue

        if "files" in entry:
          yield from walk(entry, path)
          continue

        if entry.get("unpacked") or not name.endswith(SOURCE_SUFFIXES):
          continue

        stream.seek(base + int(entry["offset"]))
        yield path, stream.read(entry["size"]).decode("utf-8", "replace")

    yield from walk(header, "")


def desktop_text(folder, archives):
  """Every source file of the named archives, joined with a header line per file."""
  parts = []

  for archive in archives:
    for path, text in asar_sources(folder / archive):
      parts.append(f"\n//# file {archive}:{path}\n{text}")

  return "".join(parts)


def segment(data, name):
  """The bytes of a Mach-O 64-bit segment."""
  count, = struct.unpack_from("<I", data, 16)
  offset = 32

  for _ in range(count):
    command, size = struct.unpack_from("<II", data, offset)

    if command == 0x19 and data[offset + 8:offset + 24].rstrip(b"\0") == name:
      start, length = struct.unpack_from("<QQ", data, offset + 40)
      return data[start:start + length]

    offset += size

  raise SystemExit(f"no {name.decode()} segment in the CLI binary")


def cli_text(binary):
  """The string runs of the Bun segment, which holds the CLI's ahead-of-time compiled JS, one per line, cached beside the binary.

  The compiled image has no JS source: string literals sit in a pool, often run together with no separator, so a name is
  found by substring rather than as a word.
  """
  cached = binary.with_name("strings.txt")

  if cached.exists():
    return cached.read_text(encoding="utf-8")

  image = segment(binary.read_bytes(), b"__BUN")
  runs = [run.decode("latin-1") for run in LATIN1.findall(image)] + [run.decode("utf-16-le") for run in UTF16.findall(image)]
  text = "\n".join(runs)
  cached.write_text(text, encoding="utf-8")
  return text
