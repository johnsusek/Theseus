# Architecture

A solid arrow points from a target to a module it imports. A dotted arrow points to a target the app bundles.

```mermaid
flowchart TD
  subgraph Executables
    App["Theseus.app<br/>App/"]
    Agent["TheseusAgent<br/>launch agent: triggers, stats, usage"]
    Widgets["TheseusWidgets<br/>WidgetKit"]
    Runner["TheseusRunner<br/>ExtensionKit sandbox"]
  end

  UI["TheseusUI<br/>shared views"]
  WidgetViews["WidgetViews"]
  ExtKit["TheseusExtensionKit<br/>extension and artifact API"]

  subgraph TheseusKit["Packages/TheseusKit"]
    Renderer["TheseusRenderer<br/>transcript text, highlighting"]
    Core["TheseusCore<br/>app model, no AppKit"]
    Workspace["ClaudeWorkspace<br/>sessions, CLI, mods, stats"]
    Stats["StatsSnapshot<br/>widget data"]
    Triggers["Triggers<br/>schedules, trigger files"]
  end

  subgraph External["Swift packages"]
    Engine["ClaudeEngine"]
    Markdown["MarkdownEngine"]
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
