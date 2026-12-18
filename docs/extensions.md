# Extensions

An extension is a folder of Swift files that Theseus compiles and runs as part of the app. Its SwiftUI views are real views in the app's windows, so buttons, menus, popovers and sheets behave as they do in any Mac app. Claude can write one and operate it, so you can ask for a small tool in a conversation and have it running beside that conversation a few seconds later.

## Features

- An extension adds a tab to the Viewer that shows a SwiftUI view. Viewer tabs are the one kind of contribution in this version.
- The tab is listed under Artifacts in the sidebar and opens beside the conversation.
- Saving a file in the folder recompiles the extension in about a second and swaps the running view. Its `@State` starts over each time.
- An extension works in one project or in every project, depending on where its folder is.

## With Claude

Ask for one in plain words: "Make an extension that scales this recipe to any number of servings." Claude then works in a loop you can watch:

- It writes the folder and calls `load_extension`, which compiles the extension and opens its tab, or replies with the compiler's errors.
- It reads the tab's controls and text, and takes screenshots of it.
- It operates the tab: it presses buttons, types, scrolls, and sets the value of a field, switch, slider or pop-up button.
- It reads the lines the extension writes with `theseus.log`.
- After it edits a file, its next look at the tab waits for the compiler and starts with the errors if there are any.

Menus, popovers and sheets are in what Claude reads from the tab but not in its screenshots.

## Creating an extension

1. Make a folder. For one project, use `.claude/extensions/<name>/` inside the project. For every project, use `~/Library/Application Support/Theseus/Extensions/<name>/`.
2. Add Swift files. One of them declares `struct Main: TheseusExtension` with a name and a body:

```swift
import SwiftUI
import TheseusExtensionKit

struct Main: TheseusExtension {
  let name = "Tip Calculator"

  var body: some Contribution {
    ViewerTab("Tips", systemImage: "percent") { TipView() }
  }
}

struct TipView: View {
  @Environment(\.theseus) private var theseus
  @State private var bill = 40.0
  @State private var percent = 18.0

  var body: some View {
    Form {
      TextField("Bill", value: $bill, format: .currency(code: "USD"))
      Slider(value: $percent, in: 0...30, step: 1) { Text("Tip \(Int(percent))%") }
      LabeledContent("Tip", value: bill * percent / 100, format: .currency(code: "USD"))
      Button("Log") { theseus.log("Tip of \(Int(percent))% on \(bill)") }
    }
    .padding()
  }
}
```

3. Approve it. A new extension is listed in the Extensions menu and in Settings > Extensions with an Approve command, and nothing in it is compiled until you approve. When Claude loads a new extension, the same question appears as a sheet.
4. Open its tab from Artifacts in the sidebar.

Files in subfolders are compiled too, except a folder named `data`. An extension can import the macOS SDK and `TheseusExtensionKit`, and no other packages.

## The `theseus` value

A view reads it with `@Environment(\.theseus) private var theseus`. It connects the extension to the project window it runs in, so an extension open in two windows has two of them.

| Member | Effect |
| --- | --- |
| `log(_ line: String)` | Adds a line to the extension's console, where Claude can read it. The console keeps the last 500 lines. |

`log` is the only member in this version. Output from `print` goes to the app's log, which Claude cannot read, so use `log` for anything Claude should see.

## Approval and crashes

Extension code runs inside the app and can do anything the app can: read and write your files, use the network, and reach your conversations. Approve only code you asked for or have read.

You approve a folder once, not each version of it. It then loads whenever its project's window opens, and later edits run without another question, including edits that `git pull` brings in.

A crash in an extension quits the app. At the next launch the extension that crashed is turned off and a notice names it. Turn On, in that notice or in the Extensions menu, starts it again. Settings > Extensions lists every extension with its state and a checkbox to turn it off.

## Requirements

Xcode or the Command Line Tools must be installed, because extensions are compiled on your Mac. Without them, the extension's tab shows the error from `xcrun`.
