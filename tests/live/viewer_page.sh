#!/usr/bin/env bash
# The viewer app on a page of devdocs.io, in the real config in tmux. The docs are a copy of an
# installed one (no network), in an isolated data dir. Checks the size of the window, the reader's
# cursor and links, x (examples), H, ] and the index.
#   LIVE_DOC=lua~5.1 LIVE_ENTRY=string.gsub LIVE_LINKED=string.dump bash tests/live/viewer_page.sh
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
core=$(realpath "${OPENTUI_DIR:-$root/../opentui.nvim}")
subs=${LIVE_SUBMODULES:-$(dirname "$root")}
doc=${LIVE_DOC:-lua~5.1}
s=${NVIM_CONFIG_REPO:-$HOME/.config/nvim}/scripts
installed=${XDG_DATA_HOME:-$HOME/.local/share}/nvim/devdocs
if [ ! -x "$core/bin/opentui-nvim" ] || [ ! -d "$installed/docs/$doc" ]; then
  echo "skipping: needs a built opentui.nvim (OPENTUI_DIR) and $doc installed"
  exit 0
fi
# shellcheck disable=SC2034
LIVE_ISOLATE="devdocs"
# shellcheck source=/dev/null
source "$s/live_lib.sh"
live_setup
trap live_teardown EXIT
mkdir -p "$LIVE_TMP/data/nvim/devdocs"
cp -r "$installed/." "$LIVE_TMP/data/nvim/devdocs/"
fail=0
chk() { "$@" || fail=1; }
export LIVE_SUBMODULES=$subs
export LIVE_SUBMODULE_OVERRIDES="devdocs.nvim=$root opentui.nvim=$core popup.nvim=${POPUP_DIR:-$subs/popup.nvim}"
live_config_from_repo
live_nvim 160 44

wait_screen() { # pattern [tries]: poll the pane
  local i
  for ((i = 0; i < ${2:-40}; i++)); do
    smoke_screen | grep -qE -- "$1" && return 0
    sleep 0.25
  done
  echo "  FAIL timed out waiting for /$1/:"
  smoke_screen | sed 's/^/        |/'
  return 1
}

echo "== the entry opens over the whole editor, links as their text"
smoke_type ":DevDocs open $doc ${LIVE_ENTRY:-string.gsub}"; smoke_keys Enter
chk wait_screen 'x examples'
smoke_screen | sed 's/^/    |/'
chk smoke_expect '^ ╭─.*─╮ *$'   # one cell from the edge
chk smoke_reject 'devdocs://[^ ]*\)'
chk smoke_reject 'E[0-9]+:'
echo "== x: only the examples, x again: the page"
smoke_type 'x'
chk wait_screen 'x page'
smoke_screen | sed 's/^/    x|/' | head -24
smoke_type 'x'
chk wait_screen 'x examples'
echo "== ] the next entry, H back"
before=$(smoke_screen | grep -m1 '╭─')
smoke_type ']'; sleep 1
[ "$(smoke_screen | grep -m1 '╭─')" != "$before" ] || { echo "  FAIL ] stayed on the page"; fail=1; }
smoke_type 'H'; sleep 1
[ "$(smoke_screen | grep -m1 '╭─')" = "$before" ] || { echo "  FAIL H did not come back"; fail=1; }
echo "== Tab picks a link: the status row says where it goes, ⏎ follows it, H is back on it"
smoke_type 'q'; sleep 1
smoke_type ":DevDocs open $doc ${LIVE_LINKED:-string.dump}"; smoke_keys Enter
chk wait_screen 'x examples'
smoke_keys Tab
chk wait_screen '→ '
smoke_screen | tail -5 | sed 's/^/    t|/'
before=$(smoke_screen | grep -m1 '╭─')
smoke_keys Enter; sleep 1
[ "$(smoke_screen | grep -m1 '╭─')" != "$before" ] || { echo "  FAIL ⏎ did not follow the link"; fail=1; }
smoke_type 'H'
chk wait_screen '→ '
echo "== q closes"
smoke_type 'q'; sleep 1
chk smoke_reject 'x examples'
[ "$fail" -eq 0 ] && echo "PASS" || echo "FAIL"
exit "$fail"
