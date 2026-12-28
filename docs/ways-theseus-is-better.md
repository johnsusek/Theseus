# Ways Theseus is better than the official app
## General

- Not an Everything App
- Native macOS app, 100% pure Swift; no Node or python hiding under the covers
- Does not hog memory
- A 30 MB download; the official app takes up 709 MB on disk
- No confusing blurry line between cloud and local  

## Windows and projects

- Real multi-window workflow: a floating sidebar and viewer window that changes based on project focused
- "Next Needing Attention" toolbar item & keyboard shortcut: quickly jump to next conversation
- Recent Conversations toolbar menu
- Each project has its own window, so projects can sit on different Spaces and displays.
- Project windows reopen at the size and position you left it, for spatial consistency.
- The Dock badge counts the conversations waiting on you across every project.
- Allow, deny or type a reply from the notification.
- Quick Conversation: a floating scratch window that needs no project.
- Toolbar project picker, compact but powerful way to navigate across projects.
- Toolbar conversation picker: run without the sidebar to save screen real-estate.
- Standard Mac toolbar: View > Customize Toolbar to reorder and remove items.
- Project and conversation jump bar (breadcrumbs): quickly navigate without a sidebar
- File jump bar (breadcrumbs): quickly navigate folders without a sidebar open

## Sidebar

- Multiline sidebar rows: show up to five lines of the last reply and/or the last prompt.
- Sessions started in a terminal, VS Code or the official app appear in the sidebar and stream live while they run there, and Theseus takes one over once the other app lets go of it.
- Tooltips show last prompt and response 
- Answer a question from its sidebar row without opening the conversation.

## Transcript

- Find (Command-F) searches the entire conversation, with Find Next, Use Selection for Find and Jump to Selection as in any Mac text app.
- Lens: view only images, diffs, files, or commands in a conversation

## Prompt

- Type a favorite's code at the start of a prompt (`fe: fix the build`) to switch model and effort and send in one step.
- Unsent prompt text is saved and comes back after a relaunch.
- Hide any button in the prompt box: just right click.
- A blank conversation shows the open tasks from your `HANDOFF.md`.
- Your macOS text replacements, smart quotes and smart dashes work in the prompt and follow System Settings.

## Viewer and files

- Right click on file tabs to duplicate, rename, trash.
- The Viewer keeps every file, image and web page a conversation showed as a gallery attached to that conversation, where browser tabs get closed and lost.
- Files open through Quick Look
- The Viewer's toolbar has a file proxy icon you can drag into Finder, Mail or any other app.
- File operations on files: rename, duplicate, make folders, and move to Trash with Undo.
- Drag files into and out of the file tree
- Edit a file while Claude does: changes to different lines merge, where the official app makes you pick one version.
- The jump bar in a Markdown file ends with a menu of its headings.
- Filter to show only changed files

## Menus and settings

- Menubar commands for almost all actions, the official app has minimal menubar commands just for controlling the UI 
- Native context menus instead of popovers drawn inside its window
- Options in the View menu, not a settings panel that covers the conversation.

## Scope

- It runs the `claude` already on your PATH, so there is no second sign-in and you choose which CLI version you run.

## Source

- Open source under MIT
- The engine is a separate Swift package, ClaudeEngine, that any Mac app can use to drive Claude Code over the same control protocol.

## Projects window

- Every project's conversations in one table: sort, group, filter and preview, or view as icons.
- Doctor finds broken config (settings that don't parse, MCP servers that can't start, two skills with one name) and opens a conversation to fix it.
- Coach turns `/insights` advice into a list you can try in a new conversation.

## Misc

- Run: Claude launch.json, supports VSCode tasks
- Desktop widgets that track your rate of quota usage - not just the current amount
- The usage popover warns when you're on pace to run out before the reset.
- Drag out any file or folder link out of the transcript into other apps
- Triggers beyond simple scheduling: anything Shortcuts can trigger on, file changes & more
- Triggers keep running while Theseus is quit, and a shell check can skip a run before it uses any tokens.
- Toolbar menu for viewing changed files quick
- Favorite prompts with one click sending on new conversations
- Applets: 100% real compiled Swift apps with Claude integration
- Local artifacts: Create web apps that work with Claude but hosted locally
- All of your conversations are searchable using Spotlight: inside and outside of the app.
- Bookmark conversations, server, files, pages: anything you'll want to come back to.
- Nod twice with your AirPods to approve a permission request, shake to deny.
- Support for non-Anthropic models: anything with an Anthropic-format API endpoint (`/v1/messages`)
- Use your trackpad to swipe between conversations
- Monitor your servers and tasks log from the sidebar
