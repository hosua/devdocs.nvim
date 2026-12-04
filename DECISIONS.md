# Decisions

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
