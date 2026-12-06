#!/usr/bin/env bash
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

echo "== manager: list, install, mark"
smoke_type ' dl'
chk wait_screen 'Alpha'
chk smoke_expect 'Beta'
chk smoke_expect 'i install'
chk smoke_reject 'E[0-9]+:'
smoke_type 'i'
chk wait_screen 'installed'
test -f "$data/docs/alpha/meta.json" || { echo "  FAIL alpha was not installed into $data"; fail=1; }
smoke_keys Space
chk smoke_expect '●'
contrast "DevDocs"
smoke_keys Space

echo "== manager: a second Neovim holds the install lock of beta"
(cd "$root" && exec nvim --headless -u NONE -i NONE -l tests/integration/lock_holder.lua "$data" "beta~2" "$subs/plenary.nvim") &
holder=$!
for _ in $(seq 40); do [ -e "$data/holder-ready" ] && break; sleep 0.25; done
smoke_keys j
smoke_type 'i'
chk wait_screen 'already installing'
test -d "$data/docs/beta~2" && { echo "  FAIL beta was installed although another Neovim holds its lock"; fail=1; }
kill "$holder" 2>/dev/null
smoke_keys q
chk smoke_reject 'DevDocs'

echo "== search: query, results, preview, open"
smoke_type ' df'
chk wait_screen 'DevDocs search|Find'
smoke_type 'parse'
smoke_keys Enter
chk wait_screen 'parse\(s\)'
chk wait_screen 'Splits'
chk smoke_expect '⏎ open'
contrast "DevDocs search"
smoke_keys Enter
chk wait_screen 'Text helpers|parse\(s\)'
# the page opens in the viewer app on the core: the index left, the page right, its own keys
chk smoke_expect '\] next'
chk smoke_expect 'o browser'
chk smoke_reject 'E[0-9]+:'
smoke_keys q
echo "== search: nothing found"
smoke_type ' df'
chk wait_screen 'Find'
smoke_type 'zzqq'
smoke_keys Enter
chk wait_screen 'No results'
smoke_keys q

echo "== index"
smoke_type ':DevDocs open alpha'
smoke_keys Enter
chk wait_screen 'DevDocs: Alpha'
chk smoke_expect 'greet\(name\)'
smoke_keys q

smoke_stop
exit "$fail"
