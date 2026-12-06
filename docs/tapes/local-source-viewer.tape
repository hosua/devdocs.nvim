# The viewer app on a local doc folder: index left, page right, example and output side by side,
# a link followed and left again. Run from the repo root with
#   DEVDOCS_DATA=$(mktemp -d) DEVDOCS_LOCAL=$PWD/tests/fixtures/localdocs/api \
#   POPUP_DIR=... OPENTUI_DIR=... PLENARY_DIR=... vhs docs/tapes/local-source-viewer.tape
Output docs/media/local-source-viewer.gif
Set Shell bash
Set FontSize 14
Set Width 1500
Set Height 800
Hide
Type "nvim --clean -u docs/tapes/init_core.lua" Enter
Sleep 1s
Show
Type ":DevDocs open opentui~local ui.notice" Enter
Sleep 3s
Screenshot docs/media/local-source-viewer.png
Type "o" Sleep 1s
Tab Sleep 800ms
Enter Sleep 1500ms
Type "H" Sleep 1500ms
Type "I" Sleep 1s
Type "q" Sleep 500ms
Type "q" Sleep 500ms
