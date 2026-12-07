# The glossary (doc index) on the core, and the viewer it opens.
Output docs/media/glossary.gif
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
Type ":DevDocs open alpha" Enter
Sleep 2500ms
Screenshot docs/media/viewer.png
Type "I" Sleep 3s
Screenshot docs/media/glossary.png
Type "j" Sleep 500ms
Type "/" Sleep 500ms
Type "pars" Sleep 1s
Screenshot docs/media/glossary-filter.png
Enter Sleep 800ms
Type "q" Sleep 500ms
Type "q" Sleep 500ms
