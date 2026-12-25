# ``TheseusCore``

Theseus's logic that needs no UI framework, so it builds and tests without the app.

## Overview

TheseusCore holds what the app's windows show, worked out apart from AppKit and SwiftUI. Views read its models through Observation, and ``keepCurrent(_:coalescing:_:)`` pushes their changes into AppKit.

- Conversations and transcripts: sending prompts and their drafts and attachments, model picks and model servers, and the elements, cards and tool rows a transcript is built from.
- Sidebar and projects: how sessions list, sort, group and filter, the status each one shows, and what a project and its windows keep across launches.
- Viewer: the pages and files a conversation's Viewer keeps, its saved tabs and pins, which live pages it lets go of, and the drafts its file editor saves.
- Search: the Core Spotlight index of transcripts, artifacts and triggers, and the queries and result groups the search field shows.
- Claude's setup: instruction files, skills, plugins, MCP servers, hooks and permission rules read from the CLI's files, and the problems Doctor finds in them.
- Files: git status and ignore rules, file search, and FSEvents tree watching for a project's Files list.
- Applets and artifacts: applet builds, grants, data files and requests, Dock applets and applet links, local artifacts, and the dev servers from `launch.json`.

## Topics

### Conversations

- ``Conversation``
- ``SendSteps``
- ``SendFailure``
- ``PromptEdit``
- ``SentPrompt``
- ``SessionStores``

### Handoffs

- ``Handoff``
- ``HandoffTask``

### Favorite Prompts

- ``FavoritePrompt``
- ``FavoritePrompts``

### Prompt Drafts and Attachments

- ``Draft``
- ``DraftKey``
- ``Drafts``
- ``PromptAttachment``
- ``AttachedPaths``

### Model Picks and Shortcodes

- ``ConversationPickState``
- ``Shortcode``

### Model Servers

- ``ModelServer``
- ``ServerModel``
- ``ModelServerCatalog``
- ``ModelListFetch``
- ``KeychainError``

### Transcript Building

- ``TranscriptBuilder``
- ``TranscriptLens``
- ``TranscriptInput``
- ``TranscriptLevel``
- ``TranscriptRenderWindow``
- ``Activity``
- ``PendingRequest``

### Transcript Elements

- ``TranscriptElement``
- ``ToolRow``
- ``GroupRow``
- ``DetailBlock``
- ``BoxSlot``
- ``Thumbnail``
- ``CopySource``
- ``PromptVersions``
- ``TurnFooter``

### Transcript Cards

- ``PermissionPrompt``
- ``PlanStep``
- ``AnsweredQuestion``
- ``ReviewCard``
- ``ReviewFinding``
- ``PageCard``
- ``Widget``
- ``SentFile``
- ``SentFileShowing``

### Tool Calls and Text

- ``ToolPhrase``
- ``ToolFailure``
- ``HunkHeader``
- ``MarkdownFence``

### Bottom Panel

- ``PanelRows``

### Sidebar

- ``SidebarStyle``
- ``SidebarChoices``
- ``SidebarSettings``
- ``SidebarSection``
- ``SidebarLayout``
- ``SidebarStatus``
- ``ConversationFilter``
- ``MemoryOrder``
- ``MemoryGrouping``
- ``SkillGrouping``

### Session Status

- ``SessionState``
- ``SessionActivityState``
- ``RowStatus``
- ``SessionMark``
- ``SessionBadge``
- ``StatusMark``
- ``AttentionCounts``
- ``AttentionSummary``
- ``RequestKind``
- ``RowQuestion``

### Projects and Windows

- ``ProjectState``
- ``ProjectStates``
- ``ProjectEntry``
- ``WindowState``
- ``SavedWindows``
- ``NavigationHistory``
- ``PlaceHistory``

### Viewer Items

- ``ViewerItem``
- ``ViewerEntry``
- ``ViewerItems``
- ``ViewerItemHistory``
- ``ViewerTarget``
- ``ViewerServer``
- ``ViewerPin``
- ``ViewerHomeContent``
- ``ViewerHomeSettings``
- ``ModAddress``

### Viewer Tabs and Pages

- ``ViewerSession``
- ``ViewerStore``
- ``ViewerState``
- ``ViewerPage``
- ``ViewerPages``
- ``ViewerCooling``

### File Editing

- ``ViewerFileDraft``
- ``LineChange``

### Search Index

- ``SearchIndexer``
- ``SearchIndexDelegate``
- ``SearchProgress``
- ``SearchSource``
- ``SearchNamed``
- ``SearchKey``
- ``SearchStall``
- ``SearchIndexed``
- ``SearchChanges``
- ``SearchConversation``
- ``SearchItemText``
- ``SearchText``
- ``TurnText``

### Search Results

- ``SearchResults``
- ``SearchSpotlight``
- ``SearchTarget``
- ``SearchHit``
- ``SearchGroup``

### Claude's Setup

- ``ClaudeConfig``
- ``Skill``
- ``SkillCatalog``
- ``SkillSnapshot``
- ``BookmarkedCommand``
- ``SlashCompletion``
- ``MemoryIndexRemoval``

### Doctor

- ``DoctorChecks``
- ``DoctorFindings``
- ``DoctorProblem``
- ``ClaudeLookup``

### Files

- ``UncommittedFiles``
- ``FileChange``
- ``IgnoreRule``
- ``ItemIdentity``
- ``TreeFileChange``
- ``FilePaths``
- ``FilePlace``

### Applets

- ``AppletBuild``
- ``AppletBuilds``
- ``AppletBuildResult``
- ``AppletSources``
- ``AppletSDK``
- ``CompilerDiagnostic``
- ``AppletGrants``
- ``AppletCapability``
- ``AppletDecisions``
- ``AppletApproval``
- ``AppletConfinement``
- ``AppletVersions``
- ``AppletTint``
- ``MountAddress``
- ``Mount``

### Applet Data and Attachments

- ``AppletDataTools``
- ``DataScript``
- ``AppletConvert``
- ``AppletAttachments``
- ``AttachmentRunQueue``
- ``AppletLoadReport``

### Applet Requests and Fetches

- ``ContextRequest``
- ``TheseusRequest``
- ``TheseusResponse``
- ``TheseusAttachment``
- ``FetchRules``
- ``AppletFetcher``

### Dock Applets

- ``AppletBundle``
- ``AddToDock``
- ``ShownApplets``

### Applet Links

- ``AppletLink``
- ``AppletSource``
- ``AppletDownload``
- ``AppletImport``

### Local Artifacts

- ``LocalArtifact``
- ``LocalArtifacts``
- ``ArtifactRoutes``
- ``ArtifactReply``
- ``ArtifactDataLimits``
- ``ArtifactRegistry``
- ``ManifestCheck``
- ``ArtifactDiscovery``
- ``artifactChanges(in:)``
- ``artifacts(_:matching:)``

### Servers and Tasks

- ``PreviewServers``
- ``LaunchFiles``
- ``VSCodeTask``
- ``ServerActivity``
- ``ServerLog``
- ``ProcessMark``
- ``startLogged(_:arguments:in:log:environment:ended:)``
- ``stopProcessGroups(_:grace:)``
- ``durationText(_:)``
- ``uptimeText(since:now:)``

### Bookmarks and Pins

- ``ItemLink``
- ``BookmarkStore``
- ``pinnedFirst(_:pinned:key:)``
- ``bookmarkSections(_:front:)``

### Browser

- ``BrowserAddress``
- ``BrowserFileAccess``

### Widgets

- ``WidgetGuide``
