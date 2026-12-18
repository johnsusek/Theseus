<p align="center"><img src="docs/icon.png" width="128" height="128" alt="Theseus app icon"></p>

<h1 align="center">Theseus</h1>

Theseus is the best native Mac app for [Claude Code](https://code.claude.com). If `claude` works in your terminal, Theseus works: it uses your subscription not API tokens.

![A conversation showing the git diff for a new --round flag, with scaler.py open in the Viewer and a sidebar of pinned conversations, folders and nested subagents](docs/screenshots/conversation.png)

The Activity panel lists each turn's prompts, edits and pages, and the Memories sidebar shows CLAUDE.md and the project's memories.

![A conversation waiting on a question about rounding, with the Activity panel listing recent edits and the Memories sidebar](docs/screenshots/activity.png)

Artifacts written in Swift run as native views in the Viewer, and the Artifacts sidebar lists every artifact in the project.

![The Artifacts sidebar with Recipe Scaler selected, and its servings stepper and scaled ingredient list in the Viewer](docs/screenshots/artifacts.png)

## Why

> Why not just use the official app? 

The official app is a great web app, but not a great Mac app. It's totally possible to create a great native Mac client that matches Claude Code in functionality. Even better we can be leaner, add some cool macOS specific features, and offer more customization. 

> Why not the other third-party apps?

They are often web apps like the official client, and multi-backend so they have to be designed for the lowest common denominator. Also they mostly use pay-per-token model APIs, not your Claude subscription. Or they will just wrap `claude -p` for every turn, exiting after each reply. You can't build anything close to the official app's feature set like this. 

So, in short I couldn't find any:
- Well designed, native Mac apps
- With all the Claude Code features
## Download

* Install with Homebrew, which also installs Claude Code:
		`brew install --cask johnsusek/tap/theseus`
- Get the notarized DMG from the [latest release](https://github.com/johnsusek/Theseus/releases/latest). Each DMG has a GitHub build attestation, so you can know the app you are running is from the source code you see on GitHub.
## Build

```bash
git clone https://github.com/johnsusek/Theseus.git
```

```bash
cd Theseus && xcodegen generate && open Theseus.xcodeproj
```

Set `DEVELOPMENT_TEAM` in `project.yml` to your own team ID (or pick your team under Signing & Capabilities), then build and run the Theseus scheme. Xcode fetches ClaudeEngine and the other Swift packages from GitHub.

To work on ClaudeEngine at the same time, clone it beside this folder. `scripts/install.sh` builds a Debug copy against that checkout instead of the GitHub one and replaces `/Applications/Theseus.app`:

```bash
git clone https://github.com/johnsusek/ClaudeEngine.git ../ClaudeEngine
```

```bash
scripts/install.sh
```
## Architecture

### Packages
These additional packages were written to support Theseus.

- [ClaudeEngine](https://github.com/johnsusek/ClaudeEngine) runs the Claude Code CLI over its stream-json and control protocols.
- [FolderKit](https://github.com/johnsusek/FolderKit) lists, watches and changes files in the Files sidebar.
- [TabKit](https://github.com/johnsusek/TabKit) draws the Viewer’s tab strip.
- [swift-markdown-engine](https://github.com/johnsusek/swift-markdown-engine), a fork of [werk-42/swift-markdown-engine](https://github.com/werk-42/swift-markdown-engine), edits Markdown in the Viewer.


A solid arrow points from a target to a module it imports. A dotted arrow points to a target the app bundles.

```mermaid
flowchart TD
  subgraph Executables
    App[“Theseus.app<br/>App/“]
    Agent[“TheseusAgent<br/>launch agent: triggers, stats, usage”]
    Widgets["TheseusWidgets<br/>WidgetKit"]
    Runner["TheseusRunner<br/>ExtensionKit sandbox"]
  end

  UI["TheseusUI<br/>shared views"]
  WidgetViews["WidgetViews"]
  ExtKit["TheseusExtensionKit<br/>extension and artifact API"]

  subgraph TheseusKit["Packages/TheseusKit"]
    Renderer["TheseusRenderer<br/>transcript text, highlighting”]
    Core[“TheseusCore<br/>app model, no AppKit”]
    Workspace[“ClaudeWorkspace<br/>sessions, CLI, mods, stats”]
    Stats[“StatsSnapshot<br/>widget data”]
    Triggers[“Triggers<br/>schedules, trigger files”]
  end

  subgraph External[“Swift packages”]
    Engine[“ClaudeEngine”]
    Markdown[“MarkdownEngine”]
    TabKit
    FolderKit
    SwiftTerm
    Sparkle
  end

  CLI["claude CLI<br/>stream-json, mcp_message"]

  App --> UI & ExtKit & Triggers & FolderKit & SwiftTerm & Sparkle
  App -. embeds .-> Agent & Widgets & Runner
  Agent --> Workspace & Triggers & Stats
  Widgets --> WidgetViews --> Stats
  Runner --> ExtKit
  UI --> Renderer & Core & Workspace & Markdown & TabKit
  Renderer --> Core --> Workspace --> Engine
  Workspace --> Stats
  Engine --> CLI
```

| Target | Folder | Role |
| --- | --- | --- |
| Theseus.app | `App/` | Windows, transcript, Viewer, sidebar, prompt, search, mods |
| TheseusAgent | `Agent/` | Launch agent that runs triggers, collects stats and probes usage |
| TheseusWidgets | `DesktopWidgets/` | Desktop widgets drawn from `StatsSnapshot` |
| TheseusRunner | `Runner/` | Sandboxed process for Swift extensions and native artifacts |
| TheseusUI | `TheseusUI/` | Static library of views the app and hostless tests share |
| TheseusExtensionKit | `TheseusExtensionKit/` | Framework that extensions and native artifacts import |
| TheseusKit | `Packages/TheseusKit/` | AppKit-free libraries, tested with `swift test` |
## License

MIT. See [LICENSE](LICENSE).
