# ``ClaudeWorkspace/Workspace``

## Topics

### Creating a Workspace

- ``init(recordsDirectory:projectsDirectory:sessionsDirectory:desktopSessionsDirectory:globalConfig:installation:summaryCache:customModels:scope:)``
- ``projectsDirectory``
- ``sessionsDirectory``
- ``desktopSessionsDirectory``
- ``scratchDirectory``
- ``installation``
- ``sessionStores``

### Scanning

- ``reload()``
- ``discoverTranscripts()``
- ``readOwners()``
- ``readDesktop(appIsRunning:)``
- ``projects``
- ``unreadable``
- ``session(_:)``
- ``project(at:)``
- ``addedFolders(for:)``
- ``label(ofTranscript:)``
- ``titles(in:)``

### Starting and Resuming

- ``start(in:parent:folderId:settings:customModel:configure:authorize:)``
- ``open(_:configure:authorize:)``
- ``fork(_:at:in:configure:authorize:)``
- ``forkLatest(transcript:in:settings:configure:authorize:)``
- ``transcriptFile(of:)``
- ``rewind(_:to:replacing:configure:authorize:)``
- ``showBranch(_:holding:)``
- ``close(_:)``
- ``closeIdleProcesses(isShown:)``
- ``shownIdleLifetime``
- ``hiddenIdleLifetime``
- ``LaunchAuthorization``

### Launch Options

- ``authorizeLaunch``
- ``hostServers``
- ``appendSystemPrompt``
- ``confinement``
- ``promptSuggestions``

### History

- ``loadHistory(_:)``
- ``releaseHistory(_:)``
- ``deferHistoryRelease(_:)``
- ``retainHistory(_:)``

### Records

- ``markRead(_:)``
- ``rename(_:to:)``
- ``changeSettings(of:_:)``
- ``setArchived(_:_:)``
- ``setPinned(_:_:)``
- ``setTranscriptLevel(_:of:)``
- ``setFolder(_:for:)``
- ``setParent(_:for:)``
- ``recordsURL``
- ``recordsError``

### Folders

- ``createFolder(in:named:)``
- ``renameFolder(_:in:to:)``
- ``deleteFolder(_:in:)``
- ``restoreFolder(_:at:in:)``
- ``foldersURL``
- ``foldersError``

### Projects

- ``remove(_:discard:)``

### Callbacks

- ``onFileWritten``
- ``onLeftoverStopped``
- ``onPlanUsage``
- ``launchesURL``
