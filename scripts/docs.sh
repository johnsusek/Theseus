#!/bin/zsh
# Builds one static DocC site for TheseusKit's library targets (or the targets named as arguments) in build/docs, failing on any warning; the "docs" server in .claude/launch.json serves it.
set -euo pipefail

root="${0:A:h:h}"
targets=("$@")
(( $#targets )) || targets=(TheseusStorage ClaudeWorkspace TheseusCore TheseusRenderer Triggers StatsSnapshot Usage WidgetViews TheseusAppletKit)
out="$root/build/docs"
flags=()

for target in $targets; do
  flags+=(--target "$target")
done

rm -rf "$out"
mkdir -p "$out"
cd "$root/Packages/TheseusKit"
swift package --allow-writing-to-directory "$out" generate-documentation $flags --enable-experimental-combined-documentation --warnings-as-errors --transform-for-static-hosting --output-path "$out/TheseusKit.doccarchive"
