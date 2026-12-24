# Getting Started

Make an applet with one Viewer tab that keeps its state in a data file.

## Overview

An applet is a folder anywhere in a project, or in `~/Library/Application Support/Theseus/Applets/<name>/applet/` for every project. Theseus compiles its Swift files, subfolders included. The first time it shows a folder, it opens on an approval page, where the user clicks Open.

This applet lists chores with a switch for each, kept in `data/chores.json`.

### Name the applet

`applet.json` names the applet:

```json
{"name": "Chores", "symbol": "checklist", "tint": "green"}
```

`symbol` is an SF Symbol name and `tint` one of red, orange, yellow, green, mint, teal, cyan, blue, indigo, purple, pink, brown or gray. Together they draw the applet's icon when it runs from the Dock. An edit to `applet.json` stops the applet on its approval page until the user clicks Open again.

### Declare Main

Every Swift file imports SwiftUI and TheseusAppletKit. One file declares a type named `Main` that conforms to ``Applet``. Its `body` lists the places the applet's views show:

```swift
import SwiftUI
import TheseusAppletKit

struct Main: Applet {
  var body: some Contribution {
    ViewerTab(systemImage: "checklist") { ChoresView() }
  }
}
```

A ``ViewerTab`` with no title takes the applet's name. Add a ``SidebarList`` for a list with its own segment above the window's sidebar.

### Keep the data in a file

``AppletFile`` keeps a Codable value in a JSON file in the folder's `data` subfolder. Setting it writes the file, and an edit to the file from outside updates the view:

```swift
import SwiftUI
import TheseusAppletKit

struct Chore: Codable, Identifiable {
  var id = UUID().uuidString
  var title = ""
  var done = false
}

struct ChoresView: View {
  @Environment(\.theseus) private var theseus
  @AppletFile("chores") private var chores: [Chore] = []
  @State private var draft = ""

  var body: some View {
    List {
      ForEach($chores) { $chore in
        Toggle(chore.title, isOn: $chore.done)
      }
    }
    .safeAreaInset(edge: .bottom) {
      TextField("New Chore", text: $draft)
        .onSubmit {
          chores.append(Chore(title: draft))
          theseus.log("Added \(draft)")
          draft = ""
        }
        .padding()
    }
  }
}
```

The file reads as the initial value, here an empty list, while it is missing or does not decode as `[Chore]`. Claude can read and edit `data/chores.json` to change what the tab shows:

```json
[
  {"done": false, "id": "water", "title": "Water the plants"},
  {"done": true, "id": "bins", "title": "Take out the bins"}
]
```

Every save of a Swift file builds the applet again and swaps its running views, which resets their `@State`. Keep what must survive in data files.

### Go further

- ``AppletText`` keeps the text of a markdown file, such as `data/journal.md`.
- ``AppletCollection`` keeps many records, one JSON file each, and ``RecordBrowser`` shows them in a table.
- ``TheseusContext/log(_:)`` writes a line to the console Claude reads.
- ``TheseusContext/fetch(_:)-(URL)``, ``TheseusContext/ask(_:)`` and ``TheseusContext/open(_:)`` need the `fetch`, `ask` and `open` capabilities, declared in `applet.json`:

```json
{"name": "Rates", "capabilities": {"fetch": {"hosts": ["api.example.com"]}, "ask": {}, "open": {}}}
```
