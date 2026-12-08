# Decisions

## 2026-12-08: async core and backend (feat/svc-core, package S1 of the shared service)

Context: one devdocs service for every Neovim needs an API that never blocks the thread that serves other
clients. The UI still runs on OpenTUI in this change; nothing in `lua/devdocs/ui/` moved.

- **`devdocs.backend` is the front, `devdocs.core` the implementation.** Every request is
  `backend.request(method, args, cfg, opts, cb)` with `cb(err, res)` called later, once. `backend.local` calls core in
  this process; results go through msgpack (`backend.normalize`) so the shapes are the ones a service sends. The
  method table is in the header of `backend.lua`.
- **Blocking names stay, as wrappers.** `search.entries/lookup`, `installer.disk_usage/uninstall`, `lock.wait/with`
  and `store.update_state` keep working for the UI; they wait through `devdocs.sync`, the only module allowed to
  block, and only on lines ending `-- client-only`. A lint spec follows `require`s from core and fails on any
  `:wait(`, `vim.wait`, `uv.sleep`, `lock.wait` or window call; a run-time spec traps them while every method runs.
- **Locks: try once.** `lock.try_with` and `store.update_state_try` answer `busy`; `store.update_state_async`
  retries on a timer. The installer's state writes use it.
- **Chunks yield with `vim.defer_fn(fn, 0)`, not `vim.schedule`.** A self-rescheduling `vim.schedule` chain is drained
  from one queue without a libuv poll: a 5 ms timer saw an 85 ms gap across 47 two-millisecond slices; with a 0 ms
  timer between slices it is 7 ms. This holds for any service work.
- **`anchors.idx`** (page -> byte range in anchors.json) is built lazily by a worker for files over 1 MiB; until it
  exists a worker slices the page. No migration of installed docs. A page written as `[]` (no anchors) is not listed.
- **Caches are stamped.** `meta.json`, `state.json`, the docs list, the releases cache and the installed list carry
  the file's mtime (ns) and size and are re-read when it differs: a write by another Neovim or the service shows at
  the next call. Local sources (config `sources`) are never cached in the installed list or meta: they belong to the
  caller's config.
- **Per-request config.** `config.wire()` (sources, max_page_kb, search.rg/max_results, install.*) is sent with every
  request and laid over the config for its synchronous part (`config.scoped`); jobs keep `job.cfg`.
- **Startup stays local.** `setup()`'s delayed `sync()` and the FileType check read disk and install in this process
  through `installer`, as before; a spec fails if they ask the backend. New config: `service.mode` ("always" |
  "never"), `service.idle_ms` (30000); S2 uses them.
- **Presence** (`devdocs.presence`): flock files in a directory the caller names. Kept because the service needs to know
  when the last window closed; not a policy: the `auto` mode for a lone nvim is not the default.
- **Known limit.** `page` for a fragment in a page over 1 MiB cuts a window from the anchor, so fence state at the start
  is assumed "outside"; pages up to 1 MiB are cut exactly like `index.section`. Docs from `sources` rank through
  `rank.lookup` over tables, unchunked.

## 2026-12-08: memory, round 3 (perf/memory-3)

Context: after round 2 the viewer over five docsets still kept +39 to +57 MiB after close and grew 3.4 to 9 MiB
per open; the app held 148 MiB of anonymous memory for openjdk's index.

- **`:DevDocs open <doc> <name>` was the 27 MiB in Neovim, not the viewer.** It ranked the name over
  `index.sources`, which parses the whole doc into entry tables and normalized names (openjdk: 50k of each).
  `search.lookup` is the same ranking over ripgrep'd lines of entries.tsv (what `search.entries` already did for
  the find window, now with several candidates, the tier bonus and `min_score`); symbol lookups use it too. A spec
  compares it with `rank.lookup(index.sources(...))` hit for hit. Docs of config `sources` (no entries.tsv) and a
  box without ripgrep keep the tables. Neovim after one open of openjdk: +26.9 -> +3.0 MiB after close.
- **`index.entry_for_path` reads no entry tables** (`store.find_entry`: plain finds in the tsv text).
- **The app builds the viewer's index.** Lua sends `{ slug, name, source = { entries, meta, open } }` (two file
  names and the page); `opentui/doc_index.ts` reads them and groups like the glossary (a spec writes the
  glossary's tree for fixture docs to `tests/fixtures/doc_index/cases.json`, and `bun test` compares). Entries
  are offsets into the text, not a table per entry. A local source has no files, so it sends the text of an
  entries.tsv. A followed doc's `page.doc` is the same small record, so the history no longer holds a tree per doc.
  No core change was needed: an app is a `.tsx` file that can read files; `args` carry the paths.
- **Big docs have lazy groups.** Above 3000 entries (openjdk: 50k, 4900 groups) the tree has the groups and the
  leaves of the group that holds the page; the others are made on the tree's `expand` event, and `]`, `[` and the
  cursor follow load the group they land in. The tree's `/` and `j`/`k` only ever walked the open groups, so only
  `zR` differs (it opens what is loaded, as in any lazy tree). Docs up to 3000 entries are unchanged.
- **Numbers** (memprobe, whole tree over the baseline, 3 runs x 5 iterations): viewer over five docsets peak
  +258..265 -> +191..195 MiB, after close +40.7..60.9 -> +3.7..5.4, growth +3.8..9.4 -> -0.07..+0.04 per open;
  the app's anon at peak 135.8..143.6 -> 117.3..122.9 MiB. The tour is unchanged (peak +178..190, after close
  +25..27): its Neovim side is the first iteration (find +11 MiB, the index list +7), not growth.
- **Not done, and why.** A page of 256 KB costs the app +25 MiB settled and +40 at peak (openjdk's `Arrays`, java
  code blocks), 12 MiB of it already at 32 KB: that is MdView and its highlighter, in the core. The index list
  window (`ui/index.lua`, a `ui.list` with a preview) still builds the glossary in Lua tables for ansible's 11k
  entries; making it an app too is a larger change.

## 2026-12-08: memory, round 2 (perf/memory-2)

Context: after round 1 the Neovim server still held +30 to +60 MiB over its baseline after every window was
closed, with a Lua heap that had grown only 8 -> 11 MiB.

- **`store.meta` keeps a meta.json without its `types`.** 97% of a meta.json is that array (2.7 of 2.75 MB over
  832 docs). `store.installed()` decodes every meta.json to find the installed docs and cached the lot: +8.4 MiB
  of Lua heap for the session. Only `glossary.build` reads `types`; it takes `store.meta_full(slug)`, which reads
  the file and caches nothing. After close (memprobe, 3 runs x 5 iterations, whole tree over the baseline), with the core's trim: manager 41.6 -> 19.1 MiB, lookup 38.7 -> 15.7, find 23.0 -> 12.4, the tour 47.5 -> 26.1, viewer over five docsets 86.4 -> 56.7.
- **`store.release()` flushes LuaJIT's traces first.** A compiled trace holds the tables a hot loop was recorded
  on as GC constants: a dropped 50k-entry index (+11 to +17 MiB) stayed alive through any number of full
  collections. Reproduced with a 20-line script (a loop grouping 50k tables by type), freed by `jit.flush()`.
  The core does the same, 300 ms after a window closes, for every plugin (opentui.nvim `heap.lua`).
- **The viewer's index is built from one scan of `entries.tsv`** (`store.scan_entries`): per-type arrays of names
  and paths instead of an entry table per line, a glossary and a lowercased copy of every name. openjdk's 50k
  entries: 56 -> 42 MiB allocated, 17 MiB less kept. The tree is the same (a spec compares it with the old builder).
  Glossary groups no longer hold `lower`; a weak table beside the tree builds it on the first filter.
- **`view.max_page_kb` stays 256.** With the core's virtualised MdView the 4.8 MB `info_v2` page peaks (whole
  tree, 3 runs x 2 iterations) at +164.3 MiB with 256, +177.6 with 1024, +243.2 with 0. The app process alone:
  141, 146, 205 MiB. 1024 buys nothing the reader sees in the first 256 KB and costs 13 MiB.
- **Not done, and why.** Neovim's LuaJIT allocator keeps what a window's index built even when the Lua heap is
  1 MiB live: a bare `nvim -l` that builds and drops three docs' indexes (openjdk, ansible, bash) three times
  keeps +17 to +20 MiB of anonymous memory with JIT on, +4.5 with `jit.off()`; `malloc_trim`, full collections,
  `jit.flush()` and a lower GC pause do not return it. The only cure on this side is not to build big tables in
  Neovim (the app could read `entries.tsv` itself: a TypeScript port of the grouping, next).

## 2026-12-07: memory (perf/viewer-memory)

Context: a viewer process of the OpenTUI app reached 1.37 GB; paging through ansible's docs gave 860 MB, a name
search took nvim to 400 MB (and kept it), a full-text search for `map` to 3.3 GB.

- **A page is drawn at most `view.max_page_kb` (256).** Drawing costs about 150 bytes per byte of markdown in the
  core's MdView, so ansible's 2.4 MB module index took 600 MB. The page is cut in Lua (`app_viewer.limit`) at a line,
  an open fence is closed, and a note says so and names `e` (the whole page in a buffer). 0 turns it off.
- **Entry-name search is a ripgrep over `entries.tsv`, not a cache of every doc.** Hits are scored as the lines
  arrive and only the best `limit` are kept. A query under 7 bytes can only score through a name that contains it
  (the fuzzy tier tops out at 19 for 6 characters, min_score is 20), so it searches for the substring; longer ones
  for the characters in order. Checked against `rank.lookup` over 244 docs: same scores. Docs without an
  `entries.tsv` (local sources) and a machine without ripgrep take the one-doc-at-a-time path.
- **anchors.json is read one page at a time.** The page's key is found in the raw text (`vim.json.encode(page)..":{"`,
  the encoder that wrote it) and only that object is decoded; the last 16 pages stay. `store.anchors(slug)` still
  returns the whole table for tools and tests but caches nothing.
- **Per-doc caches are bounded and released.** `store.entries/names` are an LRU of 60 000 entries (about 30 MB);
  `store.release()` runs when the viewer, the index list or the search list closes. meta, the installed list and
  state stay (small, asked for on every buffer).
- **The viewer app history is bounded by size too** (4M characters, the page just left always stays) and the app
  collects garbage 400 ms after a page change, and every 5 changes while keys keep arriving.
- **Not done here (the core's):** a trivial `opentui-nvim app` is 111 to 122 MB and a list host 118 to 121 MB, so a
  window cannot be under 100 MB whatever devdocs does; MdView builds a renderable per block for the whole page
  (virtualising it would remove the need for the page cut); an app does not return its heap to the OS after a page
  is closed.

## 2026-12-05: MdView active and renderBlock (feature/mdview-active)

- **Lua tells the app what the core can do.** `app_viewer.core_flags(ui.features)` goes in `args.core`
  (`active`, `render_block`); the app cannot read `ui.features` itself. The frame tests override it, so the same
  goldens prove both paths: the older core's frames equal the new core's.
- **`active = focus === "page"` replaces the 100 hidden keys** when the core has `mdview_active`: the page binds
  nothing and lists nothing while the index has the keyboard (rule 07). `PAGE_KEYS` and its drift test stay for older cores.
- **A pair is a block, not columns of text.** With `mdview_render_block` `layout()` writes
  a five-backtick fence `devdocs-pair <lang> <example lines>` holding the example's and then the output's lines, and
  `pair.ts` (the `renderBlock`) draws a row: the example as a `CodeRenderable` with the viewer's syntax style and
  tree-sitter client, the separator in the border token, the output. Layout and hidden/stacked counts are the same.
  Where the host has no tree-sitter parser (the live config here), the core draws its own code blocks in one colour
  too, so the live check is "same colours as the block next to it", not "several colours".

## 2026-12-05: local sources and the viewer on the core (feature/local-source-viewer)

Context: PLAN-core-additions.md section 9 and design/docs/plugins/devdocs.md ("Viewer").

- **A local source is a doc, not a new kind of thing.** `local_source.lua` answers `store.meta`,
  `store.installed`, `store.entries` and `paths.pages_dir/page_file/page_from_file` for a slug ending in
  `~local`, so search, ripgrep, the manager, the index and the viewer need no second code path. Installs,
  updates, `prune` and `health` use `store.managed()` (installed only); `installer.install/uninstall`
  refuse a local slug and never delete its folder.
- **`detect_local_docs` is off by default.** A plugin on the runtimepath that ships docs/api would change
  every list (and every frame snapshot) on a machine that did not ask for it. `sources` is the opt-in.
- **`o` has two meanings on purpose.** On a DevDocs page it opens the browser; a local page has no web page,
  so `o` is the output toggle there (listed only while a pair is hidden or stacked). No clash, so no new key.
- **The layout runs in the app, not in Lua.** `opentui/layout.ts` lays example/output pairs out at the page
  width, so a resize or `o` needs no round trip and the frame tests need no handler. Side by side is one
  `text` block, so that block has no syntax colours on a core without `renderBlock` (see the wave F entry below).
- **The pane that is not focused is silenced by shadowing on an older core.** While the index has the keyboard
  the page gets every key it reacts to as a hidden no-op plugin key (`PAGE_KEYS`); the drift test against the
  core's sources stays for that. A core with `mdview_active` gets `active = false` instead (wave F entry below).
- **`y` asks when a page has several code blocks.** MdView has no cursor, so there is no "block under the
  cursor"; one block is copied, several go to `vim.ui.select`.
- **Fixed rule, one cell of margin.** A fenced block loses `FENCE_INSET` (2) cells on top of the page padding;
  measured against the binary, 1 fits only because the scrollbar overlays the last column.
- **Popup fallback tests** (`fallback_spec`) fail headless against core main as well as before this branch
  (the popup window needs a UI); not touched here.

## 2026-12-04: devdocs windows on the OpenTUI core (feature/ui-on-core)

Context: design/docs/plugins/devdocs.md moves search, the manager, the glossary and the viewer
onto opentui.nvim's widgets. The shared-service part of that document stays deferred.

- **The core is optional, the original windows stay.** `lua/devdocs/ui/core.lua` is the one place
  that requires `opentui.ui`. It answers only when opentui.nvim is installed and its
  `ui.features` has every field devdocs' specs use (`core.REQUIRED`), so an older build means the
  original window, not an "unknown field" error at open time. `ui.backend = "auto"|"core"|"legacy"`
  (default auto). Without the core: telescope search or the quickfix list, `ui/list.lua`, the
  viewer's own index mode. They are not deleted: devdocs.nvim works without a private plugin.
- **Search is an input and then a list, not one live window.** The core's `/` is a vim-style jump,
  not a filter (opentui DECISIONS 2026-12-03), so a window holding every entry of every doc with a
  live query line (the mockup) is not buildable yet. `<leader>df` asks for the query (`ui.input`,
  prefilled with `@doc ` from the viewer's `s`), lists the hits grouped by doc with the entry text in
  the preview pane, and offers `f` for a new query and `t` for the full text (ripgrep) of the pages.
  A request for a query-fed list is in the report.
- **One table row per doc in the manager, not one per language.** `ui.table` has no folding, and a
  language row with versions below it was a tree. Rows are sorted installed/busy first, then the
  docs this project suggests (`detect.missing_docs`), then the rest; `s` sorts by column. The old
  manager's prune (`D`, `gD`), `X`, filter and plan menu are replaced by marks, one danger confirm
  and `:DevDocs prune`. `U` updates every outdated doc.
- **`d` confirms by itself.** The core's danger confirm names one row; with marks the question must
  name every doc and the disk it frees, so the key sets `confirm = false` and the action opens a
  `ui.confirm` (danger, default No) built from `selection.confirm_message`.
- **Marks survive a redraw by reading `handle.norm.marked`.** `set_rows` replaces the rows; the marks
  are the core's, so the manager copies them onto the new rows. This reads a field of the handle
  that is not documented (request in the report).
- **Installs are untouched.** The manager calls `installer.install_many`, so the `install.<slug>`
  flock from feature/atomic-state decides who installs. A refusal ("already installing <slug>
  (locked by another Neovim (pid N))") is a warn toast and the row reads `failed: already installing…`.
  Progress events are coalesced to one redraw per 150 ms.
- **The viewer is not moved.** `MdView` lives in `ts/src/cmd/mdview.tsx` and is not exported from
  `opentui-nvim`; it has no link, history or key-table hook. Reaching into the core's `cmd/` folder
  from a plugin app would break with any core refactor, so the page viewer stays as it is and the
  report lists what the core needs to export. The glossary, which the viewer showed as a mode, is a
  `ui.list` now; `viewer.open_index` hands over to it when the core is there.
- **Tests never reach the owner's data or the network.** Docs are two fixtures
  (`tests/fixtures/cdn.lua`) served from a `file://` CDN into a throwaway data dir. `run.lua` turns
  the core off for every spec; a spec of the core's windows calls `support.use_core()`.

## 2026-12-03: cross-instance locking and atomic state (feature/atomic-state)

Context: several Neovim instances share one `data_dir`. Before this change two of
them could lose each other's `state.json` / `projects.json` update, and both could
download the same doc at once.

- **Lock primitive: `flock(2)` through LuaJIT's ffi, with an atomic `mkdir` fallback.**
  `flock` is released by the kernel when the process dies, so there is no stale lock
  to recover, and a later service that also `flock`s the same files interoperates.
  libuv has no flock, but `vim.uv.fs_open` returns a real, close-on-exec fd that
  `ffi.C.flock` accepts. Where ffi, the symbol or the file system lock is missing
  (Windows, PUC Lua, some network mounts) `lua/devdocs/lock.lua` takes
  `locks/<name>.d/` with `mkdir` and writes the owner's pid; a directory whose pid
  is dead is renamed aside (one taker wins) and replaced. The two modes do not
  exclude each other, so every instance on one data_dir must use the same mode,
  which holds for one machine and one Neovim build.
- **Lock files live in `<data_dir>/locks/`**, one per name, instead of a single
  `<data_dir>/install.lock`. `state` guards read-modify-write of `state.json` and
  `projects.json`; `install.<slug>` guards one install, update or removal of a doc.
  A single global install lock would make an install of `css` in one editor refuse
  an unrelated install of `python` in another, and would make every `push_recent`
  wait behind a minutes-long download. The service PR should take the same
  `install.<slug>` locks (or the global one, if it prefers) while it installs.
- **State locks wait (up to 5 s, polling), install locks do not.** A state update
  holds its lock for microseconds. A second install of a slug reports
  `already installing <slug> (locked by another Neovim (pid N))` and downloads
  nothing; if the doc appeared while the job was queued it reports success.
- **Locks are re-entrant inside one process** (flock on a second fd of the same
  file would deadlock against ourselves).
- **Atomic writes:** `store.write_file` is the only writer of `state.json`,
  `projects.json`, `manifest.json`, the release caches and `meta.json`: temp file
  in the same directory, `fs_write` loop (errors and short writes handled), rename,
  temp file removed on any failure. No `fsync`: the rename protects against a
  crashed editor, and state is rebuildable; a power cut can still lose the last write.
- **projects.json merges on save** under the state lock (our records win over what
  another instance wrote; roots this session dropped as stale are not resurrected;
  `forget` replaces the file).

## Manager restore: filter, version rows, install all (feature/manager-restore)

- `/` filter: `search = "filter"` on the search results and the glossary (lists) when `ui.features.search_filter`, else jump. The manager is a `ui.table`, and the core's table accepts a boolean `search` only (pane.lua), so it keeps jump until the core has `table_search_filter`; `core.search_mode(ui, "table")` switches on that flag.
- Version rows: a doc with two or more installed versions becomes a parent (`group:<base>`) whose children are all its listed versions; keys on a child act on that version, on the parent on all of them. Needs `table_tree`; without it the list is flat as before.
- `A`: one danger confirm with the count and total size (default: cancel).
- `V` range marking: the core has no range marks, so it is not built.
