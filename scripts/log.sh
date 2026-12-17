#!/bin/zsh
# Streams Theseus's unified log messages, debug level included. Pass a category (app, workspace, triggers) to see only that one.
set -euo pipefail

predicate='subsystem == "net.johnsolo.Theseus"'

if [[ -n "${1:-}" ]]; then
  predicate+=" AND category == \"$1\""
fi

exec /usr/bin/log stream --level debug --style compact --predicate "$predicate"
