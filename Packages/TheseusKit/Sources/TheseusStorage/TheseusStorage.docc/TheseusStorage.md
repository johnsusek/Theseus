# ``TheseusStorage``

Where Theseus keeps its files and how it reads and writes them.

## Overview

TheseusStorage needs only Foundation, so the app, the agent and every extension can link it.

- ``AppPaths`` names the Application Support and Caches folders each store puts its file in.
- ``StoreFile`` reads and writes one encoded value, keeping no state of its own.
- ``StoredValue`` holds a file's value in memory and refuses to save over a file that did not read.
- ``DebouncedValue`` does the same for a value that changes often, writing off the main actor after a delay.
- ``AppSettings`` reads and writes Theseus's preferences in UserDefaults.

## Topics

### Files

- ``AppPaths``
- ``StoreFile``
- ``StoredValue``
- ``DebouncedValue``

### Preferences

- ``AppSettings``
