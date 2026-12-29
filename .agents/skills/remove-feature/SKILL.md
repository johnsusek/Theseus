---
name: remove-feature
description: Remove a feature from Theseus completely - its code, strings, menu items, tests, docs, TheseusLab demo and memories - and check that nothing it used is left behind. Use when John asks to remove, drop, get rid of or roll back a feature, window, pane, panel, sidebar list, menu, setting or mode, or to replace one with another. Not for removing a single label, list entry, file or conversation.
---

# Remove a feature

Other sessions edit this checkout at the same time. Remove only what belongs to this feature.

## 1. Find the edges

- Find the commits that added and changed the feature with `git log -S<TypeName>`, and read its memory. If the feature is recent and nothing was built on it, undo its commit in the working tree with `git show -R <commit> | git apply`, never `git revert`, which commits or stages. Otherwise remove it by hand.
- Sort what it touches into what only it uses, which goes, and what other features share, which stays.
- Look for features that make no sense without it, such as a bookmark type whose only destination is the removed panel. If there is one, or if the removal would delete files the user made, ask John once, before editing. Otherwise go ahead.

## 2. Record what is already unused

`.agents/skills/remove-feature/leftovers.py save <scratchpad>/before.json`

It takes under a minute and reads the index of the last build, so run it before the first edit. In a worktree there is usually no index: skip this step and step 4's script, and search by hand.

## 3. Remove it

Delete files with plain `rm`, never `git rm`, so nothing is staged while other sessions commit.

- Views, controllers, models, and the package targets or dependencies only it used
- Menu items, shortcuts, toolbar items, context menu items, settings, bookmarks and links that open it. When it had a numbered shortcut, close the gap the way the remaining items are numbered.
- Host tools, applet capabilities and agent messages, on both the app and the agent or runner side
- Its keys in every `.xcstrings`, not only TheseusApp's
- Saved state it read or wrote. Add no migration and no code that cleans up old data.
- Its tests and fixtures. Keep tests of shared code, rewritten if they went through the feature.
- `README.md`, `docs/` with its screenshots, `Packages/TheseusKit/ARCHITECTURE.md`, the `.docc` catalogs, `dashboard/data/features.json`, and the bundled skills in `Sources/ClaudeWorkspace/Plugin`. Leave `docs/releases` alone, since it is history. Show John any long public text you rewrite.
- Its demo in `~/Code/TheseusLab`: the `seed/lab` module, seeded sessions, and mentions in `seed.py`. That is its own repo with its own commit, and it may hold John's uncommitted work.

Leave no stub, hidden flag or "removed" comment.

## 4. Check for leftovers

1. Search the repo and TheseusLab for each type name and for the name shown in the UI, including any name it had before. Doc comments on shared code often still mention a removed feature.
2. Build without installing: `xcodegen generate --quiet`, then `xcodebuild -workspace build/Dev.xcworkspace -scheme Theseus -configuration Debug -destination 'platform=macOS' -derivedDataPath build/DerivedData -allowProvisioningUpdates build`.
3. Run `.agents/skills/remove-feature/leftovers.py compare <scratchpad>/before.json`. It lists strings and declarations that became unused, including code only tests still call.
4. Check each item before deleting it: another session may have just added it, Periphery can miss uses through selectors and Codable, and a few "assignOnlyProperty" results come and go between runs. Repeat from 2 until only explained items are left.

## 5. Update memory and notes

- Rewrite the feature's memory to say it was removed, on what date, what replaced it, and the reason if John gave one, with "don't re-propose" if John rejected the idea. Update its line in `MEMORY.md` and other memories that describe the feature as present.
- Name any plan or sketch in the notes folder that covers only this feature, and leave deleting it to John.

## 6. Finish

Follow the `finish` skill, as a change of consequence. In its on-screen check, look at the places the feature used to appear: no empty menu, doubled separator, gap or dead shortcut, and saved window state that pointed at the feature opens to something sensible.

In the closing message, say what stayed because something else uses it.
