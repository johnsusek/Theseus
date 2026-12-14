#!/bin/zsh
# Builds Debug against the ClaudeEngine checkout beside this one and replaces /Applications/Theseus.app without quitting or relaunching a running copy.
set -euo pipefail

root="${0:A:h:h}"
derived="$root/build/DerivedData"
app="$derived/Build/Products/Debug/Theseus.app"
installed="/Applications/Theseus.app"
widget="Contents/PlugIns/TheseusWidgets.appex"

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
# Keep Xcode's cached bundle and remove its widget registration if Xcode added one.
/usr/bin/pluginkit -a "$installed/$widget"
registered_widgets="$(/usr/bin/pluginkit -mADvv -i net.johnsolo.Theseus.widgets)"

if grep -Fq "Path = $app/$widget" <<<"$registered_widgets"; then
  /usr/bin/pluginkit -r "$app/$widget"
fi

echo "installed $installed"
