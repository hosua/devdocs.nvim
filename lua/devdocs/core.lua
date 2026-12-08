--- devdocs.core: the async, non-blocking API over store, index, search, rank and installer.
---
--- Everything the shared service (and the in-process fallback) can be asked is a METHOD here:
---
---   core.dispatch(method, args, cfg, reply, id)      reply(err, res)
---
--- `err` is `{ code, msg }` (codes: bad_request not_installed not_found busy cancelled timeout no_service
--- internal proto) or nil; `res` is plain data. `cfg` is the requester's config (config.wire()): data that
--- changes what a request returns, laid over this process's config for the request (config.scoped).
---
--- Rules for every handler (tests/spec/core_nonblocking_spec.lua enforces them):
--- * no `:wait()`, `vim.wait`, `uv.sleep`, no synchronous lock wait: a lock is tried once and answers busy;
--- * work that takes longer than a few milliseconds is chunked with vim.schedule (store.SLICE_MS) or runs
---   in a child process;
--- * results are plain data (no functions, no userdata), and a handler replies exactly once.
---
--- Callers do not use this module's tables directly: `devdocs.backend` is the frozen front (see there).
local config = require "devdocs.config"
local index = require "devdocs.index"
local installer = require "devdocs.installer"
local manifest = require "devdocs.manifest"
local paths = require "devdocs.paths"
local releases = require "devdocs.releases"
local search = require "devdocs.search"
local store = require "devdocs.store"

local uv = vim.uv

local M = {}

--- Bumped when a request or reply changes shape (a service refuses a client of another proto).
M.PROTO = 1
--- A page is never longer than this, whatever `max_page_kb` says.
M.CAP_BYTES = 4 * 1024 * 1024
--- Pages up to this size are cut exactly (the whole page is split into lines); bigger ones are cut in a
--- window starting at the anchor, so a 8 MB page never costs a whole-page split on the service's thread.
M.EXACT_BYTES = 1024 * 1024
--- A handler whose synchronous part takes longer than this counts in stats.slow.
M.SLOW_MS = 20

--- Set by the service host (S2): what `quit` does. Set by the host too: stats.mode ("service").
M.on_quit = nil
M.mode = "local"
--- The build string `hello` reports (the service host sets it).
M.build = nil

local stats = { handled = 0, slow = 0 }
local inflight = {} -- request id -> { cancel = fun()|nil, reply = fun(err, res) }
local listeners = {}
local events_hooked = false

--- @param code string
--- @param msg string|nil
--- @return { code: string, msg: string }
function M.err(code, msg)
  return { code = code, msg = msg or code }
end

-- ---------------------------------------------------------------- events

--- Install events for every subscriber: `fn({ topic = "install", event = "start"|"progress"|"done"|"error", job })`.
--- @param fn fun(ev: table)
--- @return fun() off
function M.on_event(fn)
  if not events_hooked then
    events_hooked = true
    installer.engine_on(function(event, job)
      for _, l in ipairs(vim.list_slice(listeners)) do
        pcall(l, { topic = "install", event = event, job = job })
      end
    end)
  end
  listeners[#listeners + 1] = fn
  return function()
    for i, l in ipairs(listeners) do
      if l == fn then
        table.remove(listeners, i)
        return
      end
    end
  end
end

-- ---------------------------------------------------------------- helpers

local function need_slug(args)
  if type(args.slug) ~= "string" or not paths.valid_slug(args.slug) then
    return nil, M.err("bad_request", "slug is missing or invalid")
  end
  if not store.is_installed(args.slug) then
    return nil, M.err("not_installed", ("%s is not installed"):format(args.slug))
  end
  return args.slug
end

local function slug_list(v)
  if type(v) ~= "table" then
    return nil
  end
  for _, s in ipairs(v) do
    if type(s) ~= "string" or not paths.valid_slug(s) then
      return nil
    end
  end
  return v
end

--- The "etag" of a doc's index data: its meta.json and entries.tsv stamps. A local source has no files of its
--- own to stamp, so its etag is its meta's mtime and size.
--- @param slug string
--- @return string
function M.etag(slug)
  if store.is_local(slug) then
    local m = store.meta(slug) or {}
    return ("local:%s:%s"):format(tostring(m.mtime), tostring(m.db_size))
  end
  return store.stamp(paths.meta_file(slug)) .. "|" .. store.stamp(paths.entries_file(slug))
end

--- The type-group name of an entry type: "" is "Other" (glossary.lua's rule).
local OTHER = "Other"
local function group_of(typ)
  return typ ~= "" and typ or OTHER
end

-- ---------------------------------------------------------------- methods

--- Each method is `function(args, reply, ctx)`; `ctx = { id, cfg, bind, on_cancel }`.
--- `ctx.bind(fn)` wraps a continuation so it runs with the requester's config again.
--- @type table<string, fun(args: table, reply: fun(err: table|nil, res: any), ctx: table)>
M.methods = {}
local methods = M.methods

function methods.hello(_, reply)
  reply(nil, { proto = M.PROTO, build = M.build or "local", pid = uv.os_getpid() })
end

function methods.docs_installed(_, reply)
  reply(nil, store.installed())
end

function methods.meta(args, reply)
  local slug, err = need_slug(args)
  if not slug then
    return reply(err)
  end
  reply(nil, args.full and store.meta_full(slug) or store.meta(slug))
end

function methods.manifest(args, reply)
  manifest.get(function(docs, err)
    if not docs then
      reply(M.err("internal", err or "no docs list"))
      return
    end
    reply(nil, { docs = docs, err = err })
  end, { force = args.force or nil })
end

function methods.releases(args, reply, ctx)
  local docs = args.docs
  if type(docs) ~= "table" then
    docs = manifest.cached() or {}
  end
  if not args.fetch then
    reply(nil, { dates = releases.cached_dates(docs) })
    return
  end
  releases.dates_for(docs, function() end, {
    settled = ctx.bind(function(map)
      reply(nil, { dates = map })
    end),
  })
end

--- The groups (entry types) of a doc and how many entries each has, in the order the index shows them
--- (glossary.lua's: meta types, then first seen, "Other" last). One chunked scan of entries.tsv.
function methods.groups(args, reply, ctx)
  local slug, err = need_slug(args)
  if not slug then
    return reply(err)
  end
  local meta = store.meta_full(slug) or {}
  local order, counts = {}, {}
  local function group(name)
    if not counts[name] then
      counts[name] = 0
      order[#order + 1] = name
    end
  end
  for _, t in ipairs(meta.types or {}) do
    if t.name and t.name ~= "" and t.name ~= OTHER then
      group(t.name)
    end
  end
  local total = 0
  store.scan_entries_async(
    slug,
    function(_, _, typ)
      local g = group_of(typ)
      group(g)
      counts[g] = counts[g] + 1
      total = total + 1
    end,
    ctx.bind(function(serr)
      if serr then
        return reply(M.err("internal", serr))
      end
      local groups, other = {}, nil
      for _, name in ipairs(order) do
        if name == OTHER then
          other = { name = name, count = counts[name] }
        else
          groups[#groups + 1] = { name = name, count = counts[name] }
        end
      end
      groups[#groups + 1] = other
      local version = meta.release
      if not version or version == "" then
        version = meta.doc_version or ""
      end
      reply(nil, {
        slug = slug,
        name = meta.name or slug,
        version = version,
        groups = groups,
        flat = #groups <= 1,
        total = total,
        etag = M.etag(slug),
      })
    end)
  )
end

--- A window of one group's entries: `{ slug, group, offset (0-based), limit }`. Stateless: the file is scanned
--- (chunked) for the group each time, nothing is kept. `stale` is true when `etag` is not the doc's now.
function methods.group_slice(args, reply, ctx)
  local slug, err = need_slug(args)
  if not slug then
    return reply(err)
  end
  if type(args.group) ~= "string" then
    return reply(M.err("bad_request", "group is missing"))
  end
  local offset = math.max(0, math.floor(tonumber(args.offset) or 0))
  local limit = math.max(0, math.floor(tonumber(args.limit) or 200))
  local seen, out = 0, {}
  store.scan_entries_async(
    slug,
    function(name, path, typ)
      if group_of(typ) == args.group then
        seen = seen + 1
        if seen > offset and #out < limit then
          out[#out + 1] = { name = name, path = path, type = typ }
        end
      end
    end,
    ctx.bind(function(serr)
      if serr then
        return reply(M.err("internal", serr))
      end
      local etag = M.etag(slug)
      reply(nil, {
        slug = slug,
        group = args.group,
        offset = offset,
        total = seen,
        entries = out,
        etag = etag,
        stale = (args.etag ~= nil and args.etag ~= etag) or nil,
      })
    end)
  )
end

function methods.anchors(args, reply, ctx)
  local slug, err = need_slug(args)
  if not slug then
    return reply(err)
  end
  if type(args.page) ~= "string" then
    return reply(M.err("bad_request", "page is missing"))
  end
  store.page_anchors_async(
    slug,
    args.page,
    ctx.bind(function(tbl, aerr)
      if not tbl then
        return reply(M.err("internal", aerr))
      end
      reply(nil, tbl)
    end)
  )
end

--- Byte offset of the start of line `n` (1-based) of `content`, by plain finds (no line table).
local function line_offset(content, n)
  local pos = 1
  for _ = 2, n do
    local nl = content:find("\n", pos, true)
    if not nl then
      return nil
    end
    pos = nl + 1
  end
  return pos
end

--- `text` cut at the last line break within `limit` bytes.
local function cut_at(text, limit)
  if #text <= limit then
    return text
  end
  local cut = text:sub(1, limit)
  local nl = cut:match ".*()\n"
  return nl and cut:sub(1, nl - 1) or cut
end

--- A page, or the slice an entry's fragment points at: `{ slug, path, lines, start, bytes, truncated }`.
--- `start` is the 1-based line of the page where `lines` begins; `bytes` the size of the whole text of the
--- page or section; `truncated` is "max_page_kb" (cfg limit) or "cap" (CAP_BYTES) when `lines` is cut.
function methods.page(args, reply, ctx)
  local slug, err = need_slug(args)
  if not slug then
    return reply(err)
  end
  if type(args.path) ~= "string" then
    return reply(M.err("bad_request", "path is missing"))
  end
  local page, frag = paths.split_fragment(args.path)
  local kb = config.get().view.max_page_kb
  local limit, why = M.CAP_BYTES, "cap"
  if kb and kb > 0 and kb * 1024 < M.CAP_BYTES then
    limit, why = kb * 1024, "max_page_kb"
  end
  local function finish(text, start, total)
    local truncated
    if #text > limit then
      text, truncated = cut_at(text, limit), why
    end
    reply(nil, {
      slug = slug,
      path = args.path,
      lines = index.split_page(text),
      start = start,
      bytes = total,
      truncated = truncated,
    })
  end
  store.read_file_async(
    paths.page_file(slug, page),
    ctx.bind(function(content)
      if not content then
        return reply(M.err("not_found", ("page %s of %s is not on disk (reinstall the doc)"):format(page, slug)))
      end
      if not frag or frag == "" or store.is_local(slug) then
        return finish(content, 1, #content)
      end
      store.page_anchors_async(
        slug,
        page,
        ctx.bind(function(anchors)
          local start = anchors and anchors[frag]
          if not start then
            return finish(content, 1, #content) -- unknown fragment: the whole page, as index.section does
          end
          if #content <= M.EXACT_BYTES then
            local lines = index.split_page(content)
            if not lines[start] then
              return finish(content, 1, #content)
            end
            local text = table.concat(index.cut_section(lines, start), "\n")
            return finish(text, start, #text)
          end
          -- a big page: cut a window from the anchor, never split the whole page
          local from = line_offset(content, start)
          if not from then
            return finish(content, 1, #content)
          end
          local rest = #content - from + 1
          local window = content:sub(from, from + limit + 4096)
          local lines = index.split_page(window)
          local cut = index.cut_section(lines, 1)
          local ended = false -- did the section end inside the window (a heading or term follows)?
          for i = #cut + 1, #lines do
            if lines[i]:match "%S" then
              ended = true
              break
            end
          end
          local slice = table.concat(cut, "\n")
          finish(slice, start, ended and #slice or rest)
        end)
      )
    end)
  )
end

--- Name hits (the find-as-you-type list): `{ query, slugs, limit }` -> list of hits.
function methods.entries(args, reply, ctx)
  local slugs = slug_list(args.slugs)
  if type(args.query) ~= "string" or not slugs then
    return reply(M.err("bad_request", "query or slugs are missing"))
  end
  local proc = search.entries_async(
    args.query,
    slugs,
    { limit = args.limit },
    ctx.bind(function(hits)
      reply(nil, hits)
    end)
  )
  if proc then
    ctx.on_cancel(function()
      pcall(proc.kill, proc, "sigterm")
    end)
  end
end

--- The symbol lookup: `{ cands, slugs, tiers, limit, min_score }` -> `{ hits, docs }`.
function methods.lookup(args, reply, ctx)
  local slugs = slug_list(args.slugs)
  if type(args.cands) ~= "table" or not slugs then
    return reply(M.err("bad_request", "cands or slugs are missing"))
  end
  local proc = search.lookup_async(
    args.cands,
    slugs,
    args.tiers,
    { limit = args.limit, min_score = args.min_score },
    ctx.bind(function(hits, docs)
      reply(nil, { hits = hits, docs = docs })
    end)
  )
  if proc then
    ctx.on_cancel(function()
      pcall(proc.kill, proc, "sigterm")
    end)
  end
end

--- Full-text search: ONE reply with every hit, sorted as search.grep sorts them. `opts.threads = 1` runs
--- `rg -j1` (a stable order for specs). Cancelable.
function methods.grep(args, reply, ctx)
  local slugs = slug_list(args.slugs)
  if type(args.query) ~= "string" or not slugs then
    return reply(M.err("bad_request", "query or slugs are missing"))
  end
  local opts = vim.tbl_extend("force", {}, type(args.opts) == "table" and args.opts or {})
  local proc = search.grep(
    args.query,
    slugs,
    opts,
    ctx.bind(function(hits, gerr)
      reply(nil, { hits = hits, err = gerr })
    end)
  )
  if proc then
    ctx.on_cancel(function()
      pcall(proc.kill, proc, "sigterm")
    end)
  end
end

--- install / update: `{ slugs, opts = { force }, docs }` -> `{ jobs = { {slug, ok, err, joined, busy} }, ok, failed }`.
--- The reply comes when every job settled. A slug that is already installing joins the running job; one that
--- another process holds the lock of is busy (a `busy` error when every failure is).
local function run_installs(args, reply, ctx, force)
  local slugs = slug_list(args.slugs)
  if not slugs then
    return reply(M.err("bad_request", "slugs are missing or invalid"))
  end
  local docs = type(args.docs) == "table" and args.docs or manifest.by_slug(manifest.cached() or {})
  local out = { jobs = {}, ok = 0, failed = 0 }
  local pending = #slugs
  if pending == 0 then
    return reply(nil, out)
  end
  local busy = 0
  for i, slug in ipairs(slugs) do
    local joined = installer.is_running(slug)
    installer.run(
      slug,
      { force = force, doc = docs[slug] },
      ctx.bind(function(ok, ierr)
        local is_busy = not ok and tostring(ierr):find "^already installing" ~= nil
        out.jobs[i] = { slug = slug, ok = ok, err = ierr, joined = joined or nil, busy = is_busy or nil }
        out[ok and "ok" or "failed"] = out[ok and "ok" or "failed"] + 1
        busy = busy + (is_busy and 1 or 0)
        pending = pending - 1
        if pending == 0 then
          if busy > 0 and busy == out.failed and out.ok == 0 then
            reply(M.err("busy", out.jobs[1].err or "busy"))
          else
            reply(nil, out)
          end
        end
      end)
    )
  end
end

function methods.install(args, reply, ctx)
  run_installs(args, reply, ctx, type(args.opts) == "table" and args.opts.force or nil)
end

--- update: `slugs`, or every installed doc the docs list has newer.
function methods.update(args, reply, ctx)
  if slug_list(args.slugs) and #args.slugs > 0 then
    return run_installs(args, reply, ctx, true)
  end
  manifest.get(
    ctx.bind(function(docs, merr)
      if not docs then
        return reply(M.err("internal", merr or "no docs list"))
      end
      run_installs({ slugs = installer.outdated(docs), docs = manifest.by_slug(docs) }, reply, ctx, true)
    end),
    { force = true }
  )
end

--- uninstall: `{ slugs }` -> `{ removed, errors = { "slug: reason" } }`.
function methods.uninstall(args, reply, ctx)
  local slugs = slug_list(args.slugs)
  if not slugs then
    return reply(M.err("bad_request", "slugs are missing or invalid"))
  end
  local removed, errors = 0, {}
  local function step(i)
    if i > #slugs then
      return reply(nil, { removed = removed, errors = errors })
    end
    installer.uninstall_async(
      slugs[i],
      ctx.bind(function(ok, uerr)
        if ok then
          removed = removed + 1
        else
          errors[#errors + 1] = ("%s: %s"):format(slugs[i], tostring(uerr))
        end
        step(i + 1)
      end)
    )
  end
  step(1)
end

--- subscribe: install events go to every subscriber through `core.on_event` (the host forwards them).
function methods.subscribe(args, reply)
  M.on_event(function() end) -- makes sure the installer's events are hooked
  reply(nil, { topics = type(args.topics) == "table" and args.topics or { "install" } })
end

--- release: drop the cached entries, names and decoded anchor pages (a window closed).
function methods.release(_, reply)
  store.release()
  reply(nil, {})
end

function methods.cancel(args, reply)
  reply(nil, { cancelled = M.cancel(args.id) })
end

function methods.stats(_, reply)
  local n = 0
  for _ in pairs(inflight) do
    n = n + 1
  end
  reply(nil, {
    mode = M.mode,
    pid = uv.os_getpid(),
    handled = stats.handled,
    slow = stats.slow,
    inflight = n,
    cached_entries = store.cached_entries(),
    installing = installer.is_busy(),
  })
end

function methods.quit(_, reply)
  if M.on_quit then
    vim.schedule(M.on_quit)
  end
  reply(nil, {})
end

--- Names of every method, sorted (the wire protocol's whole vocabulary).
--- @return string[]
function M.method_names()
  local names = vim.tbl_keys(methods)
  table.sort(names)
  return names
end

-- ---------------------------------------------------------------- dispatch

--- Abort request `id`: kill its process, reply `cancelled` to it.
--- @param id any
--- @return boolean cancelled false when it already finished
function M.cancel(id)
  local req = inflight[id]
  if not req then
    return false
  end
  inflight[id] = nil
  if req.cancel then
    req.cancel()
  end
  req.reply(M.err("cancelled", "cancelled"))
  return true
end

--- Run a method. `reply(err, res)` is called exactly once, on the main loop, and never before this function
--- returns... except for errors found at once, which reply from here: callers that need "never synchronous"
--- (the backend does) schedule it themselves.
--- @param method string
--- @param args table|nil
--- @param cfg table|nil config.wire() of the requester
--- @param reply fun(err: table|nil, res: any)
--- @param id any|nil request id (for cancel)
function M.dispatch(method, args, cfg, reply, id)
  local handler = methods[method]
  if not handler then
    return reply(M.err("bad_request", "unknown method " .. tostring(method)))
  end
  if args ~= nil and type(args) ~= "table" then
    return reply(M.err("bad_request", "args must be a table"))
  end
  args = args or {}
  local finished = false
  local req = { reply = nil }
  local function once(err, res)
    if finished then
      return
    end
    finished = true
    if id ~= nil then
      inflight[id] = nil
    end
    reply(err, res)
  end
  req.reply = once
  if id ~= nil then
    inflight[id] = req
  end
  local ctx = {
    id = id,
    cfg = cfg,
    bind = function(fn)
      return function(...)
        local packed = vim.F.pack_len(...)
        local ok, e = pcall(config.scoped, cfg, function()
          return fn(vim.F.unpack_len(packed))
        end)
        if not ok then
          once(M.err("internal", tostring(e)))
        end
      end
    end,
    on_cancel = function(fn)
      req.cancel = fn
    end,
  }
  stats.handled = stats.handled + 1
  local t0 = uv.hrtime()
  local ok, e = pcall(config.scoped, cfg, function()
    handler(args, once, ctx)
  end)
  if (uv.hrtime() - t0) / 1e6 > M.SLOW_MS then
    stats.slow = stats.slow + 1
  end
  if not ok then
    once(M.err("internal", tostring(e)))
  end
end

return M
