# ``ClaudeWorkspace/Transcript``

## Topics

### Creating a Transcript

- ``init()``
- ``init(contentsOf:leavesLastTurnOpen:keepsAgentsActive:)``

### Folding Messages

- ``apply(_:)``
- ``endTurn()``
- ``interruptTurn()``
- ``stopActiveTasks()``

### Threads and Turns

- ``messages``
- ``turns``
- ``toolCalls``
- ``toolCall(_:)``
- ``tasks``
- ``task(_:)``
- ``agentTranscript(_:)``
- ``lastReply(where:)``

### Prompt Versions and Forks

- ``versions(of:)``
- ``earlierVersionTurn``
- ``ending(beforeTurn:)``
- ``forkPoints(of:)``

### Notices

- ``noticeTypes``
- ``modelFallbackTypes``
