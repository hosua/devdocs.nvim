All media below is recorded with vhs on core opentui.nvim (origin/main f5bdbe4) against fixture docs only (`tests/fixtures/cdn.lua` plus four extra tiny docs from `docs/tapes/init_cdn.lua`), isolated XDG dirs, no network. Regenerate: `OPENTUI_DIR=... POPUP_DIR=... bash docs/tapes/capture_core.sh [manager|search|glossary]`; the viewer pair: `docs/tapes/local-source-viewer.tape` (header comment has the env). Every frame shows the key legend in the window's bottom border, no `<CR>` text and no error lines.

- `docs/media/local-source-viewer.png`: the viewer app on the local doc `opentui~local`: index tree left (`function` open, `ui.notice` selected), page right, legend in the bottom border; keys: `:DevDocs open opentui~local ui.notice`; README section "The viewer on opentui.nvim" (referenced).
- `docs/media/local-source-viewer.gif`: the same window in motion: `o` output under its example, `Tab` `⏎` follows a link, `H` back, `I` to the index, `q` `q` close; tape `local-source-viewer.tape`; README sections "The viewer on opentui.nvim" and "Local docs" (referenced).
- `docs/media/manager.png`: the manager (`:DevDocs list`) with six docs, none installed, legend in the border; keys: `:DevDocs list ⏎`; README section Manager.
- `docs/media/manager-install-all.png`: `A` opens the red "Install all docs" confirm ("Install 6 docs (18 kB)?", `y install all` / `n cancel`) over the manager; keys: `A`; README section Manager.
- `docs/media/manager-installed.png`: after `y` every row reads `installed` (green); keys: `A`, `y`; README section Manager.
- `docs/media/manager-filter.png`: `/` opens the filter row at the bottom (`/ta`, `3 of 6`) and the legend becomes `type filter  ↑/↓ move  ⏎ keep  esc cancel`; keys: `/` `ta`; README section Manager.
- `docs/media/manager-range.png`: `V` on a row then `jj` marks Delta, Epsilon, Gamma with `○`; legend adds `␣/V mark range` and `esc cancel range`; keys: `/` `ta` `esc`, `j` `V` `jj`; README section Manager.
- `docs/media/manager.gif`: the manager sequence above as one flow (open, `A` confirm, `y`, `/` filter, `V` range).
- `docs/media/search.png`: `:DevDocs search greet`: results grouped by doc (Beta 2, Delta 3, Epsilon, Gamma, Zeta, Alpha) with a preview pane, legend with `/ filter`, `f new query`, `t text search`, `p preview`; keys: `:DevDocs search greet ⏎`; README section Search.
- `docs/media/search-moved.png`: same window after `jj`: an entry is selected and the preview shows its page text; README section Search.
- `docs/media/search.gif`: the search flow (open, `jj`, close).
- `docs/media/viewer.png`: `:DevDocs open alpha`: the glossary and viewer in one window, entry list left, page preview right, legend `e examples`, `s search doc`, `o browser`; README section Viewer.
- `docs/media/glossary.png`: `I` shows the doc index grouped by type (`API (2)`), second entry selected and previewed; keys: `:DevDocs open alpha ⏎`, `I`, `j`; README section Glossary.
- `docs/media/glossary-filter.png`: `/pars` narrows the index to `parse(s)` (`1 of 2`), legend `type filter  ↑/↓ move  ⏎ keep  esc cancel`; README section Glossary.
- `docs/media/glossary.gif`: the glossary flow (open, `I`, `j`, `/` filter, `⏎`, close).

Older files from before the core windows are not referenced by the README and were not re-recorded (their `capture.sh` needs a real docset): `checkhealth.png`, `explain-popup.{png,gif}`, `index.gif`, `list-apply.png`, `list-demo.gif`, `lookup-demo.gif`, `search-picker.png`, `viewer-examples.png`, `viewer-help.png`, `viewer-paging.gif`. They show the old windows; delete or re-record before use.
