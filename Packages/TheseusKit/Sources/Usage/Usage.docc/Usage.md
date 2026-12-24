# ``Usage``

The account's plan usage and credits, their history on disk and the widgets' curves drawn from it.

## Overview

The app and the agent both link Usage. A live session reports the plan limits, and Usage records each change to a history file that outlives a window's reset. The widgets' curves and forecasts come from that history.

- ``AccountUsage`` holds the latest plan usage and credit balance and records them to the history.
- ``UsageHistory`` appends and reads the history, one JSON line per change.
- ``PrepaidCredits`` reads the purchased credit balance, which the CLI leaves out.
- ``LargeContextScanner`` finds recent conversations whose context went above 200k tokens.

## Topics

### Plan Usage

- ``AccountUsage``
- ``UsageHistory``
- ``PrepaidCredits``

### Large Contexts

- ``LargeContextScanner``
