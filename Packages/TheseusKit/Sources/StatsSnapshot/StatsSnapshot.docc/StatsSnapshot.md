# ``StatsSnapshot``

What the desktop widgets draw.

## Overview

The agent builds a ``StatsSnapshot`` from the usage history and writes it to the app group container, and the widget extension reads it. The module needs only Foundation and TheseusStorage, so the widget extension links nothing else.

- ``BurnCurve`` holds a limit's recent windows, the current window's forecast and the range earlier weeks give.
- ``CreditsBurn`` holds the credits left once a limit fills, with their forecast to the reset.
- ``LargeContext`` names a recent conversation whose context went above 200k tokens.

## Topics

### Snapshot

- ``StatsSnapshot``

### Limits

- ``LimitID``
- ``BurnCurve``
- ``CreditsBurn``

### Conversations

- ``LargeContext``
