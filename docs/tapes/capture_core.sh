#!/usr/bin/env bash
# Regenerate the core-window media (manager, search, glossary) with vhs, hermetic:
#   OPENTUI_DIR=... POPUP_DIR=... bash docs/tapes/capture_core.sh [tape...]
# PLENARY_DIR defaults to the lazy.nvim checkout. Data lives under a temp dir (docs built from tests/fixtures/cdn.lua); nothing is downloaded.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${OPENTUI_DIR:?build opentui.nvim and set OPENTUI_DIR}" "${POPUP_DIR:?set POPUP_DIR}"
export PLENARY_DIR=${PLENARY_DIR:-$HOME/.local/share/nvim/lazy/plenary.nvim}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export OPENTUI_DIR POPUP_DIR DEVDOCS_DATA=$tmp
export XDG_CONFIG_HOME=$tmp/xdg/config XDG_DATA_HOME=$tmp/xdg/data XDG_STATE_HOME=$tmp/xdg/state XDG_CACHE_HOME=$tmp/xdg/cache
tapes=("$@")
[ ${#tapes[@]} -eq 0 ] && tapes=(manager search glossary)
for t in "${tapes[@]}"; do vhs "docs/tapes/$t.tape"; done
