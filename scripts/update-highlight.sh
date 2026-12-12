#!/bin/zsh
# Rebuilds Packages/ClaudeWorkspace/Sources/TheseusRenderer/Highlight from highlight.js's npm release: every grammar in one script, plus the themes the transcript and the markdown preview use.
set -euo pipefail

root="${0:A:h:h}"
version="${1:-$(curl -fsS https://registry.npmjs.org/@highlightjs/cdn-assets/latest | python3 -c 'import json, sys; print(json.load(sys.stdin)["version"])')}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

curl -fsSL "https://registry.npmjs.org/@highlightjs/cdn-assets/-/cdn-assets-$version.tgz" | tar xz -C "$work"
out="$root/Packages/ClaudeWorkspace/Sources/TheseusRenderer/Highlight"
mkdir -p "$out"
cat "$work/package/highlight.min.js" "$work/package/languages/"*.min.js >"$out/highlight.min.js"

for theme in github github-dark atom-one-light atom-one-dark; do
  cp "$work/package/styles/$theme.min.css" "$out/$theme.css"
done

echo "copied highlight.js $version"
