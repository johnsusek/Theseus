<p align="center"><img src="docs/icon.png" width="128" height="128" alt="Theseus app icon"></p>

<h1 align="center">Theseus</h1>

Theseus is the best native Mac app for [Claude Code](https://code.claude.com). If `claude` works in your terminal, Theseus works: it uses your subscription not API tokens.

![A conversation showing the git diff for a new --round flag and explaining it, beside a sidebar of pinned sessions, sessions and subagents](docs/screenshots/conversation.png)

More in [SCREENSHOTS.md](SCREENSHOTS.md).

## Theseus Tracker

[Theseus Tracker](https://johnsusek.github.io/Theseus/) compares Theseus `main` with Claude Code Desktop. Browse XML tag, transcript, and tool coverage, and follow release changes.

![Support counts for common and all XML tags and tools](docs/parity.svg)

## Why

> Why not just use the official app? 

The official app is a great web app, but not a great Mac app. It's totally possible to create a great native Mac client that matches Claude Code in functionality. Even better we can be leaner, add some cool macOS specific features, and offer more customization. 

> Why not the other third-party apps?

They are often web apps like the official client, and multi-backend so they have to be designed for the lowest common denominator. Also they mostly use pay-per-token model APIs, not your Claude subscription. Or they will just wrap `claude -p` for every turn, exiting after each reply. You can't build anything close to the official app's feature set like this. 

So, in short I couldn't find any:
- Well designed, native Mac apps
- With all the Claude Code features

## About 

### Engine 

Each conversation runs in a separate `claude` process, driven over the control protocol the official app uses.

- Claude gets the same tools as in the official app: attached file previews and a browser.
- Conversations started in the official app show up in the sidebar, with streaming updates, because both read the same session files.
- Transcripts render with near parity to the official app.

![A conversation about a rounding helper, with scaler.py open in the Viewer beside it](docs/screenshots/viewer.png)

## Requirements

- macOS 26 or later
- Claude Code installed and logged in, with `claude` on your login shell's PATH

## Download

Get the notarized DMG from the [latest release](https://github.com/johnsusek/Theseus/releases/latest) and drag Theseus to Applications.

## Build

```bash
git clone https://github.com/johnsusek/Theseus.git
```

```bash
cd Theseus && xcodegen generate && open Theseus.xcodeproj
```

Set `DEVELOPMENT_TEAM` in `project.yml` to your own team ID (or pick your team under Signing & Capabilities), then build and run the Theseus scheme. Xcode fetches ClaudeEngine and the other Swift packages from GitHub.

To work on ClaudeEngine at the same time, clone it beside this folder. `scripts/install.sh` builds a Debug copy against that checkout instead of the GitHub one, replaces `/Applications/Theseus.app` and relaunches it:

```bash
git clone https://github.com/johnsusek/ClaudeEngine.git ../ClaudeEngine
```

```bash
scripts/install.sh
```

## Tests

```bash
xcodebuild -project Theseus.xcodeproj -scheme Theseus -destination 'platform=macOS' test
```

The `TheseusTests` target compiles the transcript, Markdown, sidebar and project menu models straight into the test bundle, so the tests run without launching the app or a CLI.

## License

MIT. See [LICENSE](LICENSE).
