"""Reads the text of the official bundles: the JS in the desktop app's asar archives and the printable strings in the CLI binary."""

import json
import re
import struct
from pathlib import Path

SOURCE_SUFFIXES = (".js", ".mjs", ".cjs", ".json")
# Printable ASCII and well-formed UTF-8 sequences, at least 6 characters long.
PRINTABLE = re.compile(rb"(?:[\t\n\r\x20-\x7e]|[\xc2-\xdf][\x80-\xbf]|[\xe0-\xef][\x80-\xbf]{2}|[\xf0-\xf4][\x80-\xbf]{3}){6,}")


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


def cli_text(binary):
  """The binary's printable runs, one per line, cached beside it since the binary never changes."""
  cached = binary.with_name("strings.txt")

  if cached.exists():
    return cached.read_text(encoding="utf-8")

  text = "\n".join(run.decode("utf-8", "replace") for run in PRINTABLE.findall(binary.read_bytes()))
  cached.write_text(text, encoding="utf-8")
  return text
