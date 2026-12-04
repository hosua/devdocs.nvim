#!/usr/bin/env bash
# Tester script (independent of devdocs.sh): marks/remove/cancel, search keys, glossary, fallback.
# The real config in tmux, devdocs pointed at the fixture CDN and an isolated data dir: install a
# doc from the manager, search it, open the entry, and measure the contrast of the windows in three
# themes. Never touches ~/.local/share/nvim/devdocs (LIVE_ISOLATE) and never uses the network.
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
core=$(realpath "${OPENTUI_DIR:-$HOME/dev/hosua/nvim/submodules/opentui.nvim}")
subs=${LIVE_SUBMODULES:-$HOME/dev/hosua/nvim/submodules}
s=${NVIM_CONFIG_REPO:-$HOME/.config/nvim}/scripts
if [ ! -x "$core/bin/opentui-nvim" ]; then
  echo "skipping: the opentui-nvim binary was not found (build opentui.nvim, or set OPENTUI_DIR)"
  exit 0
fi
# shellcheck disable=SC2034
LIVE_ISOLATE="devdocs base46"
# shellcheck source=/dev/null
source "$s/live_lib.sh"
live_setup
trap live_teardown EXIT
# base46 writes its compiled theme cache: a copy, not the real one
rm -f "$LIVE_TMP/data/nvim/base46"
cp -r "$LIVE_REAL_DATA/base46" "$LIVE_TMP/data/nvim/base46"
fail=0
chk() { "$@" || fail=1; }
nvim --headless -u NONE -l "$root/tests/fixtures/cdn.lua" "$LIVE_TMP/cdn" || exit 1
export LIVE_SUBMODULE_OVERRIDES="devdocs.nvim=$root opentui.nvim=$core popup.nvim=${POPUP_DIR:-$subs/popup.nvim}"
live_config_from_repo
live_nvim 150 40
smoke_keys ":call writefile([v:servername], '$LIVE_TMP/rpc')" Enter
rx() { nvim --server "$(cat "$LIVE_TMP/rpc")" --remote-expr "$1"; }
data=$(rx "stdpath('data')")/devdocs
case "$data" in "$LIVE_TMP"/*) ;; *) echo "FAIL data dir $data is not isolated"; exit 1 ;; esac
rx "luaeval('(function() require(\"devdocs.config\").resolve({ data_dir = \"$data\", notify = false, install_as_needed = false, import = { import_only = true }, list = { release_dates = false }, install = { manifest_url = \"file://$LIVE_TMP/cdn/docs.json\", tarball_url = \"file://$LIVE_TMP/cdn/{slug}.tar.gz\", doc_url = \"file://$LIVE_TMP/cdn/{slug}/{file}\", max_jobs = 1 } }) return 1 end)()')" >/dev/null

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


reg() { rx "$1"; }
echo "== manager: install both, d on ONE mark removes exactly that doc"
smoke_type ' dl'
chk wait_screen 'Alpha'
smoke_type 'i'; chk wait_screen 'installed'
smoke_keys j
smoke_type 'i'; sleep 2
test -f "$data/docs/alpha/meta.json" -a -f "$data/docs/beta~2/meta.json" || { echo "  FAIL both not installed"; fail=1; }
smoke_keys k
smoke_keys Space
smoke_type 'd'
chk wait_screen 'Alpha'
smoke_screen | sed 's/^/    c|/'
chk smoke_expect '[Rr]emove'
smoke_type 'n'
sleep 1
test -f "$data/docs/alpha/meta.json" || { echo "  FAIL n removed alpha"; fail=1; }
smoke_type 'd'; sleep 1
smoke_keys Escape; sleep 1
test -f "$data/docs/alpha/meta.json" || { echo "  FAIL Esc removed alpha"; fail=1; }
smoke_type 'd'; sleep 1
smoke_type 'y'
sleep 2
test -d "$data/docs/alpha" && { echo "  FAIL alpha still on disk after y"; fail=1; }
test -f "$data/docs/beta~2/meta.json" || { echo "  FAIL beta was removed though unmarked"; fail=1; }
chk smoke_reject 'E[0-9]+:'
echo "== manager: r re-detect, a with nothing suggested, U"
smoke_type 'r'; sleep 1; chk smoke_reject 'E[0-9]+:'
smoke_type 'a'; sleep 1; chk smoke_reject 'E[0-9]+:'
smoke_type 'U'; sleep 1; chk smoke_reject 'E[0-9]+:'
smoke_keys q

echo "== search: entries vs full text, y yank, s split, T tab"
smoke_type ':DevDocs install alpha'; smoke_keys Enter; sleep 3
smoke_type ' df'
chk wait_screen 'Find|search'
smoke_type 'greet'
smoke_keys Enter
chk wait_screen 'greet'
smoke_type 'y'; sleep 1
chk smoke_reject 'E[0-9]+:'
y=$(rx "getreg('+').getreg('\"')" 2>/dev/null); echo "  yank reg: $y"
smoke_screen | sed 's/^/    pre-t|/'
smoke_type 't'; sleep 2
chk smoke_reject 'E[0-9]+:'
smoke_screen | sed 's/^/    t|/'
smoke_type 't'; sleep 1
smoke_type 's'; sleep 2
w=$(rx "winnr('$')"); echo "  windows after s: $w"
[ "$w" -ge 2 ] || { echo "  FAIL s did not split"; fail=1; }
chk smoke_reject 'E[0-9]+:'
smoke_keys Escape
smoke_type ':only'; smoke_keys Enter
smoke_type ' df'; chk wait_screen 'Find|search'
smoke_type 'greet'; smoke_keys Enter; chk wait_screen 'greet'
smoke_type 'T'; sleep 2
tabs=$(rx "tabpagenr('$')"); echo "  tabs after T: $tabs"
[ "$tabs" -ge 2 ] || { echo "  FAIL T did not open a tab"; fail=1; }
chk smoke_reject 'E[0-9]+:'

echo "== glossary"
smoke_type ':DevDocs open alpha'; smoke_keys Enter
chk wait_screen 'Alpha'
smoke_keys j; smoke_keys Enter; sleep 1
smoke_keys h; smoke_keys l; sleep 1
chk smoke_reject 'E[0-9]+:'
smoke_keys q
smoke_stop
echo "fail=$fail"
exit "$fail"
