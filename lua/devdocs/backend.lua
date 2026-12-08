--- devdocs.backend: the ONE way the UI asks for data. FROZEN (the service client, the service host and the
--- UI port are written against exactly this).
---
---   backend.request(method, args, cfg, opts, cb) -> id
---   backend.call(method, args, cb, opts) -> id          same, with `cfg = config.wire()` filled in
---   backend.cancel(id) -> boolean
---   backend.on_event(fn) -> off                         install events (`{ topic, event, job }`)
---
--- * `cb(err, res)` is ALWAYS called later on the main loop (never from inside `request`), exactly once.
---   `err` is `{ code, msg }` or nil; `res` is plain data, normalised the way msgpack would hand it over
---   (`vim.NIL` for a nil in an array, no functions, integer keys as integers), so the in-process backend
---   and the service return identical shapes.
--- * `opts = { deadline_ms? }`: when no answer arrived in time `cb` gets `{ code = "timeout" }` (a late answer
---   is dropped). Defaults: M.DEADLINE_MS.
--- * Nothing here waits: no `:wait()`, no `vim.wait`, no `rpcrequest`.
---
--- A backend is a table `{ name, request(method, args, cfg, opts, cb) -> id, cancel(id) -> boolean,
--- on_event(fn) -> off }`. `backend.get()` is the active one: the in-process `backend.local` until the service
--- client (lua/devdocs/svc) installs itself with `backend.use`.
---
--- METHODS (args -> res; every `slug` is an installed doc unless said otherwise):
---   hello           {proto?, build?}                      -> {proto, build, pid}
---   docs_installed  {}                                    -> string[]  (sorted slugs, local sources included)
---   meta            {slug, full?}                         -> meta table (`types` only with full)
---   manifest        {force?}                              -> {docs, err?}   err: a warning (stale list)
---   releases        {docs?, fetch?}                       -> {dates}   fetch: wait for the network refresh
---   groups          {slug}                                -> {slug, name, version, flat, total, etag,
---                                                              groups = {{name, count}}}
---   group_slice     {slug, group, offset?, limit?, etag?} -> {slug, group, offset, total, etag, stale?,
---                                                              entries = {{name, path, type}}}
---   anchors         {slug, page}                          -> {fragment = line}  ({} when none)
---   page            {slug, path}                          -> {slug, path, lines, start, bytes, truncated?}
---   entries         {query, slugs, limit?}                -> hits  (find-as-you-type name hits)
---   lookup          {cands, slugs, tiers?, limit?, min_score?} -> {hits, docs}
---   grep            {query, slugs, opts?}                 -> {hits, err?}  (ONE reply, sorted)
---   install         {slugs, opts? = {force}, docs?}       -> {jobs = {{slug, ok, err?, joined?, busy?}}, ok, failed}
---   update          {slugs?}                              -> same as install (no slugs: every outdated doc)
---   uninstall       {slugs}                               -> {removed, errors}
---   subscribe       {topics?}                             -> {topics}
---   release         {}                                    -> {}
---   cancel          {id}                                  -> {cancelled}
---   stats           {}                                    -> {mode, pid, handled, slow, inflight, ...}
---   quit            {}                                    -> {}
--- `cfg` is `config.wire()`: sources, max_page_kb, search.rg / max_results, install.* (data only).
--- Error codes: bad_request not_installed not_found busy cancelled timeout no_service internal proto.
local M = {}

--- Client-side deadlines (ms) by method; `default` for the rest.
M.DEADLINE_MS = {
  default = 2000,
  grep = 30000,
  manifest = 60000,
  releases = 60000,
  install = 600000,
  update = 600000,
  uninstall = 60000,
}

local seq = 0
local current

--- @return integer
function M.next_id()
  seq = seq + 1
  return seq
end

--- @param code string
--- @param msg string|nil
--- @return { code: string, msg: string }
function M.err(code, msg)
  return { code = code, msg = msg or code }
end

--- A value as msgpack hands it over: encode, then decode. Same shapes in every mode.
--- @param x any
--- @return any normalised
--- @return string|nil err
function M.normalize(x)
  if x == nil then
    return nil
  end
  local ok, res = pcall(function()
    return vim.mpack.decode(vim.mpack.encode(x))
  end)
  if not ok then
    return nil, tostring(res)
  end
  return res
end

--- @param method string
--- @param opts { deadline_ms?: integer }|nil
--- @return integer ms
function M.deadline_for(method, opts)
  return (opts and opts.deadline_ms) or M.DEADLINE_MS[method] or M.DEADLINE_MS.default
end

--- `cb` wrapped so it runs once and the timer of the deadline is stopped; a late answer is dropped. On the
--- deadline `on_timeout()` runs (the service client uses it to count a stuck service) and `cb` gets `timeout`.
--- @param cb fun(err: table|nil, res: any)
--- @param deadline_ms integer
--- @param on_timeout fun()|nil
--- @return fun(err: table|nil, res: any) guarded
function M.guard(cb, deadline_ms, on_timeout)
  local done = false
  local timer = vim.uv.new_timer()
  local function finish(err, res)
    if done then
      return
    end
    done = true
    if timer then
      timer:stop()
      timer:close()
      timer = nil
    end
    cb(err, res)
  end
  timer:start(
    deadline_ms,
    0,
    vim.schedule_wrap(function()
      if done then
        return
      end
      if on_timeout then
        pcall(on_timeout)
      end
      finish(M.err("timeout", ("no answer in %d ms"):format(deadline_ms)))
    end)
  )
  return finish
end

--- @return table backend the active one
function M.get()
  return current or M["local"]
end

--- Install another backend (the service client). `nil` goes back to the in-process one.
--- @param b table|nil
function M.use(b)
  current = b
end

--- @param method string
--- @param args table|nil
--- @param cfg table|nil
--- @param opts { deadline_ms?: integer }|nil
--- @param cb fun(err: table|nil, res: any)
--- @return integer id
function M.request(method, args, cfg, opts, cb)
  return M.get().request(method, args, cfg, opts, cb)
end

--- request with this Neovim's config.wire().
--- @param method string
--- @param args table|nil
--- @param cb fun(err: table|nil, res: any)
--- @param opts { deadline_ms?: integer }|nil
--- @return integer id
function M.call(method, args, cb, opts)
  return M.request(method, args, require("devdocs.config").wire(), opts, cb)
end

--- @param id integer
--- @return boolean
function M.cancel(id)
  return M.get().cancel(id)
end

--- @param fn fun(ev: table)
--- @return fun() off
function M.on_event(fn)
  return M.get().on_event(fn)
end

setmetatable(M, {
  __index = function(t, k)
    if k == "local" then
      local b = require "devdocs.backend.local"
      rawset(t, "local", b)
      return b
    end
  end,
})

return M
