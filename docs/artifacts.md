# Artifacts

An artifact is a folder with an `artifact.json` that names it and an `index.html`, which the Viewer shows as a page. Claude can write one, so you can ask for a small page in a conversation and have it beside that conversation a few seconds later. A folder with an `applet.json` and Swift files is a Theseus Applet instead; see [Theseus Applets](applets.md).

### Features

- The Artifacts sidebar lists every artifact and applet in the project, then the Library, which holds the applets you use in every project.
- An artifact's data lives in JSON and Markdown files in the `data` folder inside its folder, so Claude can change what it shows by editing those files.

### With Claude

Ask in plain words: "Make an artifact that charts these numbers." Claude writes the folder and calls `show_artifact`, which gives the folder an `artifact.json` when it has none and opens its `index.html` in the Viewer. It then reads and drives the page with the same tools it uses on any web page.

### Data files

An artifact reads and writes JSON files in `data` over HTTP: `GET /_data/<name>.json` reads `data/<name>.json`, `PUT` replaces it with a JSON body, and `GET /_data/events` streams a `change` event whenever a file in `data` changes. A name is letters, digits, `_` and `-`. A file can hold 1 MB and the artifact's files 10 MB together.
