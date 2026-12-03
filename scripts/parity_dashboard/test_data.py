import unittest
from pathlib import Path

from parity_dashboard import data


class PublicScanTests(unittest.TestCase):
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
