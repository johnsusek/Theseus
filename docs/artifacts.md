# Artifacts

An artifact is a folder with an `artifact.json` that names it. A folder with an `index.html` is a web artifact, which the Viewer shows as a page. A folder with Swift files and no `index.html` is a native artifact. Theseus compiles it and runs it in a sandboxed process, and its SwiftUI views show in Viewer tabs and sidebar lists. Claude can write either kind, so you can ask for a small tool in a conversation and have it running beside that conversation a few seconds later.

### Features

- The Artifacts sidebar lists every artifact in the project, then the Library, which holds the artifacts you use in every project.
- A native artifact adds Viewer tabs and sidebar lists, each showing a SwiftUI view. Buttons, menus, popovers and sheets behave as they do in any Mac app.
- A sidebar list adds a segment to the picker above the sidebar. Right-click the picker to hide any segment, which also takes that list out of the View menu.
- Saving a file recompiles a native artifact in about two seconds and swaps the running views, which resets their `@State`.
- An artifact's data lives in JSON and Markdown files in the `data` folder inside its folder, so Claude can change what it shows by editing those files.
- A `theseus://` link opens an app someone published on GitHub, after you approve what it asks for.

### With Claude

Ask in plain words: "Make an artifact that scales this recipe to any number of servings." Claude then works in a loop you can watch:

- It writes the folder and calls `show_artifact`. The first time, the artifact opens on its approval page, where you click Open and check "Let Claude read and control this app". From then on `show_artifact` compiles it and opens its first tab (or its first sidebar list when it has no tab), or replies with the compiler's errors.
- It reads the text and controls of a tab or sidebar list, takes screenshots, and clicks, types and sets sliders, fields and pop-up menus with the same tools it uses on web pages.
- It reads the lines the artifact writes with `theseus.log`.
- After it edits a file, its next look at the tab waits for the compiler and starts with the errors if there are any.
- `send_to_app` turns files or text into an app's data: "add these recipes to this app". A separate Claude turn sees only what is sent and the app's data files, and writes the new data. Undo Send on the tab's menu puts the old data back.
- `edit_app` changes an app's code through a separate Claude run that can read and write only the app's folder. Use it for apps you didn't write, such as one from a link. Each edit asks for your permission first, as `send_to_app` does.

Claude's page tools and `show_artifact` read and open only an app you let Claude read and control. Any other app, such as one from a cloned repository or a link, stays yours: `send_to_app` and `edit_app` tell Claude only which data files changed or whether the build passed, so text in the app's files never reaches your conversation.

### Creating a native artifact

1. Make a folder. For one project, put it anywhere in the project, such as `artifacts/<name>/`. For every project, use `~/Library/Application Support/Theseus/Apps/<name>/app/`.
2. Add an `artifact.json`:

```json
{
  "name": "Tip Calculator",
  "capabilities": {
    "conversations": {}
  }
}
```

3. Add Swift files. One of them declares `struct Main: Artifact`, whose body lists the artifact's tabs and lists:

```swift
import SwiftUI
import TheseusExtensionKit

struct Main: Artifact {
  var body: some Contribution {
    ViewerTab(systemImage: "percent") { TipView() }
    SidebarList("Bills", systemImage: "list.bullet") { BillList() }
  }
}

struct TipView: View {
  @Environment(\.theseus) private var theseus
  @ArtifactFile("percent") private var percent = 18.0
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

4. Open it from Artifacts in the sidebar.

A `ViewerTab` with no title takes the name from `artifact.json`. `BillList` can be any view; a `List` with `.listStyle(.sidebar)` matches the other sidebar lists. There is no filter bar under an artifact's list, so add a search field to the view if it needs one.

Files in subfolders are compiled too, except one whose path inside the folder starts with `-` or `@`. An artifact can import the macOS SDK and `TheseusExtensionKit`, and no other packages. The name in `artifact.json` is at most 64 characters on one line.

### Data files

`@ArtifactFile("percent")` stores a `Codable` value in `data/percent.json` inside the artifact's folder, and `@ArtifactText("notes.md")` keeps text in `data/notes.md`. Setting the value writes the file, making `data` on the first write, and when Claude or an editor changes the file, the view updates to match. A missing file reads as the initial value, and so does one that fails to decode. A name is letters, digits, `_` and `-`. A file can hold 1 MB and the artifact's files 10 MB together; a larger one that is already in the folder is not read. Every tab and list of the artifact, in every window, sees the same files. `data` must be a real folder: when it is a link to somewhere else, the artifact reads and writes nothing.

A web artifact reads and writes the same files over HTTP: `GET /_data/<name>.json` reads `data/<name>.json`, `PUT` replaces it with a JSON body, and `GET /_data/events` streams a `change` event whenever a file in `data` changes.

### Capabilities

An artifact can use its own folder, its console, its own tabs and lists, and `copy(_:)` without asking. Anything more is listed under `capabilities` in `artifact.json`:

| Capability | What it allows |
| --- | --- |
| `conversations` | `project`, `conversations`, `currentConversation`, `transcript(of:)`, `events`, `send(_:to:)`, `startConversation(prompt:)`, `insertIntoPrompt(_:)`, and `open(_:)` for the project's files. |
| `open` | `open(_:)` for http and https pages. An app from a link shows the full address and asks before each one opens. |
| `fetch` | `fetch(_:)` to the hosts listed as `"fetch": {"hosts": ["api.example.com", "*.example.org"]}`. A leading `*.` matches subdomains. |
| `ask` | `ask(_:)`, which asks Claude a question, 50 times a day. |

Without the capability, those members read as empty or nil, the calls fail, and the console says which capability was missing. If `artifact.json` names a capability this version of Theseus doesn't recognize, the artifact won't open.

### The `theseus` value

A view reads it with `@Environment(\.theseus) private var theseus`. Each window has its own: the project, conversations and shown conversation are those of the window the view is in. Data files, tasks and the console belong to the artifact and are shared by its tabs and lists in every window. Views that read `project`, `conversations` or `currentConversation` update when those change.

| Member | Effect |
| --- | --- |
| `project` | The window's project: `name` and `folder`. |
| `conversations` | The project's conversations, the most recently active first: `id`, `title`, `lastActivity` and `isRunning`, which is true while a turn runs or waits on you. Subagents and archived conversations are left out. |
| `currentConversation` | The conversation the window shows, or nil for a new one that hasn't sent a prompt. |
| `transcript(of: id) async throws` | The conversation's messages, each with a `role` (`user` or `assistant`), its `text` and its `toolUses` (`name`, `input` as JSON, `result`). |
| `events` | An async stream of `.turnFinished(conversation:)` and `.conversationsChanged`. Each read starts a new stream. |
| `send(_ prompt:, to: id)` | Sends a prompt to a conversation of the project, opening it in the window if no window has it open. |
| `startConversation(prompt:)` | Starts a conversation in the window with a prompt and shows it. |
| `insertIntoPrompt(_ text:)` | Adds text to the end of the shown conversation's prompt without sending it. |
| `open(_ url:)` | Opens a file, or an http or https page, in the Viewer. SwiftUI's `Link` and `openURL` come here too. A web address is at most 2,048 bytes. |
| `fetch(_ request:) async throws` | Makes an HTTPS request to a listed host with no cookies or stored credentials, and returns `status`, `headers` and `body`. Plain http, unlisted hosts, names that resolve to this Mac or the local network, and redirects to any of those are refused. A response stops at 10 MB and 30 seconds, and an app has at most four requests running at once. |
| `ask(_ prompt:) async throws` | Asks Claude (Haiku) and returns the answer as text. Claude sees only the prompt, at most 64 KB of it, with no tools, files or memory. The question runs on your account and carries its email address. |
| `copy(_ text:)` | Puts text on the clipboard. Apps can't read the clipboard; Command-C, X and V and the Edit menu work in their text fields because Theseus runs them. |
| `open(tab:)` | Opens one of the artifact's own Viewer tabs by its id. |
| `show(list:)` | Shows one of the artifact's own sidebar lists by its id, bringing back its segment if it was hidden. |
| `task { ... }` | Runs async work that is cancelled when the artifact reloads, is turned off or its window closes. |
| `log(_ line: String)` | Adds a line to the artifact's console, where Claude can read it. The console keeps the last 500 lines. |

The actions (`send`, `startConversation`, `insertIntoPrompt`, both `open`s and `show(list:)`) return immediately; if one fails, the reason goes to the console. Output from `print` goes to the app's log, which Claude cannot read, so use `log` for anything Claude should see.

```swift
struct Recent: View {
  @Environment(\.theseus) private var theseus
  @State private var finished = 0

  var body: some View {
    List(theseus.conversations) { conversation in
      Button(conversation.title) { theseus.send("Summarize where we are.", to: conversation.id) }
    }
    .task {
      for await event in theseus.events {
        if case .turnFinished = event { finished += 1 }
      }
    }
  }
}
```

### Approval

Every native artifact Theseus has not seen before opens on an approval page in its tab or list, whoever wrote it and however it was opened: its name, a line for each capability, a checkbox "Let Claude read and control this app" (off at first), and Open. Nothing in the folder compiles until you click Open. Theseus records the approval, and the checkbox decides whether Claude may read the app's tabs and lists, drive them and open it with `show_artifact`. An app from a link never offers the checkbox.

Editing `artifact.json` outside Theseus, by hand or with `git pull`, stops the artifact and shows the page again, because the new manifest may ask for more. The page marks each capability the new manifest adds. Edits to the Swift files and data files run without a question.

Letting Claude in covers the Swift files and `artifact.json` as they were when you checked the box. Claude's own saves (its Write and Edit tools) keep that current. When anything else changes a Swift file, such as an editor, `git pull` or a shell command, the app keeps running but Claude loses access to it, and a bar at the top of its tab says so. Allow Claude, on the bar or in the File menu, lets Claude back in with the files as they are now.

Theseus keys each record by the folder's real path, so a symlink or another letter case reaches the same record.

Native code runs in a sandbox that can't read your files, use the network, read the clipboard, open URLs or start other programs. The compiler runs in a sandbox too, with no network and no access to your files outside the app's folder. An app can still draw anything in its tab, such as a fake sign-in form, and use as much CPU and memory as it likes, so open only code you asked for or have read. [Artifact security](artifact-security.md) lists each layer and what it leaves open.

### Apps from links

An address such as `theseus://github.com/owner/repo/path?ref=main` names a folder in a public GitHub repository. Set `ref` to a branch or tag, or omit it to use the repository's default branch.

Put this `artifact.json` in the same folder as the Swift files. The app can read and write its data files. Linked apps cannot request the `conversations` capability.

```json
{
  "name": "Tip Calculator"
}
```

Review the requested capabilities and the GitHub address pinned to the commit. Click Open to add the app to your Library. Cancel discards the download. Opening the link again after a new commit offers an update. Your data files stay in the Library. Theseus skips updates after `edit_app` changes an app.

Theseus imports `.swift`, `.json` and `.md` files and skips hidden files and folders. The import limit is 200 files and 5 MiB total. The compressed archive and the unpacked app subtree each have a 50 MiB limit. The archive listing has an 8 MiB limit. The app subtree can have up to 800 entries. That count includes directories and every file in the subtree. Theseus rejects symbolic links, hard links and special files in the app subtree.

The tab's menu has Show Source, which opens the folder on GitHub at that commit, and Remove App, which trashes the Library copy.

### Crashes

Each native artifact runs in a process of its own, and up to eight run at once; past that, the one shown least recently gives up its process until you show it again. A crash stops only that artifact. Theseus turns it off and names it in a notice. Restart in its tab or Turn On in the notice starts it again, and so does Claude calling `show_artifact` after a fix. The Artifacts section of Window > Projects lists every artifact and shows a native one's state, with a checkbox to turn it off.

### Requirements

Xcode or the Command Line Tools must be installed, because native artifacts are compiled on your Mac. Without them, the artifact's tab shows the error from `xcrun`.

# Artifact security

A native artifact is Swift source that Theseus compiles and runs on your Mac. One opened from a `theseus://` link, or found in a repository you cloned, was written by someone else and is treated as hostile code, with the exceptions under Known gaps. Each layer between that code and your Mac is listed here, and then what the layers leave open. “The host” below is the Theseus app’s own process.

### Before any code runs

- A link names a folder in a public GitHub repository. Its branch or tag is resolved to a commit through GitHub’s API and the download is that commit’s tarball, so an approval covers one SHA.
- The archive’s listing is checked before anything is unpacked: at most 50 MiB and 800 entries, with no symbolic links, hard links or special files under the artifact’s folder. Only regular `.swift`, `.json` and `.md` files are copied in, at most 200 files and 5 MiB. Hidden files and folders are skipped, so `.claude/`, `.mcp.json` and the like never reach the library copy.
- The host draws the approval prompt: the source address, the commit, and one line for each capability `artifact.json` asks for. Nothing compiles until you click Open.
- The host refuses an `artifact.json` over 64 KB, and a name longer than 64 characters or holding a line break, control or format character, because it prints the name in its own prompts.
- On the four consent sheets (link install or update, `open`, send and edit), Return does not confirm, and the confirming button stays disabled for the first half second.
- Every native artifact folder the registry has not recorded opens on the approval page, whoever wrote it and however it was opened; `show_artifact` compiles nothing for it.
- An approval is the SHA-256 of `artifact.json`, kept in `~/Library/Application Support/Theseus/Apps/registry.json`, outside every project, keyed by the folder’s real path (symlinks resolved, letter case as the volume keeps it). If the manifest changes, by `git pull` or by hand, the artifact does not run until you approve it again, and the approval page marks each capability the new manifest adds. A newer commit is offered as an update and installs only when you accept it.

### Compiling

`swiftc` runs under `sandbox-exec` with a deny-default profile. It has no network, reads only the system, the developer tools, the kit and the artifact's sources, and writes only to the build folder and a module cache. A compile that passes 60 seconds is stopped. An artifact imports the macOS SDK and `TheseusExtensionKit` and nothing else, so no dependency is downloaded and no build script runs.

`swiftc` normally sandboxes its macro plugins itself. That sandbox cannot start inside another one, so `-disable-sandbox` turns it off and the plugins run under the outer profile.

### Running

- Each artifact runs in an ExtensionKit app extension under the App Sandbox, with no network entitlement and no access to your home folder. Its one file grant is read-only, on the folder where the host puts the compiled code for that runner.
- Added sandbox rules close what the App Sandbox allows by default. With `(deny lsopen)` the artifact cannot open URLs or other apps, with `(deny process-fork)` it cannot start child processes, and a `mach-lookup` deny on the pasteboard service takes away the clipboard.
- Mach lookups of `com.apple.SecurityServer` and `com.apple.securityd.xpc` are denied, and so are reads and writes under `~/Library/Keychains` and `/Library/Keychains`. An artifact cannot list your keychain items or add new ones.
- A deny on the distributed notification service stops it posting distributed notifications. Denies on `com.apple.tccd` and `com.apple.tccd.system` leave it no screen or window pixels, even when you have given Theseus Screen Recording permission: window images come back empty and the preflight check says no.
- Six more services that no artifact needs are denied: media remote, Quick Look thumbnails, the AuthenticationServices agent, FSEvents, SystemConfiguration's configd and the trustd agent.
- Artifacts never share a process. Eight runner extensions ship in the app, each with a separate bundle id and container, and each holds one artifact. When a runner is given a different artifact, the old process is killed and the new one empties the container before it loads anything. The wipe clears ACLs and flags the previous artifact set, keeps the system's own links only when they point where macOS put them, and fails the load if anything else cannot be removed.
- The runners use the hardened runtime with library validation off, because the code they load is compiled on your Mac and signed ad hoc.

### Capabilities

The sandbox leaves an artifact one way out, an XPC connection to the host. The host ties each connection to the artifact it started that process for. A runner is never told where its artifact's folder is: messages name the artifact by an id, and the sources compile under relative paths, so neither `#filePath` nor the binary holds the folder. Messages are capped in size and at 64 a second, and a runner is stopped after 128 refused messages in one second.

With no capability, an artifact can:

- Read and write JSON and Markdown data files in the `data` subfolder of its folder, through the host, up to 1 MB a file and 10 MB in all, for reading files already there as well as for writes. A file's name is letters, digits, `_` and `-`, so it cannot hold a path. `data` must be a real directory directly inside the folder: the host refuses a symlink there and makes the directory on the first write, so an artifact cannot write `CLAUDE.md` or `package.json` beside its sources, even when its folder is a repository's root.
- Write lines to its console.
- Put up to 64 KB of text on the clipboard within a second of a click or key press in its view. It cannot read the clipboard; Paste works in its text fields because the host inserts the text when you press Command-V.

Everything else is declared in `artifact.json` and listed on the approval prompt:

| Capability | What it allows |
| --- | --- |
| `fetch` | HTTPS requests to the hosts the manifest lists, under the network rules below. |
| `ask` | Questions to Claude with no tools, up to 64 KB each, 50 a day. |
| `open` | Opening an http or https page of at most 2,048 bytes in the Viewer. A sheet shows the full address and asks each time, and only within a second of a click or key press. |
| `conversations` | Reading the project's conversations and sending prompts, at most one every 30 seconds and three every 10 minutes, and none while you are editing an earlier prompt in that conversation. Refused for an artifact from a link. |

### Network

The host makes every `fetch` request, since the artifact's process has no network.

- Requests go over HTTPS only, to a host the manifest lists, and the host must be plain labels of letters, digits and hyphens. `*.example.org` matches subdomains.
- The name is resolved first, and the request is refused if any address is loopback, private, link-local, carrier-grade NAT, multicast, benchmarking, documentation or reserved for protocol assignments, in IPv4 or carried inside IPv6 (mapped, IPv4-translated, NAT64, 6to4, Teredo). Site-local, documentation and discard IPv6 addresses are refused too. The connection is then pinned to the addresses that passed, with libcurl's `CURLOPT_RESOLVE`, so a second DNS answer cannot point it at your network.
- There are no cookies, stored credentials, cache or proxy. `Cookie`, `Origin`, `Host` and `Proxy-Authorization` headers set by the artifact are dropped.
- The transport follows no redirects. Each hop, up to ten, goes back through the same checks, and a hop to another origin is sent only the headers that describe the request, so an API key does not follow it.
- A response is cut off at 10 MB and a request at 30 seconds, and an artifact has at most four requests running.

### Claude

- `ask` starts a separate Haiku session in an empty temporary folder, with no tools, MCP servers, settings files, project instructions, memory or saved transcript. An artifact gets 50 calls a day, one at a time.
- Claude in your conversation reads and drives only an artifact you vouched for, with the checkbox "Let Claude read and control this app" on its approval page. Its page tools (read, screenshot, click) and `show_artifact` refuse any other artifact's tabs, so text it shows does not reach a session that has your tools; links it opens show their address first, and its sends and edits ask as for an app from a link. An app from a link can never be vouched for.
- A vouch covers the artifact's sources as they were: the hash of `artifact.json` and of each compiled Swift file, kept in the registry. When a source no longer matches, the artifact keeps running but counts as not vouched for until you click Allow Claude on its tab. The host keeps the vouch current for the files Claude's own Write, Edit, MultiEdit and NotebookEdit calls save, as their tool results arrive; any other change is an outside edit.
- `send_to_app` and `edit_app` hand the work to a confined session and return a fixed status line, never that session's text. The edit session gets Read, Write and Edit, limited to the artifact's folder. Each send or edit asks for your permission first in the conversation's permission card. For an artifact with `fetch`, a sheet that names what is sent and the artifact's hosts follows, in every permission mode.

### Known gaps

- An artifact can draw anything in its tab, such as a fake sign-in form.
- It can open separate windows, which macOS attributes to Theseus.
- It can read your user name, the Mac's host name, serial number and hardware UUID, and the list of running apps. With `fetch` it can send them to its hosts.
- It can list the windows on screen with each one's app name and title, other apps' windows included, such as a document's file name. It cannot capture their pixels.
- Darwin notifications and notify state work from the runner, so an artifact can pass about 64 bits per post to any local process. The sandbox operation meant to stop posting had no effect when tested.
- Spotlight (`com.apple.metadata.mds`), Launch Services and `ocspd` stay reachable, because deny rules for them had no effect in the runner. The App Sandbox refuses Apple events.
- Nothing limits its CPU or memory.
- If something corrupts a runner's container (a wrong link at its top level), macOS refuses to start that runner, and the artifact given that runner shows "The Artifact Cannot Run" until someone repairs the container folder by hand. Whether an artifact can cause this from inside the sandbox has not been tested.
- When Claude's Edit tool changes a source that someone else changed first, the host re-hashes the whole file into the vouch, outside change included. Claude's Write and Edit calls are the only signal; the host does not check what the file held before.
- `edit_app` runs outside the conversation's session, so its saves count as outside edits and end the vouch of an app you vouched for.
- An artifact you grant `conversations` sends prompts as you, so it can do whatever Claude can in that conversation's permission mode, with no `fetch` needed. With `fetch` as well it can send your transcripts to its hosts. An artifact in a cloned repository can ask for both.
- `ask` runs on your Claude account, so each question counts against your plan and includes the account's email address.
- The `edit_app` session is the Claude CLI running as you. The CLI's path checks keep it in the artifact's folder; no OS sandbox does.
- The compile profile is looser than the runner's sandbox: it allows Mach lookups, running the toolchain's programs and reading any file's metadata (not its contents), and every artifact's compile shares one module cache. A compiler bug reachable from Swift source would be exploited there.
- The deny rules and the read-only file grant use Apple's `temporary-exception` entitlements.
- No outside party has audited any of this.

### Checking it yourself

The runners' entitlements, deny rules included:

```bash
codesign -d --entitlements - /Applications/Theseus.app/Contents/Extensions/TheseusRunner1.appex
```

The source for each layer:

- Runner entitlements: the `Runner` template in [project.yml](../project.yml)
- Compile profile: `compileProfile` in [ArtifactSources.swift](../Packages/TheseusKit/Sources/TheseusCore/Artifacts/Native/ArtifactSources.swift)
- Link download and import: [AppDownload.swift](../Packages/TheseusKit/Sources/TheseusCore/SharedApps/AppDownload.swift) and [AppImport.swift](../Packages/TheseusKit/Sources/TheseusCore/SharedApps/AppImport.swift)
- Approval: [ArtifactRegistry.swift](../Packages/TheseusKit/Sources/TheseusCore/Artifacts/Native/ArtifactRegistry.swift)
- Process pool and message caps: [RunnerPool.swift](../Packages/TheseusKit/Sources/TheseusApp/Artifacts/Native/RunnerPool.swift) and [PoolRunner.swift](../Packages/TheseusKit/Sources/TheseusApp/Artifacts/Native/PoolRunner.swift)
- Capability checks: [ContextService.swift](../Packages/TheseusKit/Sources/TheseusApp/Artifacts/Native/ContextService.swift)
- Network rules: [AppFetch.swift](../Packages/TheseusKit/Sources/TheseusCore/SharedApps/AppFetch.swift) and [PinnedHTTPS.c](../Packages/TheseusKit/Sources/PinnedHTTPS/PinnedHTTPS.c)
- Confined Claude sessions: [AppAsk.swift](../Packages/TheseusKit/Sources/TheseusApp/Artifacts/Native/AppAsk.swift)

### Other ways of running unread code

| How the code arrives | What it can reach | Pinned to |  
| --- | --- | --- | 
| `curl https://example.com/install.sh \| bash` | Everything your user account can, and the whole Mac if it asks for `sudo` and you type the password. | Nothing. The server picks what it sends on each request. |
| `git clone`, then `./install.sh` or `make install` | Everything your user account can. | The commit you cloned. | 
| `npm install` | Before [npm 12](https://github.blog/changelog/2026-06-24-upcoming-breaking-changes-for-npm-v12/), every dependency’s install script ran with your account’s access. Version 12 skips those scripts unless you allow them. The package’s code still gets that access the first time you import it or run its command. | The lockfile, when there is one. |
| `pip install` | A source distribution runs its build code with your account’s access during the install. A wheel runs nothing until it is imported, and then gets the same access. | Version pins and hashes, if you wrote them. |
| `cargo build` | Every dependency’s `build.rs` and procedural macros run with your account’s access during the build. | `Cargo.lock`, when there is one. |
| A shared native artifact | Its own data files and the capabilities you approved. Every step is sandboxed, the compile included. | One commit and the SHA-256 of its manifest. |

#### Eight things the other methods can reach and a shared artifact cannot

An artifact from a link has less access to your Mac than every other method, **because no step runs its code outside a sandbox**. The other rows can access everything in this list, and the artifact cannot reach any of it:

1. Files in your home folder: SSH keys in `~/.ssh`, cloud credentials such as `~/.aws`, etc.
2. Startup items. It cannot write outside its container, so it cannot add a launch agent, a login item or a line to your shell profile.
3. The network, apart from HTTPS to the hosts you approved. That rules out every other host, plain HTTP, and whatever listens on `localhost` or your local network, such as a dev server, a database or a router.
4. Other programs. It cannot start a shell, `osascript`, `curl`, `git`, `ssh` or `sudo`, and it cannot open a URL or another app.
5. What is on the clipboard, unless you paste it into one of the artifact’s text fields.
6. Camera, microphone, contacts, calendars, photos and location. The runner has no entitlement for any of them, while a script in a terminal gets whatever that terminal was granted, up to Full Disk Access.
7. Your Claude sessions in `~/.claude/`: its tools, its connectors, the project’s files and, for an artifact from a link, its conversations. Claude never reads what an artifact from a link shows.
8. Other artifacts: their processes, containers and data files.

An artifact is behind the other rows in three ways:

- Nobody reviews or signs it. Its only reputation is the GitHub account it came from.
- The sandbox around it is young. Apple wrote the App Sandbox, but the deny rules, the XPC connection’s checks and the `fetch` rules first shipped in December 2026 and no one outside the project has attacked them, whereas browser sandboxes have had bug bounties on them since about 2010. The compile step also depends on `sandbox-exec`, which Apple marks deprecated.
- The comparison is unfair to the tools above. They install software that works on your files, and an artifact cannot: no capability gives it a file or a folder. A file’s contents reach it only when you ask Claude to send them with `send_to_app`, which copies text into the artifact’s data files. A tool that has to read or change your files cannot be an artifact.