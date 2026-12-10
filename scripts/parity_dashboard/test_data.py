import unittest
from pathlib import Path

from parity_dashboard import data, exports
from parity_dashboard.inventory_groups import inventory_group


class PublicScanTests(unittest.TestCase):
  def test_listing_groups_related_inventory_items(self):
    self.assertEqual(inventory_group("tag", "artifact-view-context"), "Artifacts")
    self.assertEqual(inventory_group("tag", "local-command-stdout"), "Shell and commands")
    self.assertEqual(inventory_group("tag", "summary"), "Other XML tags")
    self.assertEqual(inventory_group("tool", "mcp__computer-use__screenshot"), "Computer Use")
    self.assertEqual(inventory_group("tool", "mcp__remote-devices__computer"), "Remote Devices")
    self.assertEqual(inventory_group("tool", "mcp__Claude_Browser__preview_eval"), "Claude Browser")
    self.assertEqual(inventory_group("tool", "mcp__Claude_Browser__navigate"), "Claude Browser")
    self.assertEqual(inventory_group("tool", "mcp__Claude_Code_iOS_Simulator__simulator"), "Claude Code iOS Simulator")
    self.assertEqual(inventory_group("field", "uuid"), "Line fields")
    self.assertEqual(inventory_group("record", "assistant"), "JSONL record types")
    self.assertEqual(inventory_group("control", "can_use_tool", "toHost"), "Control requests: CLI to host")
    self.assertEqual(inventory_group("control", "comparison_fork"), "Control requests: direction unknown")

  def test_every_tracked_item_has_a_feature(self):
    payload, _ = data.model()
    unsorted = [entry["id"] for entry in payload["inventory"] if entry["feature"] == "Unsorted"]
    self.assertEqual(unsorted, [])
    self.assertTrue(all(entry["feature"] is None for entry in payload["inventory"] if entry["notPlanned"]))

  def test_markdown_keeps_all_inventory_rows_under_their_group_headers(self):
    payload, _ = data.model()
    markdown = exports.official(payload)
    artifact_group = markdown.index("| **Artifacts** |", markdown.index("## XML tags"))
    next_group = markdown.index("| **", artifact_group + 1)

    self.assertIn("| `artifact-view-context` |", markdown[artifact_group:next_group])
    self.assertIn("| `artifact-file-content` |", markdown[artifact_group:next_group])
    self.assertIn("| **Claude Browser** |", markdown)
    self.assertIn("| `mcp__Claude_Browser__navigate` |", markdown)
    self.assertEqual(sum(line.startswith("| `") for line in markdown.splitlines()), len(payload["inventory"]))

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
