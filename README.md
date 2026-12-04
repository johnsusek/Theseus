<p align="center"><img src="docs/icon.png" width="128" height="128" alt="Theseus app icon"></p>

<h1 align="center">Theseus</h1>

Theseus is the best native Mac app for [Claude Code](https://code.claude.com). If `claude` works in your terminal, Theseus works: it uses your subscription not API tokens.

![A conversation where Claude explains two failing tests, edits scaler.py and asks to run the tests again](docs/screenshots/conversation.png)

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

Theseus runs one `claude` process per conversation and drives it over the control protocol the official app uses. 

It also:

- Provides tools to Claude the same way the official app does: attached file previews, and a browser.
- Reads the same session files as the official app, so conversations started there show up in our sidebar, with streaming updates.
- Has near parity with the official app's transcript rendering. 

## Requirements

- macOS 26 or later
- Claude Code installed and logged in, with `claude` on your login shell's PATH

## Download

Get the notarized DMG from the [latest release](https://github.com/johnsusek/Theseus/releases/latest) and drag Theseus to Applications.

## Build

```bash
git clone https://github.com/johnsusek/Theseus.git
```

Put the MacTabs checkout at `../../MacTabs` relative to Theseus. For example, use `~/Code/MacTabs` if Theseus is at `~/Code/MacClaude/Theseus`.

```bash
cd Theseus && xcodegen generate && open Theseus.xcodeproj
```

Set `DEVELOPMENT_TEAM` in `project.yml` to your team ID, then build the Theseus scheme. Xcode fetches the remote packages from GitHub.

To work on ClaudeEngine at the same time, clone it beside this folder. Run `scripts/install.sh` to install a Debug build from that checkout at `/Applications/Theseus.app`:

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
