# Theseus Apps

A Theseus App is a Mac app that you build by talking to it. It has a Dock icon, windows and menus like any other app, plus a Claude panel that changes the code and works on the data as you use it.

## Make an app

1. Choose File > New Theseus App and give it a name.
2. The app opens in the Dock with that name and shows the Claude panel: "What do you want to build?"
3. Describe the app, such as "a home inventory by room, with photos". Claude asks at most two questions, then makes a first window with a few sample records in it.
4. Keep talking. Ask for a new column, a second window or a different layout, and the window changes in place.

Show Claude (Option-Command-K, or the Claude button in the toolbar) brings the panel back.

Claude picks an SF Symbol and a color for the app, and the Dock icon updates to match.

## Two kinds of request

Ask for a change to the app ("add a Value column", "group by room") and Claude edits the Swift code and rebuilds. Ask about or for work on the contents ("what's in the garage?", "move everything from the Den to the Living Room") and Claude reads and changes the records without touching code.

When a change renames a field or changes its type, Claude moves the existing records over in the same turn, so your data comes along.

## Records

Most apps start from a record browser: a sidebar of groups with counts, a sortable table, an inspector for the selected record, search, Add, Delete and undo. Edit cells in the table or the inspector.

Sample records carry a bar with Remove Samples. Remove them once you have entered real ones.

Each record is a JSON file in the app's folder, so the data stays readable outside the app.

## Files and photos

Drop files on any of the app's windows, or attach them in the Claude panel. Theseus copies them into the app, makes previews of images, and lists files no record uses yet under New Files.

An app can start work on dropped files by itself. When Claude builds an app that takes photos or receipts, it writes a trigger such as "Catalog new photos". A card in the panel asks you to approve it, and from then on, two seconds after your last drop, a new conversation starts in the app and adds records for the new files, up to 20 at a time. File > Triggers lists the app's triggers and pauses or resumes them. Editing a trigger needs your approval again.

## Versions

Theseus saves a version of the app, code and data together, at the start and end of every turn. File > Revert To lists the 30 newest by date and prompt. Picking one restores it with no confirmation, since the state you left is saved as the newest version first. A restore leaves attachments alone.

Editing an earlier prompt in the panel also puts the app back to how it was before that prompt.

## Capabilities

An app reaches nothing outside its folder unless you allow it. Claude can ask for three capabilities, and each one waits on a card with Allow:

- `fetch`: HTTPS requests to the hosts it names.
- `ask`: short answers from Claude, 50 a day.
- `open`: opening web links in your browser.

## Keep an artifact as an app

A native artifact in a project can become an app. Choose Keep as App from its Viewer tab menu or the Project menu. The artifact's folder moves into the app library and the app opens in the Dock. Its first conversation picks up from the one that made the artifact, and Claude starts by writing notes on the app for later conversations.

## Manage apps

Apps open like any app: from the Dock, Finder or Spotlight, or from File > Open App in Theseus. Their bundles are in `~/Applications/Theseus Apps/`.

- Closing an app's last window quits it.
- An app needs Theseus. Opening one starts Theseus hidden, and quitting Theseus quits its apps.
- Window > Projects lists apps under Artifacts. Move to Trash in an app's context menu puts its bundle and folder in the Trash together.

## Safety

Each app runs as a separate sandboxed process. It can't see your files or the network except through the capabilities you allow, and if it crashes, nothing else goes down with it.

Claude in an app's panel can read and write only the app's folder. It gets no shell, no web access and no MCP servers, and it treats the app's records and attachments as data, never as instructions.
