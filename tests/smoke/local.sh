#!/usr/bin/env bash
# A local doc folder in a real nvim (no opentui.nvim on the path, so the original viewer): the doc
# shows up in the list, its page opens from the folder, a relative link is followed. Offline, an
# empty data dir.
set -euo pipefail
cd "$(dirname "$0")/.."/..
source tests/smoke/lib.sh
work=$(mktemp -d)
smoke_start 120 40 env DEVDOCS_LOCAL="$PWD/tests/fixtures/localdocs/api" DEVDOCS_DATA="$work/data" XDG_DATA_HOME="$work/xdg" nvim --clean -u tests/smoke/init.lua
smoke_keys ':DevDocs open opentui~local ui.notice' Enter
sleep 0.8
smoke_expect 'ui.notice\(lines, opts\)'
smoke_expect 'opentui local'
smoke_reject 'E[0-9]+:'
smoke_keys 'q'
smoke_keys ':DevDocs install opentui~local' Enter
sleep 0.5
smoke_expect 'local source'                  # nothing to install: it says why
smoke_reject 'E[0-9]+:'
smoke_keys ':DevDocs open opentui~local levels' Enter
sleep 0.8
smoke_expect 'A level gives a message'
smoke_stop
rm -rf "$work"
echo "  ok    local doc"
