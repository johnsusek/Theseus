#!/bin/zsh
# Rebuilds the page scripts the Viewer injects into its pages from the SafariPilot checkout and copies them into TheseusApp/Browser.
set -euo pipefail

root="${0:A:h:h}"
pilot="${SAFARIPILOT:-$HOME/Code/SafariPilot}"
browser="$root/Packages/TheseusKit/Sources/TheseusApp/Browser"

(cd "$pilot/web" && npm run build)
cp "$pilot/build/webview/content.js" "$browser/page-content.js"
cp "$pilot/extension/main.js" "$browser/page-main.js"
echo "copied page scripts from $pilot at $(git -C "$pilot" rev-parse --short HEAD)"
