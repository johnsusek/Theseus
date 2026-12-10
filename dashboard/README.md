# Theseus Parity Dashboard

Compare Theseus `main` with Claude Code Desktop, and inspect transcript support. The page shows the build commit and the earlier audit commit separately when they differ.

## Build

From the repository root with Python 3.9+ and Node 22.12+:

```sh
npm --prefix dashboard ci
npm --prefix dashboard run build
npm --prefix dashboard run preview
```

Open `dashboard/dist/dashboard.html` to use the same dashboard offline. The build also writes the comparison and official scan as Markdown, the public data as JSON, and a copy of the README chart.

## Update the data

Edit `dashboard/data/features.json` to update a feature or its evidence. Keep IDs stable so shared links still work. Record a newer audit commit on the row you checked. Update the audit date and commit at the top only after reviewing the whole comparison.

The **Scan Claude releases** workflow checks the macOS installer, CLI and Agent SDK versions daily. When any of them changes, it uploads an `official-scan-candidate` artifact. Review the JSON, copy the approved file into `dashboard/data/upstream/`, and update the existing classifications in `Tests/Fixtures/official-classification.json` as needed. Add each new item that isn't marked not planned to a Tracker section in `scripts/parity_dashboard/tracker_features.py`; the data tests fail while any item is unsorted. The dashboard computes the diff between adjacent reviewed scans. Local scan history stays under `notes/`.

After updating scans or classifications, run `scripts/parity-dashboard sync-chart` to refresh `docs/parity.svg`. The Pages build checks that the committed SVG matches the data.

## Publish

Set the repository’s Pages source to **GitHub Actions**. The **Parity dashboard** workflow builds `dashboard/dist/` on pushes to `main` and deploys it. Its inputs are reviewed data from Git.
