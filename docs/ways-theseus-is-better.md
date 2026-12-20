# Ways Theseus is better than the official app

- Drag out any file or folder link out of the transcript into other apps
- View and delete project memories
- Triggers beyond simple scheduling: anything Shortcuts can trigger on & more


## General
- Not an Everything App
- Native macOS app, 100% pure Swift; no Node or python hiding under the covers
- Does not hog memory
- No confusing blurry line between cloud and local  

## Windows and projects

- "Next Needing Attention" toolbar menu
- Recent Conversations toolbar menu
- Each project has its own window, so projects can sit on different Spaces and displays.
- Project window reopens at the size and position you left it, for spatial consistency.
- The Dock badge counts the conversations waiting on you across every project.
- Toolbar project picker, compact but powerful way to navigate across projects.
- Toolbar conversation picker: run without the sidebar to save screen real-estate.
- Standard Mac toolbar: View > Customize Toolbar to reorder and remove items.

## Sidebar

- Sort by Attention lists the sessions waiting on you first; the official app sorts by last updated, date created or name.
- The Last Message filter hides sessions older than an hour, a day or any span you set: kill sidebar clutter.
- Multiline sidebar rows: show up to five lines of the last reply and/or the last prompt.
- Sessions started in a terminal, VS Code or the official app appear in the sidebar and stream live while they run there, and Theseus takes one over once the other app lets go of it.
- View > Show History (Command-Y) lists every session in the project by day, archived ones included, with a search field.
- Tooltips show last prompt and response 

## Transcript

- The whole conversation is one native text view, so a selection can run from the first prompt to the last reply.
- Find (Command-F) searches the entire conversation, with Find Next, Use Selection for Find and Jump to Selection as in any Mac text app.
- Every message stays loaded, so VoiceOver can reach all of them; the official app's setting for long transcripts warns that screen readers can't reach unloaded messages.

## Prompt

- Save a model and effort pair as a favorite and apply it with Command-1 through Command-9.
- Type a favorite's code at the start of a prompt (`fe: fix the build`) to switch model and effort and send in one step.
- Unsent prompt text is saved and comes back after a relaunch.
- Hide Send button option.
- Your macOS text replacements, smart quotes and smart dashes work in the prompt and follow System Settings.

## Viewer and files

- Right click on file tabs to duplicate, rename, trash.
- The Viewer keeps every file, image and web page a conversation showed as a gallery attached to that conversation, where browser tabs get closed and lost.
- Files open through Quick Look
- The Viewer's toolbar has a file proxy icon you can drag into Finder, Mail or any other app.
- File operations on files: rename, duplicate, make folders, and move to Trash with Undo.
- Drag files into an out of the file tree
- Filter to show only changed files

## Menus and settings

- Menubar commands for almost all actions, the official app has minimal menubar commands just for controlling the UI 
- Native context menus instead of popovers drawn inside its window
- Options in the View menu, not a settings panel that covers the conversation.

## Footprint

- Theseus is a 30 MB AppKit app; the official app is a 669 MB Electron app that carries its own copy of Chromium.
- Theseus sends nothing over the network itself: no analytics, no crash reporter, no update pings.

## Scope

- It does one thing, Claude Code: no Chat tab, no Artifacts, Scheduled or Plugins rows, and no account, billing or wellbeing settings.
- It runs the `claude` already on your PATH, so there is no second sign-in and you choose which CLI version you run.

## Source

- It is open source under MIT: about 20,000 lines of Swift you can read, patch and build.
- The engine is a separate Swift package, ClaudeEngine, that any Mac app can use to drive Claude Code over the same control protocol.

## Misc
- Run: Claude launch.json, supports VSCode tasks
- Desktop widgets that track your _rate_ of quota usage