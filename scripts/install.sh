#!/bin/zsh
# Builds Debug against the ClaudeEngine checkout beside this one and replaces /Applications/Theseus.app without quitting or relaunching a running copy.
set -euo pipefail

root="${0:A:h:h}"
derived="$root/build/DerivedData"
app="$derived/Build/Products/Debug/Theseus.app"
installed="/Applications/Theseus.app"
widget="Contents/PlugIns/TheseusWidgets.appex"
runners=(1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16)

cd "$root"
xcodegen generate --quiet
mkdir -p "$derived" build/Dev.xcworkspace
# Local packages in the workspace take the place of the GitHub ones, so engine, FolderKit, TabKit and markdown engine edits build without a push.
cat >build/Dev.xcworkspace/contents.xcworkspacedata <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<Workspace version="1.0">
  <FileRef location="group:../Theseus.xcodeproj"></FileRef>
  <FileRef location="group:../../ClaudeEngine"></FileRef>
  <FileRef location="group:../../FolderKit"></FileRef>
  <FileRef location="group:../../TabKit"></FileRef>
  <FileRef location="group:../../../Repos/swift-markdown-engine"></FileRef>
</Workspace>
XML
# A failed build can leave a partial bundle behind, so gate on xcodebuild's status rather than the bundle existing.
if ! xcodebuild -workspace build/Dev.xcworkspace -scheme Theseus -configuration Debug -destination 'platform=macOS' -derivedDataPath "$derived" -allowProvisioningUpdates build >"$derived/build.log" 2>&1; then
  grep -E " error:" "$derived/build.log" >&2 || true
  echo "build failed, see $derived/build.log" >&2
  exit 1
fi

rm -rf "$installed"
ditto "$app" "$installed"

# Every build, worktree and scratchpad copy registers itself, and the widget gallery, Dock icons and ExtensionKit pick from them at random, so only the installed copy stays registered.
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$lsregister" -dump | sed -nE 's/^path: +(.*\/(Theseus|TheseusAgent)\.app) \(0x[0-9a-f]+\)$/\1/p' | sort -u | grep -vxF -e "$installed" -e "$installed/Contents/Library/LoginItems/TheseusAgent.app" | while read -r stale; do
  "$lsregister" -u "$stale" 2>/dev/null || true
done
for plugin in net.johnsolo.Theseus.widgets net.johnsolo.Theseus.runner ${runners/#/net.johnsolo.Theseus.runner.}; do
  /usr/bin/pluginkit -mADvv -i "$plugin" | sed -nE 's/^ *Path = (.*)$/\1/p' | grep -v "^$installed/" | while read -r stale; do
    /usr/bin/pluginkit -r "$stale" || true
  done || true
done
"$lsregister" -f "$installed"
/usr/bin/pluginkit -a "$installed/$widget"
for slot in $runners; do
  /usr/bin/pluginkit -a "$installed/Contents/Extensions/TheseusRunner$slot.appex"
done

# launchd keeps the trigger agent running from the old binary, so restart it onto the new one. Before Theseus first registers it there is nothing to restart.
agent="gui/$(id -u)/net.johnsolo.Theseus.agent"

if launchctl print "$agent" >/dev/null 2>&1; then
  launchctl kickstart -k "$agent"
else
  echo "trigger agent not registered yet, launch Theseus to register it"
fi

echo "installed $installed"
