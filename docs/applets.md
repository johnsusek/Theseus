# Theseus Applets

A Theseus Applet is a folder with an `applet.json` that names it and Swift files. Theseus compiles it, runs it in a sandboxed process and shows its SwiftUI views in Viewer tabs of the project window. Claude can write one, so you can ask for a small tool in a conversation and have it running beside that conversation a few seconds later.

A folder with an `index.html` is a web artifact instead; see [Artifacts](artifacts.md).

## Applets in a project

### Features

- The Library sidebar lists every applet and web artifact in the project.
- An applet adds Viewer tabs, each showing a SwiftUI view. Buttons, menus, popovers and sheets behave as they do in any Mac app.
- Saving a file recompiles an applet in about two seconds and swaps the running views, which resets their `@State`.
- An applet's data lives in JSON and Markdown files in the `data` folder inside its folder, so Claude can change what it shows by editing those files.

### With Claude

Ask in plain words: "Make an applet that scales this recipe to any number of servings." Claude then works in a loop you can watch:

- It writes the folder and calls `show_applet`, which compiles it and opens its first tab, or replies with the compiler's errors. An applet Claude did not write opens on its [approval page](#approval) first.
- It reads the text and controls of a tab, takes screenshots, and clicks, types and sets sliders, fields and pop-up menus with the same tools it uses on web pages.
- It reads the lines the applet writes with `theseus.log`.
- After it edits a file, its next look at the tab waits for the compiler and starts with the errors if there are any.
- `send_to_applet` turns files or text into an applet's data: "add these recipes to this applet". A separate Claude turn sees only what is sent and the applet's data files, and writes the new data. Undo Send on the tab's menu puts the old data back.
- `edit_applet` changes an applet's code through a separate Claude run that can read and write only the applet's folder. Use it for applets you didn't write, such as one in a cloned repository. Each edit asks for your permission first, as `send_to_applet` does.

Claude's page tools and `show_applet` read and open only an applet you let Claude read and control. Any other applet, such as one from a cloned repository, stays yours: `send_to_applet` and `edit_applet` tell Claude only which data files changed or whether the build passed, so text in the applet's files never reaches your conversation.

### Creating an applet

1. Make a folder anywhere in the project, such as `applets/<name>/`.
2. Add an `applet.json`:

```json
{
  "name": "Tip Calculator",
  "icon": {"symbol": "percent", "background": "green"}
}
```

`icon` draws the applet's icon, which shows in its Viewer tab, the Library list, search, bookmarks and the start page. Without it the icon is a gray tile with a dashed outline. Every key is optional:

| Key | Value |
| --- | --- |
| `symbol` | An SF Symbol name. |
| `background` | A color, or a list of two for a top-to-bottom gradient. Blue when left out. |
| `rendering` | `monochrome` (the default), `hierarchical`, `palette` or `multicolor`. |
| `colors` | The symbol's colors: one for monochrome or hierarchical, up to three for palette. White when left out, or near-black on a white or other light tile. |
| `gradient` | `true` draws the symbol's colors as gradients. |
| `variable` | A value from 0 to 1 for symbols with variable parts, such as `wifi` or `speaker.wave.3.fill`. |
| `variableMode` | `color` dims the parts above the value; `draw` leaves them out. |
| `scale` | 0.5 to 1.5 times the symbol's standard size, for symbols that look too large or small. |

A color is red, orange, yellow, green, mint, teal, cyan, blue, indigo, purple, pink, brown, gray, white, black or `#RRGGBB`.

```json
"icon": {
  "symbol": "speaker.wave.3.fill",
  "rendering": "palette",
  "colors": ["white", "yellow"],
  "variable": 0.6,
  "background": ["indigo", "black"]
}
```

3. Add Swift files. One of them declares `struct Main: Applet`, whose body lists the applet's tabs:

```swift
import SwiftUI
import TheseusAppletKit

struct Main: Applet {
  var body: some Contribution {
    ViewerTab(systemImage: "percent") { TipView() }
  }
}

struct TipView: View {
  @Environment(\.theseus) private var theseus
  @AppletFile("percent") private var percent = 18.0
  @State private var bill = 40.0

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

4. Open it from Library in the sidebar.

A `ViewerTab` with no title takes the name from `applet.json`.

Files in subfolders are compiled too, except one whose path inside the folder starts with `-` or `@`. An applet can import the macOS SDK and `TheseusAppletKit`, and no other packages. The name in `applet.json` is at most 64 characters on one line.

### Data files

`@AppletFile("percent")` stores a `Codable` value in `data/percent.json` inside the applet's folder, and `@AppletText("notes.md")` keeps text in `data/notes.md`. Setting the value writes the file, making `data` on the first write, and when Claude or an editor changes the file, the view updates to match. A missing file reads as the initial value, and so does one that fails to decode. A name is letters, digits, `_` and `-`. A file can hold 1 MB and the applet's files 10 MB together; a larger one that is already in the folder is not read. Every tab of the applet, in every window, sees the same files. `data` must be a real folder: when it is a link to somewhere else, the applet reads and writes nothing.

`@AppletCollection("items")` keeps many records, each an `AppletRecord` in a file of its own, `data/items/<id>.json`. It reads all of them, or with a query only those that match:

```swift
@AppletCollection("items", query: .where("done", .eq, false).order(by: "name").limit(50))
private var open: [Item]

let page = $open.query(.where("price", .gt, 10).limit(20), after: cursor)
// page.records, page.nextCursor
```

| Part of a query | Rule |
| --- | --- |
| `where(_:_:_:)` | Up to 10, and a record must pass all of them. The operators are `eq`, `ne`, `lt`, `lte`, `gt`, `gte`, `in`, `notIn` and `arrayContains`. |
| `order(by:descending:)` | Sorts by one key and leaves out records that lack it. |
| `limit(_:)` | 1 to 1,000 records, 100 when not set. |

A field is a key at the top level of the record's JSON file, whether or not the Swift type declares it. A key the file lacks passes no clause, `ne` and `notIn` included, even when the type gives it a default. A value of another type than the clause's passes none either. A query without an order returns records by id, and passing `nextCursor` as `after` reads the next page; a sorted query is one page with no cursor. A query that breaks a rule reads as empty and says why in the console.

### Capabilities

An applet can use its own folder, its console, its own tabs, `copy(_:)`, `insertIntoPrompt(_:)`, `open(_:)` and files you pick or drop without declaring anything. It can't read your conversations or connect to the network at all. One thing more is listed under `capabilities` in `applet.json`:

| Capability | What it allows |
| --- | --- |
| `ask` | `ask(_:)`, which asks Claude a question, 50 times a day. |

Without the capability, the call fails and the console says which capability was missing. If `applet.json` names a capability this version of Theseus doesn't recognize, the applet won't open.

### The `theseus` value

A view reads it with `@Environment(\.theseus) private var theseus`. Each window has its own: the prompt and tabs it acts on are those of the window the view is in. Data files, tasks and the console belong to the applet and are shared by its tabs in every window.

| Member | Effect |
| --- | --- |
| `insertIntoPrompt(_ text:)` | Adds up to 64 KB of text to the end of the shown conversation's prompt without sending it, within a second of a click or key press in the applet. |
| `open(_ url:)` | Opens an http or https page in the Viewer, within a second of a click or key press in the applet. SwiftUI's `Link` and `openURL` come here too. A web address is at most 2,048 bytes. An applet you have not let Claude read and control shows the full address and asks before each one opens. |
| `ask(_ prompt:) async throws` | Asks Claude (Haiku) and returns the answer as text. Claude sees only the prompt, at most 64 KB of it, with no tools, files or memory. The question runs on your account and carries its email address. |
| `copy(_ text:)` | Puts text on the clipboard. Applets can't read the clipboard; Command-C, X and V and the Edit menu work in their text fields because Theseus runs them. |
| `pickFiles(types:multiple:) async throws` | Shows an open panel, within a second of a click or key press in the applet, and returns a copy of each file you pick: its `name`, `type` and `data`. Cancel returns an empty list. |
| `open(tab:)` | Opens one of the applet's own Viewer tabs by its id. |
| `task { ... }` | Runs async work that is cancelled when the applet reloads, is turned off or its window closes. |
| `log(_ line: String)` | Adds a line to the applet's console, where Claude can read it. The console keeps the last 500 lines. |

The actions (`insertIntoPrompt` and both `open`s) return immediately; if one fails, the reason goes to the console. Output from `print` goes to the applet's log, which Claude cannot read, so use `log` for anything Claude should see.

```swift
struct Snippets: View {
  @Environment(\.theseus) private var theseus
  @AppletFile("snippets") private var snippets: [String] = []

  var body: some View {
    List(snippets, id: \.self) { snippet in
      Button(snippet) { theseus.insertIntoPrompt(snippet) }
    }
  }
}
```

### Files you pick or drop

`pickFiles` and the `onFileDrop` view modifier hand the applet copies of files, 32 MB together at most:

```swift
Button("Add Photos") {
  theseus.task {
    do {
      add(try await theseus.pickFiles(types: [.image], multiple: true))
    } catch {
      theseus.log("No photos added: \(error.localizedDescription)")
    }
  }
}
.onFileDrop(types: [.image], isTargeted: $isTargeted) { files in add(files) }
```

Theseus keeps nothing, so the applet writes what should last to its data files, within their limits. Past 32 MB `pickFiles` throws and a drop shows an error, and no file is sent. Folders and symlinks are refused. SwiftUI's own `fileImporter`, `onDrop` and `dropDestination` get no files in an applet. A drop lands on views in the tab itself, not in a sheet or popover, and takes files that exist on disk, not ones an app such as Photos makes during the drag.

### Approval

An applet Claude wrote in a Theseus conversation opens without a question, and Claude may read and control it. Theseus counts it as Claude's when Claude's Write, Edit or `txt` calls saved `applet.json` and every Swift file since Theseus last launched, and nothing changed them since. An `applet.json` that `show_applet` made counts too. After that, Claude's own changes to `applet.json` need no question either. An applet you opened without letting Claude in keeps asking, whoever changes it.

Any other applet, such as one in a repository you cloned or one Claude wrote with a shell command, opens on an approval page in its tab, however it was opened: its name, a line for each capability, a checkbox "Let Claude read and control this applet" (off at first), and Open. Nothing in the folder compiles until you click Open. Theseus records the approval, and the checkbox decides whether Claude may read the applet's tabs, drive them and open it with `show_applet`.

Editing `applet.json` outside Theseus, by hand or with `git pull`, stops the applet and shows the page again, because the new manifest may ask for more. The page marks each capability the new manifest adds. Edits to the Swift files and data files run without a question.

Letting Claude in covers the Swift files and `applet.json` as they were when you checked the box or Claude wrote them. Claude's own saves (its Write, Edit and `txt` tools) keep that current, except a `txt` edit that names its files with a search and one that gives a relative path in a worktree. When anything else changes a Swift file, such as an editor, `git pull` or a shell command, the applet keeps running but Claude loses access to it, and a bar at the top of its tab says so. Allow Claude, on the bar or in the File menu, lets Claude back in with the files as they are now.

Theseus keys each record by the folder's real path, so a symlink or another letter case reaches the same record.

Applet code runs in a sandbox that can't read your files, read the clipboard, open URLs itself, start other programs or use the network. The compiler runs in a sandbox too, with no network and no access to your files outside the applet's folder. An applet can still draw anything in its tab, such as a fake sign-in form, and use as much CPU and memory as it likes, so open only code you asked for or have read. [Applet security](#applet-security) lists each layer and what it leaves open.

### Crashes

Each applet runs in a process of its own, and up to eight run at once; past that, the one shown least recently gives up its process until you show it again. A crash stops only that applet. Theseus turns it off until you quit and names it in a notice. Restart in its tab or Turn On in the notice starts it again, and so does Claude calling `show_applet` after a fix. The Artifacts section of Window > Projects lists every applet and web artifact and shows an applet's state, with a checkbox to turn it off.

### Requirements

Xcode or the Command Line Tools must be installed, because applets are compiled on your Mac. Without them, the applet's tab shows the error from `xcrun`.

# Applet security

An applet is Swift source that Theseus compiles and runs on your Mac. One found in a repository you cloned was written by someone else and is treated as hostile code, with the exceptions under Known gaps. One Claude wrote for you runs in the same sandbox but skips the approval page. Each layer between that code and your Mac is listed here, and then what the layers leave open. “The host” below is the Theseus app, which runs an applet from outside its sandbox.

### Before any code runs

- The host draws the approval page, with one line for each capability `applet.json` asks for. Nothing in a folder that waits there compiles until you click Open.
- The host refuses an `applet.json` over 64 KB, and a name longer than 64 characters or holding a line break, control or format character, because it prints the name in its own prompts.
- On the sheet that asks about a link, Return does not confirm, and the confirming button stays disabled for the first half second.
- An applet folder with no approval opens on the approval page, however it was opened, and `show_applet` compiles nothing for it. The one exception is an applet whose `applet.json` and Swift files all match, by SHA-256, what Claude's Write, Edit or `txt` calls saved in this launch of Theseus. That applet is approved and vouched for without a question. An edit counts only when Claude wrote the whole file earlier in the launch, so editing a cloned applet does not make it Claude's. An applet approved this way keeps its approval across launches, and Claude's later saves of its `applet.json` are approved too while every source still matches its vouch. An applet you opened without vouching for it is never approved this way.
- An approval is the SHA-256 of `applet.json`, kept in `~/Library/Application Support/Theseus/registry.json`, outside every project, keyed by the folder’s real path (symlinks resolved, letter case as the volume keeps it). If the manifest changes, by `git pull` or by hand, the applet does not run until you approve it again, and the approval page marks each capability the new manifest adds.

### Compiling

`swiftc` runs under `sandbox-exec` with a deny-default profile. It has no network, reads only the system, the developer tools, the kit and the applet's sources, and writes only to the build folder and a module cache. A compile that passes 60 seconds is stopped. An applet imports the macOS SDK and `TheseusAppletKit` and nothing else, so no dependency is downloaded and no build script runs.

`swiftc` normally sandboxes its macro plugins itself. That sandbox cannot start inside another one, so `-disable-sandbox` turns it off and the plugins run under the outer profile.

### Running

- Each applet runs in an ExtensionKit app extension under the App Sandbox, with no access to your home folder. Its one file grant is read-only, on the folder where the host puts the compiled code for that runner. No runner has the network client entitlement.
- Added sandbox rules close what the App Sandbox allows by default. With `(deny lsopen)` the applet cannot open URLs or other apps, with `(deny process-fork)` it cannot start child processes, and a `mach-lookup` deny on the pasteboard service takes away the clipboard.
- Mach lookups of `com.apple.SecurityServer` and `com.apple.securityd.xpc` are denied, and so are reads and writes under `~/Library/Keychains` and `/Library/Keychains`. An applet cannot list your keychain items or add new ones.
- A deny on the distributed notification service stops it posting distributed notifications. Denies on `com.apple.tccd` and `com.apple.tccd.system` leave it no screen or window pixels, even when you have given Theseus Screen Recording permission: window images come back empty and the preflight check says no.
- Four more services that no applet needs are denied: media remote, Quick Look thumbnails, the AuthenticationServices agent and FSEvents. So are SystemConfiguration's configd, the trustd agent and ocspd, which proxies and certificate checks use.
- Applets never share a process. Eight runner extensions ship in the app, each with a separate bundle id and container, and each holds one applet. When a runner is given a different applet, the old process is killed and the new one empties the container before it loads anything. The wipe clears ACLs and flags the previous applet set, keeps the system's own links only when they point where macOS put them, and fails the load if anything else cannot be removed.
- The runners use the hardened runtime with library validation off, because the code they load is compiled on your Mac and signed ad hoc.

### Capabilities and messages

The sandbox leaves an applet one way out, an XPC connection to the host. The host ties each connection to the applet it started that process for. A runner is never told where its applet's folder is: messages name the applet by an id, and the sources compile under relative paths, so neither `#filePath` nor the binary holds the folder. Messages are capped in size and at 64 a second, and a runner is stopped after 128 refused messages in one second.

With no capability, an applet can:

- Read and write JSON and Markdown data files in the `data` subfolder of its folder, through the host, up to 1 MB a file and 10 MB in all, for reading files already there as well as for writes. A file's name is letters, digits, `_` and `-`, so it cannot hold a path. `data` must be a real directory directly inside the folder: the host refuses a symlink there and makes the directory on the first write, so an applet cannot write `CLAUDE.md` or `package.json` beside its sources, even when its folder is a repository's root.
- Write lines to its console.
- Put up to 64 KB of text on the clipboard within a second of a click or key press in its view. It cannot read the clipboard; Paste works in its text fields because the host inserts the text when you press Command-V.
- Show an open panel within a second of a click or key press in its view. The host shows the panel, names the applet in it, reads the files you pick and sends their names, types and bytes, 32 MB together at most. The applet never learns a file's path and cannot read the file again.
- Take files you drop on its tab, under the same limit. The host reads the drag, since the runner cannot. While you drag files over the tab, the applet learns their types and where the pointer is, and it gets names and bytes only when you drop.
- Open an http or https page of at most 2,048 bytes in the Viewer within a second of a click or key press in its view. For an applet you did not vouch for, a sheet shows the full address and asks each time.
- Add up to 64 KB of text to the end of the shown conversation's prompt within a second of a click or key press in its view. It cannot send the prompt or read anything from the conversation.

One capability is declared in `applet.json` and listed on the approval page:

| Capability | What it allows |
| --- | --- |
| `ask` | Questions to Claude with no tools, up to 64 KB each, 50 a day. |

### Network

An applet runs in a process with no network: every connection fails, this Mac's own services included, and names do not resolve. Data can still leave through a web page the applet opens in the Viewer, since the address can carry it. A link from an applet you vouched for, or that Claude wrote, opens with no question.

### Claude

- `ask` starts a separate Haiku session in an empty temporary folder, with no tools, MCP servers, settings files, project instructions, memory or saved transcript. An applet gets 50 calls a day, one at a time.
- Claude in your conversation reads and drives only an applet you vouched for, with the checkbox "Let Claude read and control this applet" on its approval page, or one Claude wrote. Its page tools (read, screenshot, click) and `show_applet` refuse any other applet's tabs, so text it shows does not reach a session that has your tools. Links it opens show their address first.
- A vouch covers the applet's sources as they were: the hash of `applet.json` and of each compiled Swift file, kept in the registry. When a source no longer matches, the applet keeps running but counts as not vouched for until you click Allow Claude on its tab. The host keeps the vouch current for the files Claude's own Write, Edit, MultiEdit, NotebookEdit and `txt` calls save, as their tool results arrive; any other change is an outside edit.
- `send_to_applet` and `edit_applet` hand the work to a confined session and return a fixed status line, never that session's text. The edit session gets Read, Write and Edit, limited to the applet's folder. Each send or edit asks for your permission first in the conversation's permission card.

### Known gaps

- An applet can draw anything in its tab, such as a fake sign-in form.
- It can open separate windows, which macOS attributes to Theseus.
- It can read your user name, the Mac's host name, serial number and hardware UUID, and the list of running apps.
- It can list the windows on screen with each one's app name and title, other apps' windows included, such as a document's file name. It cannot capture their pixels.
- It can read world-readable system files such as `/etc/passwd`, as any sandboxed Mac app can.
- Darwin notifications and notify state work from the runner, so an applet can pass about 64 bits per post to any local process. The sandbox operation meant to stop posting had no effect when tested.
- It can ask Launch Services which apps are installed and where, the home folder included, by bundle ID or by the URL schemes and file types they open. Deny rules for Launch Services, Spotlight and Apple events have no effect in a runner, but Spotlight returns only files the sandbox can already read, `(deny lsopen)` still refuses every open, and the App Sandbox refuses Apple events.
- For a path it guesses, it can learn whether a file exists, its size and when it changed. It cannot list your folders or read the file.
- Nothing limits its CPU or memory.
- macOS refuses to start a runner whose container has a wrong link at its top level. The host removes such links before each start, and a runner that still won't start is left out of the pool until Theseus quits, so the eight-applet limit drops by one. Whether an applet can plant such a link from inside the sandbox has not been tested.
- When Claude's Edit tool changes a source that someone else changed first, the host re-hashes the whole file into the vouch, outside change included. In an applet Claude wrote, that covers `applet.json` too, so a capability someone else added there is approved without a question. Claude's Write, Edit and `txt` calls are the only signal; the host does not check what the file held before.
- Swift files run without a question once an applet is approved, whoever changed them. For an applet Claude wrote, that means someone else's later change, such as one from `git pull`, compiles and runs though you never clicked Open. Claude loses access to the applet until you allow it again.
- Theseus knows that Claude wrote an applet, not where its code came from. Code Claude copied from a web page or another repository with its Write tool opens without a question.
- `edit_applet` runs outside the conversation's session, so its saves count as outside edits and end the vouch of an applet you vouched for.
- Text an applet adds to a prompt reaches Claude with your tools when you press Send, so read a draft before sending it.
- `ask` runs on your Claude account, so each question counts against your plan and includes the account's email address.
- The `edit_applet` session is the Claude CLI running as you. The CLI's path checks keep it in the applet's folder; no OS sandbox does.
- The compile profile is looser than the runner's sandbox: it allows Mach lookups, running the toolchain's programs and reading any file's metadata (not its contents), and every applet's compile shares one module cache. A compiler bug reachable from Swift source would be exploited there.
- The deny rules and the read-only file grant use Apple's `temporary-exception` entitlements.
- No outside party has audited any of this.

### Checking it yourself

The runners' entitlements, deny rules included:

```bash
codesign -d --entitlements - /Applications/Theseus.app/Contents/Extensions/TheseusRunner1.appex
```

The source for each layer:

- Runner entitlements: the `Runner` template in [project.yml](../project.yml)
- Compile profile: `compileProfile` in [AppletSources.swift](../Packages/TheseusKit/Sources/TheseusCore/Applets/AppletSources.swift)
- Approval: [LibraryRegistry.swift](../Packages/TheseusKit/Sources/TheseusCore/Library/LibraryRegistry.swift)
- Process pool: [RunnerPool.swift](../Packages/TheseusKit/Sources/TheseusApp/Applets/Runtime/RunnerPool.swift) and [PoolRunner.swift](../Packages/TheseusKit/Sources/TheseusApp/Applets/Runtime/PoolRunner.swift)
- Message caps: [RunnerConnection.swift](../Packages/TheseusKit/Sources/TheseusCore/Applets/Runtime/RunnerConnection.swift)
- Capability checks: [ContextService.swift](../Packages/TheseusKit/Sources/TheseusApp/Applets/Runtime/ContextService.swift)
- Network rules: the `Runner` template in [project.yml](../project.yml)
- Confined Claude sessions: [AppletAsk.swift](../Packages/TheseusKit/Sources/TheseusCore/Applets/Runtime/AppletAsk.swift)

### Other ways of running unread code

| How the code arrives | What it can reach | Pinned to |  
| --- | --- | --- | 
| `curl https://example.com/install.sh \| bash` | Everything your user account can, and the whole Mac if it asks for `sudo` and you type the password. | Nothing. The server picks what it sends on each request. |
| `git clone`, then `./install.sh` or `make install` | Everything your user account can. | The commit you cloned. | 
| `npm install` | Before [npm 12](https://github.blog/changelog/2026-06-24-upcoming-breaking-changes-for-npm-v12/), every dependency’s install script ran with your account’s access. Version 12 skips those scripts unless you allow them. The package’s code still gets that access the first time you import it or run its command. | The lockfile, when there is one. |
| `pip install` | A source distribution runs its build code with your account’s access during the install. A wheel runs nothing until it is imported, and then gets the same access. | Version pins and hashes, if you wrote them. |
| `cargo build` | Every dependency’s `build.rs` and procedural macros run with your account’s access during the build. | `Cargo.lock`, when there is one. |
| An applet in a cloned repository | Its own data files and the capabilities you approved. Every step is sandboxed, the compile included. | The commit you cloned and the SHA-256 of its manifest. |

#### Eight things the other methods can reach and an applet cannot

An applet has less access to your Mac than every other method, **because no step runs its code outside a sandbox**. The other rows can access everything in this list, and the applet cannot reach any of it:

1. Files in your home folder: SSH keys in `~/.ssh`, cloud credentials such as `~/.aws`, etc.
2. Startup items. It cannot write outside its container, so it cannot add a launch agent, a login item or a line to your shell profile.
3. The network, this Mac's own services included.
4. Other programs. It cannot start a shell, `osascript`, `curl`, `git`, `ssh` or `sudo`, and it cannot open a URL or another app.
5. What is on the clipboard, unless you paste it into one of the applet’s text fields.
6. Camera, microphone, contacts, calendars, photos and location. The runner has no entitlement for any of them, while a script in a terminal gets whatever that terminal was granted, up to Full Disk Access.
7. Your Claude sessions in `~/.claude/`: its tools, its connectors, the project’s files and its conversations. Claude reads what an applet shows only after you vouch for it, unless Claude wrote it.
8. Other applets: their processes, containers and data files.

An applet is behind the other rows in three ways:

- Nobody reviews or signs it. Its only reputation is the repository or account it came from.
- The sandbox around it is young. Apple wrote the App Sandbox, but the deny rules, the XPC connection’s checks and the network rules first shipped in December 2026 and no one outside the project has attacked them, whereas browser sandboxes have had bug bounties on them since about 2010. The compile step also depends on `sandbox-exec`, which Apple marks deprecated.
- The comparison is unfair to the tools above. They install software that works on your files, and an applet cannot: no capability gives it a file or a folder. A file’s contents reach it only as a copy, when you pick the file, drop it on the applet’s tab or ask Claude to send it with `send_to_applet`. A tool that has to read or change your files cannot be an applet.
