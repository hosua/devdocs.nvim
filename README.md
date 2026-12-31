# devdocs.nvim

Offline [devdocs.io](https://devdocs.io) documentation inside Neovim. Docs are
downloaded per language and version (the version your project uses, or the
newest), converted once to markdown, and read from disk: the symbol under the
cursor opens its page in a float, examples come up on their own, every
installed doc is grepped with ripgrep, and a Mason-like manager installs,
updates and removes docs.

The data comes from the same files devdocs' own `thor docs:download` uses
(one tarball per doc from `downloads.devdocs.io`, the docs list from
`devdocs.io/docs.json`), or from a self-hosted devdocs, or from a local
mirror built by `:DevDocs mirror`.

## Dependencies

| Dependency | | Without it |
|---|---|---|
| Neovim 0.11+ | required | - |
| [opentui.nvim](https://github.com/hosua/opentui.nvim) | optional | the search, manager, index and viewer windows use its OpenTUI core (with `app_mdreader` and its binary for the viewer app). Without it, the original windows answer |
| [popup.nvim](https://github.com/hosua/popup.nvim) | required without opentui.nvim | the original viewer, manager, help screens and confirm menus do not open (floats, key hints and the yes/no menu come from it) |
| [plenary.nvim](https://github.com/nvim-lua/plenary.nvim) | required | directories for downloads and installs are not created |
| `curl`, `tar` | required | docs can't be downloaded or extracted |
| `rg` (ripgrep) | required for search | `:DevDocs search` reports `rg is not installed`; lookups, the viewer and the manager still work |
| treesitter `markdown` parser | required (ships with Neovim) | the viewer shows plain text, no highlighting |
| [telescope.nvim](https://github.com/nvim-telescope/telescope.nvim) | optional | search results go to the quickfix list, and an ambiguous lookup asks through `vim.ui.select` |
| treesitter parsers for your languages | optional | `std::cout`, `os.path.join`, `arr.map` can't be read from the syntax tree; the word under the cursor is looked up instead |
| language servers (`lua_ls`, pyright, …) | optional | the doc version comes from project files, the shebang or `<tool> --version` instead of the server's settings |
| [mason.nvim](https://github.com/mason-org/mason.nvim) | optional | an empty `import.docs` derives nothing; docs are still installed per buffer (`install_as_needed`) |
| `git`, `docker` | optional | no `:DevDocs mirror` (building a local mirror of every doc) |

`:checkhealth devdocs` checks all of these.

## Install

### lazy.nvim

```lua
{
  "hosua/devdocs.nvim",
  dependencies = {
    "hosua/opentui.nvim", -- optional: the OpenTUI windows (search, manager, index, viewer)
    "hosua/popup.nvim", -- floats, key hints, confirm menus of the original windows
    "nvim-lua/plenary.nvim",
    "nvim-telescope/telescope.nvim", -- optional: search and candidate pickers
  },
  cmd = {
    "DevDocs", "DevDocsShowDefinition", "DevDocsShowExample", "DevDocsOpen", "DevDocsSearch", "DevDocsList",
    "DevDocsInstall", "DevDocsInstallAll", "DevDocsUninstall", "DevDocsUpdate", "DevDocsPrune", "DevDocsForceCloneAndScrape",
  },
  event = "VeryLazy", -- so install_as_needed and the import sync run without a keypress
  opts = {},
}
```

<details><summary>vim.pack (built in, Neovim 0.12+)</summary>

```lua
vim.pack.add({
  "https://github.com/hosua/devdocs.nvim",
  "https://github.com/hosua/popup.nvim",
  "https://github.com/nvim-lua/plenary.nvim",
  "https://github.com/nvim-telescope/telescope.nvim", -- optional: search and candidate pickers
})
require("devdocs").setup({})
```

</details>

<details><summary>vim-plug</summary>

```vim
Plug 'hosua/devdocs.nvim'
Plug 'hosua/popup.nvim'
Plug 'nvim-lua/plenary.nvim'
Plug 'nvim-telescope/telescope.nvim'  " optional: search and candidate pickers
" after plug#end():
lua require("devdocs").setup({})
```

</details>

<details><summary>Manual</summary>

```bash
git clone https://github.com/hosua/devdocs.nvim ~/.local/share/nvim/site/pack/plugins/start/devdocs.nvim
```

Then call `require("devdocs").setup({})` in `init.lua`.

</details>

The `:DevDocs` commands exist without `setup()`, but `setup()` starts
`install_as_needed` and the import sync, so call it (lazy.nvim's `opts` does).
On first use the docs list is fetched and cached for a day; nothing is
downloaded until a buffer needs a doc (`install_as_needed`), `import.docs`
asks for one, or you install one.

### Configurations

**Minimal**: install docs for whatever you open, in a float.

```lua
opts = {}
```

**Ask before downloading, pick docs up front**: for slow or metered
connections. Nothing installs without a yes, and the listed docs stay
installed.

```lua
opts = {
  install_as_needed = "prompt",
  import = { docs = { "lua~5.4", "python*", "javascript", "css" }, recent_only = true },
}
```

**Side split, LSP hover as fallback**: docs open next to your code; a symbol
with no devdocs entry falls back to `vim.lsp.buf.hover()`.

```lua
opts = {
  view = { mode = "vsplit" },
  lookup = { fallback = "lsp_hover" },
}
```

**Offline mirror**: after `:DevDocs mirror`, install and update from the
local tree instead of the CDN.

```lua
opts = {
  install = {
    source = "json",
    doc_url = "file://" .. vim.fn.stdpath "data" .. "/devdocs/mirror/devdocs/public/docs/{slug}/{file}",
    manifest_url = "file://" .. vim.fn.stdpath "data" .. "/devdocs/mirror/devdocs/public/docs/docs.json",
  },
}
```

Every option and its default: [Configuration](#configuration). Suggested
keymaps: [Keymaps](#keymaps).

## Commands

One command with subcommands, plus flat aliases for each action.

| `:DevDocs …` | alias | what it does |
|---|---|---|
| `definition [text]` | `:DevDocsShowDefinition` | page/section for the symbol under the cursor, the visual selection, or `text` |
| `example [text]` | `:DevDocsShowExample` | only the code examples of that entry |
| `open [doc] [entry]` | `:DevDocsOpen` | without an entry, the doc's **index**: its types (API, Language, …) with entry counts, expandable into entries, like devdocs.io's sidebar. Without a doc, the current buffer's doc (the version its project uses); with no file open (or one with no docs), the manager, where `⏎` opens a doc's index. With an entry (`python os.path.join`), that entry. A doc is a slug or name (`python`, `css`, `node~22_lts`) |
| `search [query]` | `:DevDocsSearch` | grep the buffer's docs, then the newest version of every other enabled doc; `@css …` narrows to one doc (any version: `@python~3.9`) |
| `list` | `:DevDocsList` | the manager |
| `install [doc]` | `:DevDocsInstall` | docs for the current buffer (right version), or a named doc. `!` reinstalls |
| `install-all` | `:DevDocsInstallAll` | every doc devdocs offers (asks; `!` skips the question). Installed docs that are current are skipped; outdated ones are updated |
| `uninstall <doc>` | `:DevDocsUninstall` | remove a doc (asks; `!` skips) |
| `prune [lang]` | `:DevDocsPrune` | delete old versions. Per language it keeps (1) the newest installed version that is enabled, or the newest installed one when every installed version is disabled — versions compare across the docs list and the installed `meta.json`, so an install newer than the docs list is kept — and (2) every installed version a project pins in `projects.json` (the version detected for that project resolves to it); it deletes the other installed versions. `lang` limits it to one language. Asks with the full list and names any pinned versions it kept (`!` skips). A language with one installed version is never touched |
| `update [doc]` | `:DevDocsUpdate` | reinstall one doc, or every installed doc the docs list shows as newer |
| `sync` | | install what `import.docs` (or the Mason-derived defaults) asks for |
| `status` | | running install jobs |
| `detect` | | what this buffer resolved to: project root, language and how it was found, the doc version and where that came from |
| `resync` | | forget what was detected for this buffer's project (and tool versions) and detect again. `!` forgets every project |
| `recent` | | pages viewed recently |
| `mirror [--force] [--scrape]` | `:DevDocsForceCloneAndScrape` (= `--force`) | clone freeCodeCamp/devdocs, pull every doc through its container, install-all from that tree |

Completion covers subcommands and doc slugs.

## Keymaps

None are installed. Suggested:

```lua
local map = vim.keymap.set
map({ "n", "v" }, "<leader>ds", "<cmd>DevDocs definition<cr>", { desc = "devdocs show definition" })
map({ "n", "v" }, "<leader>de", "<cmd>DevDocs example<cr>", { desc = "devdocs show example" })
map("n", "<leader>df", "<cmd>DevDocs search<cr>", { desc = "devdocs search all docs" })
map("n", "<leader>do", "<cmd>DevDocs open<cr>", { desc = "devdocs open the index of this buffer's doc" })
map("n", "<leader>dl", "<cmd>DevDocs list<cr>", { desc = "devdocs list / manage docs" })
map("n", "<leader>di", "<cmd>DevDocs install<cr>", { desc = "devdocs install docs for this buffer" })
map("n", "<leader>dI", ":DevDocs install ", { desc = "devdocs install a named doc" })
map("n", "<leader>da", "<cmd>DevDocs install-all<cr>", { desc = "devdocs install all docs" })
map("n", "<leader>dr", "<cmd>DevDocs resync<cr>", { desc = "devdocs re-detect project languages/versions" })
```

### The original viewer

Used for the split and tab views, and for every setup without the OpenTUI
core (`ui.backend = "legacy"`). Keys:

| key | |
|---|---|
| `q`, `Esc` | close |
| `o` | open this page on devdocs.io |
| `y` | yank the devdocs.io url |
| `⏎` (Enter), double-click | follow the link under the cursor (links between docs stay in the viewer) |
| `⌫` (Backspace), `u` | back (through links, `e` and `p`, to where the cursor was) |
| `e` | only the examples of this entry, or of the page shown after paging (the whole page's examples when it has none) |
| `p` | toggle between one page at a time (*paginated*) and the whole doc page (*pages*), keeping your place; the footer shows what `p` switches to (`p pages` / `p paginated`) |
| `s` | search inside this doc |
| `I` | the index of this doc, with the page's type expanded and the cursor on it; `I` again (or `⌫`) returns |
| `?` | help |
| `n` / `N` | next / previous section: the next heading of any level, put at the top of the window (`3n` moves three) |
| `c` / `C` | next / previous chapter: the page's top-level headings (those under the title when the title is the only one) |

**Pages.** An entry that points into a page (Python, Lua, Rust, ...) opens
*paginated*: one section at a time, starting at the entry. A page is a
heading of any level, or a definition with an anchor (Python's
`os.path.join()`), and its text up to the next one. A section with fewer than
5 non-blank lines under its title is shown together with the following
section(s) until there are 5 or the doc ends. The title shows `(3/12)`. An
entry that is a whole page (most C++ and MDN entries) opens whole; `p`
paginates it at the cursor. In the paginated view `n`/`N`/`c`/`C` turn to the
page that holds the next heading, with the cursor on it at the top; turning
pages is not on the history, `p` and `e` are (`⌫` undoes them). In the
examples view they step between examples. `n`/`N` do not repeat a search in
the viewer: use `/⏎` and `?⏎`.

**Inside the index.** `:DevDocs open` (or `I` in the viewer) lists the doc's
types with their entry counts, under a `▾ Lua   5.4.1` header. `⏎`/`l`
expands a type (`▸` → `▾`) and opens an entry, `h` folds, `⇥` toggles,
`zR`/`zM` expand/collapse all, `}`/`{` jump between types, and `/` filters
entries by name (`Esc` clears the filter, `⏎` keeps it). `d` switches to
another installed doc's index, `s` searches inside this doc, `o`/`y` open or
yank the devdocs.io url of the entry under the cursor. An entry opens in the
viewer; `⌫` (or `u`) returns to the index as you left it. Docs with a single type
list their entries directly. Keys: `?`.

### Search

`:DevDocs search`, `<leader>df`, and the search window on the OpenTUI core.
Results are grouped by doc, with a preview pane for the hit under the cursor.

![The search window for greet: hits grouped by doc (Beta 2, Delta 3, Epsilon, Gamma, Zeta, Alpha), with the legend in the bottom border](docs/media/search.png)

- Type a query to start. Start it with `@slug ` (for example `@css grid`) to search one doc.
- `/` filters the rows as you type. `⏎` keeps the filter, `Esc` clears it.
- `⏎` opens the hit in the viewer.
- `f` asks for a new query.
- `t` switches between entry names (the default) and full-text search. Full-text search shows every page and line (`page:line`) that matches.
- `o` opens the page on devdocs.io in the browser. `y` yanks its url.
- `s`, `v`, `T` open the hit in a split, a vertical split or a tab.
- `q` or `Esc` closes the window.

After `jj` an entry is selected, and the preview shows its page text:

![The search window after jj: an entry is selected and the preview pane shows its page text](docs/media/search-moved.png)

The search flow: open, `jj`, close.

![The search window in motion: open, move with jj, close](docs/media/search.gif)

Without the core, `ui/search.lua` (telescope) or the quickfix list answers instead.
Inside the telescope picker: `Ctrl-t` toggles grep and entry-name mode, `⏎` opens
the hit in the viewer, `Ctrl-x` and `Ctrl-v` open it in a split or vsplit, `Ctrl-o`
opens the page in the browser, and `Ctrl-y` yanks its url.

### Manager

`<leader>dl` and `:DevDocs list`. Each doc is one row, with these columns:

- **Doc**: the name. A language with several versions can be expanded into its version rows.
- **Version**: the installed version.
- **Size**: download size.
- **Released**: when that version of the docs was released upstream.
- **State**: `installed`, `installing 62%`, `update available`, `disabled`, `not installed · suggested` (the project needs it), or an error.

![The manager with six docs, none installed yet, and its key legend in the bottom border](docs/media/manager.png)

Keys:

- `j` `k` move, `gg` `G` go to the first or last row, `/` filters the rows as you type (`⏎` keeps the filter, `Esc` clears it; "N of M" and "No matches" show how many rows match), `s` sorts.
- `␣` marks or unmarks the row under the cursor and moves down.
- `V` starts a range, moving extends it, and `␣` or `V` marks every row in it (`Esc` cancels). Needs a core with `range_marks`; older cores keep `␣` only.
- `i` installs. `u` updates. `d` removes. They act on the marked docs when any are marked, otherwise on the row under the cursor.
- `d` removes. It asks first and names every doc (every marked one, when a range is marked) and the disk it frees.
- `a` installs the docs this project needs.
- `r` forgets what was detected for the project, detects it again and fetches the docs list again.
- `U` updates every outdated doc.
- `A` installs every doc that is not installed yet. It asks first and shows how many docs and how much disk.
- `e` enables or disables a doc for lookups and search.
- `o` opens the doc's index on devdocs.io in the browser.
- `⏎` opens the doc's index in the viewer. `⌫` there returns to the manager.
- `q` closes the window.

`A` asks first. The confirm names the docs and the disk they take:

![The manager with the red "Install all docs" confirm over it: Install 6 docs, y install all, n cancel](docs/media/manager-install-all.png)

After `y`, every row reads `installed`:

![The manager after install all: every row shows installed in green](docs/media/manager-installed.png)

`/` opens the filter row at the bottom. The legend changes while it is open:

![The manager with the filter ta: 3 of 6 rows match, and the legend reads type filter, move, keep, cancel](docs/media/manager-filter.png)

`V` starts a range. Moving extends it, and `␣` or `V` marks every row in it:

![The manager with a range marked: three rows show the mark circle, and the legend shows mark range and cancel range](docs/media/manager-range.png)

The same steps in one flow: open, `A` and `y`, `/` filter, `V` range.

![The manager in motion: open, install all with its confirm, the filter, and a range mark](docs/media/manager.gif)

Without the core, `ui/list.lua` answers. It has its own keys (`:w` applies marks,
`S` shows the apply menu, `X` uninstalls, and so on), listed here:

| column | |
|---|---|
| Version | the installed version (or `N installed`); `22.2.1 (current)` is DevDocs' rolling latest |
| Size | download size; a language sums its installed versions |
| Released | when that version of the docs was released; `≈` is an estimate from DevDocs' last update |
| Pages | pages installed |
| Notes | progress, failures, `update available` |

| key | |
|---|---|
| `j`/`k`, `↑`/`↓`, `gg`/`G`, `^d`/`^u`, `PgUp`/`PgDn`, wheel | move |
| `}` / `{` | next / previous section |
| `⇥`, `l`, `h` | expand / collapse a language's versions (`h` on a version folds it) |
| `i` | install the version under the cursor; on a language, its installed current version or the newest |
| `X` | uninstall (asks); on a language, every installed version the filter shows |
| `m` | mark / unmark the doc under the cursor, installed or not, and move down. On a language: its installed versions the filter shows, or its newest version when none is installed (expand it to mark an older one). A version that is installing can not be marked. Marks survive filter changes; the status line shows `N marked` and the buffer shows as modified (`[+]`) |
| `:w`, `S` | apply the marks: install every marked doc that is not installed and uninstall every marked one that is. A menu in the middle of the screen lists both groups first: `Install (N)` with the disk the downloads take (`-12.3 MB`, red, `DevDocsCost`) and `Uninstall (N)` with the disk they free (`+45.6 MB`, green, `DevDocsFreed`), then, right-aligned at the bottom in normal text, `Disk used` and `Disk freed` (each left out when its group is empty) and `Net` = freed - used (`+33.3 MB` green when space is gained, `-X MB` red when it is consumed, `0 B` when even); it also says how many marks the filter hides; `y`/`⏎` applies, `n`/`q`/`Esc` cancels. Applied marks clear; marks whose install or uninstall failed stay. `:wq` / `:x` apply and then close the list (a cancelled menu keeps it open). With marks pending, `:q` refuses (E37) like any modified buffer; `q` / `Esc` close anyway and drop the marks |
| `V`/`v` … `m` | mark every doc in the visual selection (again: unmark) |
| `V`/`v` … `X` or `d` | uninstall the installed docs in the visual selection (asks) |
| `M` | clear every mark |
| `D` | prune this language (asks): keep its newest enabled installed version and any version a project pins, delete the rest; same rule as `:DevDocs prune` |
| `gD` | the same for every language, like `:DevDocs prune` (asks) |
| `u` / `U` | update it (a language: its outdated versions) / every outdated doc |
| `e` | enable / disable it for lookups and search |
| `⏎`, double-click | open the doc's index in the viewer; `⌫` there comes back to the manager |
| `o` | open the doc's index on devdocs.io in the browser instead |
| `/` | live filter (`Esc` clears, `⏎` keeps) |
| `s` | sort by name / size |
| `r` | refresh the docs list |
| `A` | install every doc (asks) |
| `?` | help |
| `q`, `Esc` | close |

### Index

`<leader>do`, `:DevDocs open`, and `I` in the viewer. It is the doc's index as a tree: its
types, with their entry counts, and the entries under each type.

- `⏎` opens an entry in the viewer. `⇥` opens or folds a type.
- `zR` and `zM` expand or collapse every type.
- `/` filters the entries by name.
- `e` shows the examples of the entry under the cursor.
- `s` searches inside this doc.
- `o` and `y` open or yank the devdocs.io url of the entry under the cursor.
- `⌫` goes back to the window the index was opened from (the manager, or the viewer).
- `q` closes the window.

`I` in the viewer shows the doc's index, grouped by type (`API (2)`). The second entry is selected and previewed:

In the plain-float index (no OpenTUI core) the list is on the left and a preview of the row under the cursor on the right, updated as you move. A `>` marks the row and it is highlighted; `/` unfolds every type with a match and highlights the match in the list and in the preview. `p` goes back to the page and `⌃q` (or `Esc`) closes. `:DevDocs open` (`<leader>do` in the author's config) opens the index on the entry named by the word under the cursor when there is one.

![The index of the doc alpha grouped by type, with the second entry selected and its page previewed, and the legend in the bottom border](docs/media/glossary.png)

`/` filters the entries by name. Here `/pars` leaves one entry of two:

![The index with the filter /pars: parse(s) is the only row, shown as 1 of 2, and the legend reads type filter, move, keep, cancel](docs/media/glossary-filter.png)

The index flow: open, `I`, `j`, `/` filter, `⏎`, close.

![The index in motion: open, I, j, filter, enter and close](docs/media/glossary.gif)

### The viewer on opentui.nvim

With [opentui.nvim](https://github.com/hosua/opentui.nvim) (a build with `app_mdreader`, and its binary) the float view of a page or of its examples (`:DevDocs example`) is an app: the doc's index as a tree on the left, the rendered page on the right. The page is in the same reader [markdown-tuiview.nvim](https://github.com/hosua/markdown-tuiview.nvim) uses: a cursor with Vim's motions, its own search, and links shown as their text. The window covers the editor except one cell on every side; set `view.width` or `view.height` for a centred one. Split and tab views and every setup without the core keep the viewer above. `ui.backend = "legacy"` turns it off.

| key | |
|---|---|
| `h` `j` `k` `l` `w` `b` `gg` `G` `^d` `^u` … | move the cursor |
| `/`, `n` / `N` | search in the page, next / previous match (`Esc` ends the search) |
| `⇥` `⇧⇥`, `⏎` | pick a link, follow it (links between docs stay in the window) |
| `⌫`, `H`, `^o` / `L` | back / forward, to where the page was left (`^o` first undoes jumps on the page) |
| `]` / `[` | next / previous entry of the doc |
| `I` (or `^w` inside the index) | give the keyboard to the index tree and back: `⏎` opens an entry, `/` searches, `q` returns to the page |
| `o` | open the page on devdocs.io. On a local page it is the output toggle below |
| `x` | only the examples of the page, and back |
| `y` | yank a code block (you are asked when the page has several) |
| `e` | open the page as a buffer in a split |
| `q`, `Esc` | close |

`:DevDocs open alpha` opens the viewer app: the entry list on the left, the page on the right, and the legend with `e` examples, `s` search doc and `o` browser:

![The viewer app for the doc alpha: the entry list on the left, the page on the right, legend e examples, s search doc, o browser](docs/media/viewer.png)

A page of a local doc keeps the simpler markdown view (it scrolls, without a cursor): its examples and their output sit side by side, which the reader cannot draw.

A window narrower than 80 columns shows one pane at a time; `I` swaps them.

A page longer than `view.max_page_kb` (256 KB) is cut at a line, with a note saying how much is shown; `e` opens all of it in a buffer. The core draws only the part of a page in view, so the cut is no longer a matter of survival; it keeps the biggest pages cheap: the 4.8 MB ansible `info_v2` page peaks at +164 MB over an idle Neovim with 256 KB, +178 MB with 1024 and +243 MB with 0 (whole process tree, 3 runs). Going back and forward keeps at most 4 million characters of pages.

### Local docs

A folder with an `index.json` and markdown pages (the shape `opentui.nvim/docs/api` ships) is read like an installed doc, without a scraper and without writing to it:

```lua
require("devdocs").setup {
  sources = { { name = "opentui", path = "~/dev/opentui.nvim" } }, -- the folder, or a plugin root with docs/api/index.json
  detect_local_docs = true, -- also every plugin on 'runtimepath' that ships docs/api/index.json
}
```

It shows up as `opentui~local` in search, the list and the index; it cannot be installed, updated or removed from devdocs. Relative links between its pages work in the viewer.

`:DevDocs open opentui~local ui.notice` opens the viewer app on that page:

![The viewer app on a local doc: the index tree on the left with ui.notice selected, the page on the right with its legend in the bottom border](docs/media/local-source-viewer.png)

Press `o` to show the output under the example, `⇥` then `⏎` to follow a link, `H` to go back, `I` to move to the index, and `q` `q` to close. The same steps in motion:

![The viewer app on a local doc: o shows the output, a link is followed, H goes back, I moves to the index and q closes](docs/media/local-source-viewer.gif)

Pages of a local doc put an example and its `output` side by side when both fit the window. When they do not, the output is hidden and the legend offers `o output`, which shows it stacked under the example (`o` again hides it). With a recent opentui.nvim (`mdview_render_block`) the pair is one block the viewer draws itself, so the example is coloured like every other code block; an older one gets a plain text block.

## How a lookup picks its docs

A lookup searches only the docs of the buffer's language, in the version its
project uses, so it stays instant with hundreds of docs installed.

1. **Language**: `extra_filetypes`, file-name rules (`package.json`,
   `Dockerfile`, `.npmrc`, …) and the filetype, all merged. If none of
   those match, the first of: the file extension (`.hh`, `.cppm`, `.tofu`, `.pyi`, … for buffers whose filetype is
   empty or unknown), the shebang (`#!/usr/bin/env -S python3.12`), then shell
   dotfiles (`.bashrc`, `.xinitrc`, other `*rc` files) as your `$SHELL`.
   Nothing matched: the newest enabled version of every installed doc.
2. **Version**, only for docs with more than one installed version (and
   not with `import.recent_only = true`): an
   attached language server (`lua_ls` `Lua.runtime.version`, pyright's
   `python.pythonPath`), a version in the shebang, the project's files
   (`.nvmrc`, `.python-version`, `pyproject.toml`, `go.mod`, `.luarc.json`,
   `node_modules/typescript`, …), then the installed tool (`fish --version`).
   Nothing found: the newest.
3. **Project root**: the enclosing git repository, else the nearest marker
   (`package.json`, `pyproject.toml`, …). `/` and `$HOME` never count, so a
   dotfiles repo in your home is not one big project. Version files are read
   in the nearest package first, then the repo root.

Answers are cached per buffer for the session and per project in
`projects.json`, with the size and mtime of every file that was looked at.
The first time a session touches a project those files are checked again, so
editing `.nvmrc` is noticed on the next start. `:DevDocs resync` forces it now;
`:DevDocs detect` shows what was decided and why. `lookup.scope = "all"` brings
back searching every enabled installed version after the buffer's own docs,
in lookups and `:DevDocs search`.

### Keywords vs. your own names

`definition` and `example` on the word under the cursor first ask what kind
of name it is (`lookup.smart`, on by default). LSP semantic tokens answer when
the server sends them (`defaultLibrary` marks library names); otherwise the
treesitter highlight captures of the buffer's parser do. Treesitter alone only
calls a name a project variable when the buffer's locals query finds where it
is declared (nvim-treesitter's; Neovim itself ships none, so for lua and c the
plugin bundles a small one), so a library name used as a value (`error` in `pcall(error, 'x')`,
C's `errno`) still goes to the docs first. Only the word the cursor is on is
classified.

| under the cursor | what happens |
|---|---|
| keyword or builtin (`return`, `int`, `print`, `printf`) | the doc page, as always |
| a local variable, parameter or field the project declared (`count` in `local count = 1`) | LSP hover, no doc lookup (a popup saying it has no documentation when the hover is empty or no client can hover; with `lookup.explain = false` the docs, as before) |
| a string or char literal, a comment, a number, whitespace, an operator or punctuation | a small popup at the cursor (`"DevDocs" is a string literal: nothing to document.`); no picker, no hover, no doc lookup |
| `true`, `false`, `nil`, `NULL`, `None` | the doc page when the docs have an exact entry (JS `null`, Python `None`), else the popup |
| a function, type, macro or variable declared in this file (`helper` in `local function helper()`) | the doc page when the docs have an exact entry, else hover, else the popup (`helper is a function (declared on line 3): no documentation.`) |
| anything else: a library name, a project function or type, a variable in a chain (`string.format`, `helper()`, `t.field`, `vim.api.nvim_create_user_command`), or a name nothing could place | the doc page when the docs have an entry named exactly that (`string.format()`, `print()`), else hover (the matches the docs did find, or `lookup.fallback`, when the hover is empty) |

What counts as a string, comment or number comes from the first source that
has an answer: the bundled lua and c parsers or any nvim-treesitter parser
(code injected into a string, as in `vim.cmd("set number")`, is not treated as
a string), else LSP semantic tokens, else Vim's `:syntax` groups. The popup
closes when the cursor moves, and a later hover replaces it. Library names and
undeclared or unknown identifiers behave as before, and explicit text or a
visual selection always looks up the docs. `lookup.explain = false` restores
the old behaviour: nothing is treated as trivial, and classifying needs a
client that can hover. The setting only matters while `lookup.smart = true`.

"Exactly that" means the qualified name, or the word itself when it is not
qualified: `vim.print` does not open lua's `print()`, and `vim.fn.insert`
does not offer `table.insert()`. `defaultLibrary` is no proof the docs have a
name either: lua_ls gives it to Neovim's `vim.*` API, which no devdocs doc
covers.

Hover is used only when an attached client implements `textDocument/hover`;
without one nothing is classified and everything goes to the docs. A hover
that comes back empty (every client errored or had nothing) counts as no
hover. A visual selection or an explicit
`:DevDocs definition <text>` is never second-guessed.

## Configuration

### Defaults

```lua
{
  -- Where docs, the manifest cache and state live. One directory; delete it to reset.
  data_dir = vim.fn.stdpath "data" .. "/devdocs",

  -- true: when a buffer's language has a devdocs entry that is not installed yet,
  -- download the version matching the project (or the newest) in the background.
  -- "prompt": ask first. false: only :DevDocs install / the list manager install.
  install_as_needed = true,

  import = {
    -- Docs to keep installed, by slug or display name; `*` globs, case-insensitive
    -- ("python*" matches every Python version, "Bootstrap" matches bootstrap~5).
    -- Empty: derived from the LSP servers Mason has installed (when mason is present).
    docs = {},
    -- Only the newest version of each listed doc.
    recent_only = false,
    -- The docs list is the whole allowlist: no FileType auto-install, no Mason defaults.
    import_only = false,
    -- Every version of each listed doc; lookups pick the version the buffer's project uses.
    all = false,
  },

  install = {
    -- Parallel downloads/conversions for install-all. Raise it (e.g. 6) when
    -- installing from a local devdocs mirror; the public CDN rate-limits.
    max_jobs = 2,
    -- "tarball": one .tar.gz per doc from tarball_url (what `thor docs:download` uses; default).
    -- "json": db.json + index.json from doc_url, for a self-hosted devdocs app
    -- ("http://localhost:9292/docs/{slug}/{file}", manifest "http://localhost:9292/docs.json")
    -- or a directory of downloaded docs ("file:///path/to/devdocs/public/docs/{slug}/{file}").
    source = "tarball",
    tarball_url = "https://downloads.devdocs.io/{slug}.tar.gz",
    doc_url = "https://documents.devdocs.io/{slug}/{file}",
    manifest_url = "https://devdocs.io/docs.json",
    tar = "tar",
    -- Seconds before the cached manifest (list of all docs) is refreshed.
    manifest_ttl = 86400,
    curl = "curl",
  },

  -- :DevDocs mirror (:DevDocsForceCloneAndScrape): clone freeCodeCamp/devdocs, pull every
  -- doc through its container into <dir>/public/docs, then install-all from that directory.
  mirror = {
    -- nil = <data_dir>/mirror/devdocs
    dir = nil,
    repo = "https://github.com/freeCodeCamp/devdocs",
    image = "ghcr.io/freecodecamp/devdocs:latest",
    docker = "docker",
    git = "git",
  },

  search = {
    rg = "rg",
    max_results = 200,
    -- Results from the current buffer's docs come first.
    prioritize_buffer_docs = true,
  },

  view = {
    -- "float" | "split" | "vsplit" | "tab"
    mode = "float",
    -- Size of the float: a fraction of the editor, or cells. nil for both: the whole editor but one
    -- cell on every side, like markdown-tuiview's preview. With only one set the other is 0.8.
    width = nil,
    height = nil,
    -- nil follows 'winborder'; otherwise any nvim_open_win border value.
    border = nil,
    wrap = true,
    -- conceallevel=2 in the viewer so markdown reads as text.
    conceal = true,
    -- The OpenTUI viewer draws a page of at most this many KB; a longer one is cut at a line and
    -- says so (`e` opens all of it in a buffer). The 4.8 MB ansible `info_v2` page peaks at +164 MB
    -- with 256, +178 MB with 1024, +243 MB with 0 (no limit).
    max_page_kb = 256,
  },

  lookup = {
    -- When the symbol under the cursor has no doc entry:
    -- "search" opens the search picker with the word, "lsp_hover" calls vim.lsp.buf.hover(), "none" notifies.
    fallback = "search",
    -- "buffer": when the buffer's language is known, look only in its docs (the version
    -- its project uses); otherwise in the newest version of every doc.
    -- "all": the buffer's docs first, then every installed doc (slow with many docs installed).
    scope = "buffer",
    -- On :DevDocs definition / example, tell keywords and builtins from the project's own
    -- names (LSP semantic tokens, else treesitter): a local variable, parameter or field shows
    -- vim.lsp.buf.hover() instead of a doc page, and any other name the docs have no entry
    -- named exactly like (`vim.api.nvim_create_user_command`) shows hover before fuzzy matches
    -- or `fallback`. Only when an attached client can hover; an empty hover goes on to the
    -- docs, and a visual selection or an explicit argument always looks up the docs.
    smart = true,
    -- With smart: when the word under the cursor has nothing to document (a string, comment or
    -- number, true/false/nil the docs have no entry for, whitespace or an operator, or a variable or
    -- function declared in the file that hover has nothing on), a small popup at the cursor says so
    -- instead of the search picker or a wrong page. false: those go to the docs like any name.
    explain = true,
  },

  list = {
    -- Show when each doc's version was released upstream, from endoflife.date
    -- (cached for a week). false: no network calls; the list shows DevDocs build dates (≈).
    release_dates = true,
  },

  ui = {
    -- Which windows draw search, the manager and the glossary.
    -- "auto": opentui.nvim's windows when it is installed (and a build of it that has every
    -- field devdocs needs), else the original popup.nvim / telescope windows.
    -- "core": the same, but say so when opentui.nvim is missing. "legacy": never use it.
    backend = "auto",
  },

  -- Local doc folders, read like installed docs (never written to): each is a folder with an
  -- index.json and markdown pages, the shape opentui.nvim's docs/api ships. A source is
  -- { name = "opentui", path = "~/dev/opentui.nvim" } (the folder, or a plugin root that has
  -- docs/api/index.json); it shows up as the doc `opentui~local`.
  sources = {},
  -- true: also add every plugin on 'runtimepath' that ships docs/api/index.json.
  detect_local_docs = false,

  -- filetype -> { slug bases }, merged over the built-in table (lua/devdocs/langmap.lua).
  extra_filetypes = {},
  -- Mason package name -> { slug bases }, merged over the built-in table.
  extra_mason = {},

  hooks = {
    -- function(slug) after a doc finished installing
    on_install = nil,
    -- function(slug, path) when a page opens in the viewer
    on_open = nil,
  },

  notify = true,
}
```

How a buffer finds its docs: the filetype (and file name: `docker-compose.yml`,
`package.json`, `CMakeLists.txt`…) maps to doc *bases* (`cpp` → `cpp`, `c`;
`typescript` → `typescript`, `javascript`, `node`, `dom`). For a base with
several versions, the project's version is read from files at the project
root (`.nvmrc`, `package.json`, `.python-version`, `pyproject.toml`, `go.mod`,
`.ruby-version`, `composer.json`, `pom.xml`, `build.gradle`, `.luarc.json`,
`CMakeLists.txt`, `project.godot`, `mix.exs`…) and the closest doc version
not newer than it is used, else the newest. Add your own with
`extra_filetypes` and `extra_mason`.

### A sample configuration

```lua
{
  "hosua/devdocs.nvim",
  cmd = { "DevDocs" },
  event = "VeryLazy",
  opts = {
    install_as_needed = "prompt",
    import = { docs = { "css", "html", "javascript", "python*", "Bootstrap" }, all = true },
    install = { max_jobs = 4 },
    view = { mode = "vsplit" },
    lookup = { fallback = "lsp_hover" },
    extra_filetypes = { gleam = { "gleam" } },
    hooks = {
      on_install = function(slug)
        vim.notify("docs ready: " .. slug)
      end,
    },
  },
}
```

### Installing everything

`:DevDocs install-all` downloads every doc (about 8.7 GB of HTML as of
2026-09, converted to a similar amount of markdown) with `install.max_jobs`
parallel jobs and exponential backoff when the CDN answers 429. It is
resumable: installed docs that are current are skipped, outdated ones are
updated.

To avoid the public CDN entirely, `:DevDocs mirror` clones
[freeCodeCamp/devdocs](https://github.com/freeCodeCamp/devdocs) into
`<data_dir>/mirror/devdocs`, runs
`docker run --rm -v <clone>/public/docs:/devdocs/public/docs ghcr.io/freecodecamp/devdocs:latest thor docs:download --all`
in a terminal split, then installs everything from that tree. `--force`
re-clones first; `--scrape` runs `thor docs:generate` for the slugs you name
(scraping upstream sites, slow). To keep using the mirror in later sessions:

```lua
install = {
  source = "json",
  doc_url = "file://" .. vim.fn.stdpath "data" .. "/devdocs/mirror/devdocs/public/docs/{slug}/{file}",
  manifest_url = "file://" .. vim.fn.stdpath "data" .. "/devdocs/mirror/devdocs/public/docs/docs.json",
  max_jobs = 6,
}
```

A running self-hosted devdocs works the same way with
`doc_url = "http://localhost:9292/docs/{slug}/{file}"` and
`manifest_url = "http://localhost:9292/docs.json"`.

## Data on disk

Everything is under `data_dir` (`stdpath("data")/devdocs`):

```
manifest.json                 cached docs.json  { version, fetched_at, docs }
state.json                    { version = 1, enabled = { slug = false }, recent = [...] }
projects.json                 { version = 1, roots = { [dir] = { bases, files } }, tools = { [exe] = { v, stamp } } }  detection cache
docs/<slug>/meta.json         { version = 1, slug, name, doc_version, release, mtime, installed_at, page_count, entry_count, skipped }
docs/<slug>/entries.tsv       name <TAB> path <TAB> type, one entry per line
docs/<slug>/anchors.json      { version = 1, pages = { [page] = { [fragment id] = line } } }
docs/<slug>/pages/<path>.md   one markdown file per page (path characters outside [A-Za-z0-9._-] percent-encoded)
releases/<product>.json       endoflife.date release cycles  { version, fetched_at, product, cycles }  (cache, safe to delete)
tmp/                          staging for installs in progress
mirror/                       :DevDocs mirror clone
```

A local source (config `sources`) has no files here: its pages stay in its folder.

Deleting `docs/<slug>` by hand is the same as `:DevDocs uninstall`. Deleting
the whole directory resets the plugin. Files with a `version` newer than the
plugin knows are never overwritten.

## Highlight groups

All `default = true` links; override them in your colorscheme (or after
`setup()`), e.g. `vim.api.nvim_set_hl(0, "DevDocsKey", { fg = "#21BFC2" })`.

Every key hint (the manager's hint line and help, the viewer footer and
help, the apply menu) draws the key in `DevDocsKey` and its action in
`DevDocsDim`. `DevDocsKey` links to `@type.builtin`, so it follows the
theme's builtin-type color: teal `#13C299` in NvChad's starlight theme,
cyan `#8cf8f7` in Neovim's default scheme (also what NvChad shows until its
treesitter highlights load). `Special` was not used because starlight makes
it red (`#FF4D51`). Marks (`DevDocsMark`, `DiagnosticHint`) stay a different hue: purple in
starlight, light blue in the default scheme. Help screens are tables: keys in
`DevDocsKey`, the column headers (Key / Action) in `DevDocsHelpHeader`, titles
in `DevDocsHeader`.

| group | default |
|---|---|
| `DevDocsNormal` | `NormalFloat` |
| `DevDocsBorder` | `FloatBorder` |
| `DevDocsTitle` | `FloatTitle` |
| `DevDocsFooter` | `Comment` |
| `DevDocsHeader` | `Title` |
| `DevDocsDim` | `Comment` |
| `DevDocsMatch` | `Search` |
| `DevDocsInstalled` | `DiagnosticOk` |
| `DevDocsOutdated` | `DiagnosticWarn` |
| `DevDocsError` | `DiagnosticError` |
| `DevDocsProgress` | `DiagnosticInfo` |
| `DevDocsKey` | `@type.builtin` |
| `DevDocsLink` | `Underlined` |
| `DevDocsHelpHeader` | bold (`{ bold = true }`, not a link) |
| `DevDocsMark` | `DiagnosticHint` |
| `DevDocsCursor` | `DiagnosticInfo` (the index's `>` selector) |
| `DevDocsCursorLine` | `Visual` (the index row under the cursor) |
| `DevDocsCost` | `DiagnosticError` |
| `DevDocsFreed` | `DiagnosticOk` |
| `DevDocsNote` | `NormalFloat` |
| `DevDocsNoteSubject` | `Identifier` |

`DevDocsNote` and `DevDocsNoteSubject` color the "nothing to document" popup
(`lookup.explain`): its text, and the word or literal it names.

## Hooks and API

`hooks.on_install(slug)` and `hooks.on_open(slug, path)` are called in
`pcall`. `require("devdocs")` exposes `definition()`, `example()`,
`open(doc?, entry?)`, `search(query)`, `install(slug, { force })`,
`install_all({ yes })`, `uninstall(slug, { yes })`, `prune({ base, yes })`,
`update(slug)`, `sync()`,
`status()`, `recent()` and `statusline()` (a short progress string while
installs run, `""` otherwise, for your statusline).

## Troubleshooting

`:checkhealth devdocs` reports the Neovim version, which copy of the plugin
is loaded, the tools it found, the data directory and its size, installed
docs, the docs list age, the release dates cache and the install source.

- **"no docs installed for this buffer"**: `:DevDocs install` fetches the
  right ones; `:DevDocs list` shows what exists. Unknown filetypes need
  `extra_filetypes`.
- **Installs fail with 429**: the CDN is rate-limiting. Jobs retry with
  backoff; lower `install.max_jobs`, or use `:DevDocs mirror`.
- **Neovim or the viewer grows large**: the viewer and the lists are OpenTUI processes (about 110 to 130 MB each before they show anything; that is the runtime, not devdocs). What devdocs adds is kept small: a search reads the docs' `entries.tsv` with ripgrep and keeps only its hits, `anchors.json` is read one page at a time, the parsed entries of at most 60 000 entries stay cached, and closing the viewer, the index or the search list drops them.
- **The wrong version opens**: `:DevDocs list` shows what is installed;
  `import.all = true` keeps every version and switches per project. The
  detected version comes from the project files listed above.

## Changelog

| Version | Highlights |
|---|---|
| [0.4.0](https://github.com/hosua/devdocs.nvim/releases/tag/v0.4.0) | Doc index (`:DevDocs open`, `I` in the viewer): types and entries like devdocs.io's sidebar, with a live filter; `:DevDocs open` with no file opens the manager, whose `⏎` opens a doc's index (`⌫` returns) |
| [0.3.0](https://github.com/hosua/devdocs.nvim/releases/tag/v0.3.0) | LSP hover for your own names and a "nothing to document" popup for literals and locals; paginated viewer (`p`), `n`/`N`/`c`/`C` section and chapter jumps; help screens as aligned Key/Action tables |
| [0.2.0](https://github.com/hosua/devdocs.nvim/releases/tag/v0.2.0) | `:DevDocs list` grouped by language with bulk delete/prune; faster scoped lookups; `p` opens at the current section |
| [0.1.0](https://github.com/hosua/devdocs.nvim/releases/tag/v0.1.0) | First release: installer, converter, viewer, search picker, list manager, mirror, checkhealth |

See [CHANGELOG.md](CHANGELOG.md) for release history.

## Development

```
make test          # unit specs, headless, no dependencies
make integration   # installs from a file:// fixture under a throwaway XDG tree
make smoke         # tmux screen tests (need DEVDOCS_DATA with cpp + lua~5.4 installed)
make ts-test       # bun tests of the viewer app's pure code (opentui/*.test.ts)
make golden        # regenerate the converter fixtures after a deliberate change
make check         # stylua --check
```

The HTML → markdown converter is pure Lua and runs in a child `nvim
--headless` process, so a 40 MB doc converts in a few seconds without
touching the editor.

## Attribution

Documentation content comes from devdocs.io and its upstream projects under
their own licenses; the test fixtures include short excerpts of MDN (CC-BY-SA),
cppreference (CC-BY-SA) and Python (PSF) pages.
