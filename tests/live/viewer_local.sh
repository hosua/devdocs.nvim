#!/usr/bin/env bash
# The viewer app on a local doc folder, in the real config in tmux: no network, no install, an
# isolated data dir. Opens a page of the fixture doc `opentui~local`, drives the keys of the viewer
# (o, Tab, ⏎, H, ], I, y, e) and measures the contrast of the window in three themes.
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
core=$(realpath "${OPENTUI_DIR:-$HOME/dev/hosua/nvim/submodules/opentui.nvim}")
subs=${LIVE_SUBMODULES:-$HOME/dev/hosua/nvim/submodules}
s=${NVIM_CONFIG_REPO:-$HOME/.config/nvim}/scripts
if [ ! -x "$core/bin/opentui-nvim" ]; then
  echo "skipping: the opentui-nvim binary was not found (build opentui.nvim, or set OPENTUI_DIR)"
  exit 0
fi
if ! grep -q "app_mdreader" "$core/lua/opentui/features.lua" 2>/dev/null; then
  echo "skipping: this opentui.nvim has no app_mdreader (the viewer app needs it)"
  exit 0
fi
# shellcheck disable=SC2034
LIVE_ISOLATE="devdocs base46"
# shellcheck source=/dev/null
source "$s/live_lib.sh"
live_setup
trap live_teardown EXIT
rm -f "$LIVE_TMP/data/nvim/base46"
cp -r "$LIVE_REAL_DATA/base46" "$LIVE_TMP/data/nvim/base46"
fail=0
chk() { "$@" || fail=1; }
export LIVE_SUBMODULE_OVERRIDES="devdocs.nvim=$root opentui.nvim=$core popup.nvim=${POPUP_DIR:-$subs/popup.nvim}"
live_config_from_repo
live_nvim 160 44
smoke_keys ":call writefile([v:servername], '$LIVE_TMP/rpc')" Enter
rx() { timeout 10 nvim --server "$(cat "$LIVE_TMP/rpc")" --remote-expr "$1"; }
data=$(rx "stdpath('data')")/devdocs
case "$data" in "$LIVE_TMP"/*) ;; *) echo "FAIL data dir $data is not isolated"; exit 1 ;; esac
rx "luaeval('(function() require(\"devdocs.config\").resolve({ data_dir = \"$data\", notify = false, install_as_needed = false, import = { import_only = true }, list = { release_dates = false }, sources = { { name = \"opentui\", path = \"$root/tests/fixtures/localdocs/api\" } } }) require(\"devdocs.store\").invalidate() return 1 end)()')" >/dev/null

wait_screen() { # pattern [tries]: poll the pane (no fixed sleeps)
  local i
  for ((i = 0; i < ${2:-40}; i++)); do
    smoke_screen | grep -qE -- "$1" && return 0
    sleep 0.25
  done
  echo "  FAIL timed out waiting for /$1/:"
  smoke_screen | sed 's/^/        |/'
  return 1
}
contrast() { # title: the float whose title has it, in three themes
  local theme bg rgb
  for theme in catppuccin ashes one_light; do
    rx "luaeval('(function() require(\"nvconfig\").base46.theme=\"$theme\"; require(\"base46\").load_all_highlights(); return 1 end)()')" >/dev/null
    sleep 1
    bg=$(rx "luaeval('require(\"opentui.theme\").resolve().tokens.bg')")
    rgb=$(printf '%d,%d,%d' "0x${bg:1:2}" "0x${bg:3:2}" "0x${bg:5:2}")
    echo "  $1 / $theme"
    tmux -L "$SMOKE_SOCK" capture-pane -p -e | python3 -I "$root/tests/live/screen_contrast.py" "$core" "$rgb" "$1" || fail=1
  done
}

echo "== the local doc is in the manager and opens in the app"
smoke_type ' dl'
chk wait_screen 'opentui'
chk smoke_expect 'local'
smoke_keys q
smoke_type ':DevDocs open opentui~local ui.notice'; smoke_keys Enter
chk wait_screen 'shows a message to read'
chk smoke_expect 'function'          # the index, left
chk smoke_expect 'o output'          # the pair does not fit: the legend offers it
chk smoke_expect '\] next'
chk smoke_reject 'E[0-9]+:'
chk smoke_reject 'Saved 3 files\.  "'   # the output is hidden (the example's own text has no padding)
echo "== o: the output stacked, o again hides it"
smoke_type 'o'; sleep 1
chk smoke_expect 'hide output'
smoke_type 'G'; sleep 1
smoke_screen | sed 's/^/    o|/'
smoke_type 'gg'; smoke_type 'o'; sleep 1
chk smoke_expect 'o output'
echo "== Tab ⏎ follows a link, H comes back"
smoke_keys Tab; sleep 1
chk smoke_expect '→  levels.md'
smoke_keys Enter; sleep 1
chk smoke_expect 'A level gives a message'
chk smoke_expect 'H back'
smoke_type 'H'; sleep 1
chk smoke_expect 'L forward'           # the page is back, where it was scrolled to
echo "== ] next entry, I index, ⏎ opens an entry"
smoke_type ']'; sleep 1
chk smoke_reject 'E[0-9]+:'
smoke_type 'I'; sleep 1
chk smoke_expect 'page'              # the index's legend: q page
smoke_type '/'; smoke_type 'keys'; smoke_keys Enter; sleep 1
smoke_keys Enter; sleep 1
chk smoke_expect 'extra keys a window takes'   # the entry opened and the page has the keyboard again
chk smoke_reject 'E[0-9]+:'
echo "== contrast in three themes"
contrast "opentui local"
echo "== y yanks a code block, e opens the page as a buffer in a split"
smoke_type 'gg'; smoke_type 'y'
chk wait_screen 'Yank which|yanked'
smoke_screen | tail -8 | sed 's/^/    y|/'
smoke_type '1'; smoke_keys Enter; sleep 1   # several blocks: vim.ui.select asks (a number in the plain cmdline menu)
chk wait_screen 'yanked 10 lines'
smoke_keys Enter; sleep 1   # the message and the menu share a hit-enter prompt
reg=$(rx "getreg('\"')" 2>/dev/null); echo "  yank reg: $reg"
case "$reg" in *opentui*|*Saved*|*dismiss*) ;; *) echo "  FAIL nothing was yanked"; fail=1 ;; esac
smoke_type 'e'; sleep 2
w=$(rx "winnr('$')"); echo "  windows after e: $w"
[ "$w" -ge 2 ] || { echo "  FAIL e did not open a split"; fail=1; }
chk smoke_reject 'E[0-9]+:'
echo "== a pair that fits side by side is drawn like the code block next to it (same colours)"
smoke_keys Escape; smoke_type ':bwipeout!'; smoke_keys Enter; sleep 1
smoke_type ':DevDocs open opentui~local levels'; smoke_keys Enter
chk wait_screen 'A level gives a message'
smoke_type 'G'
chk wait_screen 'warn = "!"'
colours=0
for _ in 1 2 3 4 5 6 7 8; do # a highlight, where the core has one, arrives a moment after the text
  tmux -L "$SMOKE_SOCK" capture-pane -p -e | python3 -I "$root/tests/live/screen_colours.py" "$core" 'require("opentui").setup' 'local ui = require("opentui.ui")' && colours=1 && break
  sleep 0.5
done
[ "$colours" = 1 ] || { echo "  FAIL the side-by-side example is not drawn like a code block"; fail=1; }
smoke_stop
echo "fail=$fail"
exit "$fail"
