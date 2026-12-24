# ``ClaudeWorkspace/LiveSession``

## Topics

### Process

- ``engine``
- ``session``
- ``state``
- ``exit``
- ``isRunning``
- ``isClosing``
- ``idleSince``
- ``close(timeout:)``

### Sending

- ``send(_:uuid:initiator:)-(String,_,_)``
- ``send(_:uuid:initiator:)-([InputBlock],_,_)``
- ``cancelQueued(_:)``
- ``interrupt()``

### Settings

- ``applied``
- ``modelInfo``
- ``setModel(_:)``
- ``setEffort(_:)``
- ``setPermissionMode(_:)``
- ``setFastMode(_:)``

### Permissions

- ``pendingPermissions``
- ``respond(to:with:)``
- ``ask(_:)``

### Reading State

- ``initializeInfo``
- ``streaming``
- ``streamingSnapshot``
- ``taskList``
- ``activity``
- ``promptSuggestion``
- ``contextUsage``
- ``readPlanUsage()``
- ``commands``
- ``issues``
- ``mods``
