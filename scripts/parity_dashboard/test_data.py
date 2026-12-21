import unittest

from parity_dashboard import data, exports


class ComparisonTests(unittest.TestCase):
  def test_markdown_has_a_row_for_each_feature_outside_summarized_sections(self):
    payload = data.model()
    markdown = exports.comparison(payload)
    listed = [feature for feature in payload["features"] if feature["group"] not in payload["sections"]]
    self.assertEqual(sum(line.startswith("| ") and not line.startswith(("| Feature", "| ---")) for line in markdown.splitlines()), len(listed))


if __name__ == "__main__":
  unittest.main()
