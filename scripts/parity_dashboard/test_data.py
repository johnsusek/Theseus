import unittest
from collections import Counter
from pathlib import Path

from parity_dashboard import data, exports
from parity_dashboard.capabilities import capability


class PublicScanTests(unittest.TestCase):
  def test_capabilities_group_tools_across_servers_and_keep_preview_separate(self):
    self.assertEqual(capability("tool:mcp__computer-use__screenshot"), "Computer control")
    self.assertEqual(capability("tool:mcp__remote-devices__computer"), "Computer control")
    self.assertEqual(capability("tool:mcp__Claude_Browser__navigate"), "Browser automation")
    self.assertEqual(capability("tool:mcp__Claude_Browser__preview_start"), "Local previews")
    self.assertEqual(capability("tool:mcp__new_server__new_tool"), "Uncategorized")

  def test_public_report_counts_each_tool_and_tag_once_without_listing_names(self):
    payload, _ = data.model()
    markdown = exports.official(payload)

    for page, prefix in (("xml", "tag:"), ("tools", "tool:")):
      entries = [entry for entry in payload["inventory"] if entry["id"].startswith(prefix)]

      for scope in ("All", "Common"):
        totals = Counter()

        for row in payload["capabilityCoverage"][page]:
          if row["scope"] == scope:
            totals.update(row["counts"])

        self.assertEqual(totals, Counter(entry["status"] for entry in entries if scope == "All" or entry["importance"] == "common"))

    self.assertIn("| Computer control |", markdown)
    self.assertIn("| Commands and shell output |", markdown)
    self.assertNotIn("| `mcp__computer-use__screenshot` |", markdown)
    self.assertNotIn("| `bash-stdout` |", markdown)

  def test_coverage_keeps_categories_visible_with_no_common_items(self):
    entries = [
      {"category": "XML tags", "status": "handled", "importance": "common"},
      {"category": "XML tags", "status": "ignored", "importance": "niche"},
      {"category": "Pinned sentences", "status": "pinned", "importance": "niche"},
    ]
    self.assertEqual(data.coverage_rows(entries), [
      {"category": "XML tags", "scope": "All", "counts": {"handled": 1, "ignored": 1}},
      {"category": "XML tags", "scope": "Common", "counts": {"handled": 1}},
      {"category": "Pinned sentences", "scope": "All", "counts": {"pinned": 1}},
      {"category": "Pinned sentences", "scope": "Common", "counts": {}},
    ])

  def test_public_scan_keeps_bundle_names_and_omits_private_data(self):
    snapshot = {
      "desktop": "1.0", "cli": "2.0", "scanned": "2026-12-02",
      "items": {"tag:bundle_tag": ["local", "desktop"], "tag:private_tag": ["local"], "sentence:tracked": []},
      "missingWording": {"sentence:tracked": ["raw English phrase"]},
    }
    self.assertEqual(data.sanitize(snapshot), {
      "desktop": "1.0", "cli": "2.0", "scanned": "2026-12-02",
      "items": {"tag:bundle_tag": ["desktop"], "sentence:tracked": []},
    })

  def test_history_tracks_removals_and_source_changes(self):
    before = {
      "desktop": "1.0", "cli": "2.0", "scanned": "2026-12-02",
      "items": {"tag:removed": ["desktop"], "tool:changed": ["cli"], "sentence:tracked": ["desktop"]},
    }
    after = {
      "desktop": "1.1", "cli": "2.0", "scanned": "2026-12-03",
      "items": {"tool:added": ["cli"], "tool:changed": ["cli", "desktop"], "sentence:tracked": []},
    }
    latest, baseline = data.scan_history([(Path("first"), before), (Path("second"), after)])
    self.assertEqual(latest["previous"], baseline["id"])
    self.assertFalse(latest["wording"]["tracked"])
    self.assertEqual(latest["changes"], [
      {"change": "added", "id": "tool:added", "before": [], "after": ["cli"]},
      {"change": "removed", "id": "tag:removed", "before": ["desktop"], "after": []},
      {"change": "sources changed", "id": "sentence:tracked", "before": ["desktop"], "after": []},
      {"change": "sources changed", "id": "tool:changed", "before": ["cli"], "after": ["cli", "desktop"]},
    ])
