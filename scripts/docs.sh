#!/bin/zsh
# Builds one DocC archive for TheseusKit's library targets (or the targets named as arguments), failing on any warning, and opens it in Xcode.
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
swift package --allow-writing-to-directory "$out" generate-documentation $flags --enable-experimental-combined-documentation --warnings-as-errors --output-path "$out/TheseusKit.doccarchive"
open "$out/TheseusKit.doccarchive"
