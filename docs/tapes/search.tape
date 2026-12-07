# The search window on the core: results grouped by doc, preview pane, legend in the border.
Output docs/media/search.gif
Set Shell bash
Set FontSize 14
Set Width 1500
Set Height 800
Hide
Type "nvim --clean -u docs/tapes/init_cdn.lua" Enter
Sleep 3s
Type ":DevDocs install-all!" Enter
Sleep 5s
Show
Type ":DevDocs search greet" Enter
Sleep 2500ms
Screenshot docs/media/search.png
Type "j" Sleep 600ms
Type "j" Sleep 2s
Screenshot docs/media/search-moved.png
Type "q" Sleep 500ms
