# The manager on the core: / filters the rows, V marks a range, the legend sits in the bottom border.
# Run via docs/tapes/capture_core.sh (sets the isolated env).
Output docs/media/manager.gif
Set Shell bash
Set FontSize 14
Set Width 1500
Set Height 800
Hide
Type "nvim --clean -u docs/tapes/init_cdn.lua" Enter
Sleep 3s
Type ":DevDocs list" Enter
Sleep 2s
Show
Sleep 3s
Screenshot docs/media/manager.png
Type "A" Sleep 1500ms
Screenshot docs/media/manager-install-all.png
Type "y" Sleep 6s
Screenshot docs/media/manager-installed.png
Type "/" Sleep 600ms
Type "ta" Sleep 800ms
Screenshot docs/media/manager-filter.png
Escape Sleep 800ms
Type "j" Sleep 500ms
Type "V" Sleep 500ms
Type "jj" Sleep 800ms
Screenshot docs/media/manager-range.png
Type "q" Sleep 500ms
