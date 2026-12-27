# Getting Started

Make an applet with one Viewer tab that keeps its state in a data file.

## Overview

An applet is a folder anywhere in a project. Theseus compiles its Swift files, subfolders included. An applet Claude wrote in Theseus opens at once. Any other folder opens on an approval page the first time, where the user clicks Open.

This applet lists chores with a switch for each, kept in `data/chores.json`.

### Name the applet

`applet.json` names the applet:

```json
{"name": "Chores", "icon": {"symbol": "checklist", "background": "green"}}
```

`icon` draws the applet's icon in its Viewer tab and the Library list. Its keys are `symbol`, an SF Symbol name; `background`, one color or two for a gradient; `rendering`, one of monochrome, hierarchical, palette or multicolor; `colors`, the symbol's colors; `gradient`; `variable`, a value from 0 to 1; `variableMode`, color or draw; and `scale`, 0.5 to 1.5. A color is a system color name, white, black or `#RRGGBB`. An edit to `applet.json` stops the applet on its approval page until the user clicks Open again, unless Claude wrote the applet and made the edit.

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

A ``ViewerTab`` with no title takes the applet's name.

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
- ``AppletCollection`` keeps many records, one JSON file each, and ``RecordBrowser`` shows them in a table. A ``RecordQuery`` reads only the ones that match.
- ``TheseusContext/pickFiles(types:multiple:)`` asks the user for files and returns copies of them, and the `onFileDrop` view modifier takes ones they drop.
- ``TheseusContext/log(_:)`` writes a line to the console Claude reads.
- ``TheseusContext/open(_:)`` shows a web page in the Viewer. URLSession, AVPlayer and WKWebView cannot connect, since an applet has no network.
- ``TheseusContext/ask(_:)`` needs the `ask` capability, declared in `applet.json`:

```json
{"name": "Rates", "capabilities": {"ask": {}}}
```
