# Theseus Feature Comparison

Compare Theseus `main` with Claude Code Desktop. The item-level inventory of the official apps lives in [Claude Code Tracker](https://github.com/johnsusek/claude-code-tracker).

## Build

From the repository root with Python 3.9+ and Node 22.12+:

```sh
npm --prefix dashboard ci
npm --prefix dashboard run build
npm --prefix dashboard run preview
```

Open `dashboard/dist/dashboard.html` to use the same page offline. The build also writes the comparison as Markdown.

## Update the data

Edit `dashboard/data/features.json` to update a feature or its evidence. Keep IDs stable so shared links still work. Record a newer audit commit on the row you checked. Update the audit date and commit at the top only after reviewing the whole comparison.

## Scan the official apps

With [claude-code-tracker](https://github.com/johnsusek/claude-code-tracker) cloned beside this repository, `scripts/official-scan REPORT_FOLDER` scans the latest desktop app, CLI and Agent SDK, adds local transcripts and the wording EnglishMarkers matches, and writes `Tests/Fixtures/official-snapshot.json`. Classify new items in `Tests/Fixtures/official-classification.json`, then run the tests. Local scan history is saved in `notes/`.

After updating the snapshot or classifications, run `scripts/parity-dashboard sync-chart` to refresh `docs/parity.svg`. The Pages build checks that the committed SVG matches the data.

## Publish

Set the repository’s Pages source to **GitHub Actions**. The **Parity dashboard** workflow builds `dashboard/dist/` on pushes to `main` and deploys it.
