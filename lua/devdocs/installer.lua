--- Installer: download a doc, convert it in a child nvim, and move it into
--- place atomically. A bounded queue (install.max_jobs) drives install-all;
--- listeners receive progress events for the UI and the statusline.
---
--- Stages of one job: queued -> download -> extract -> convert -> done | error.
--- Everything runs in the background (vim.system); callbacks are scheduled.
--- A failed download from the CDN retries with exponential backoff on 429
--- and 5xx, which is what the public mirror answers when hammered.
local config = require "devdocs.config"
local fetch = require "devdocs.fetch"
local paths = require "devdocs.paths"
local store = require "devdocs.store"

local M = {}

--- @class DevDocsJob
--- @field slug string
--- @field stage "queued"|"download"|"extract"|"convert"|"done"|"error"
--- @field progress number 0..1
--- @field err string|nil
--- @field attempt integer
--- @field doc DevDocsDoc|nil manifest entry, when known
--- @field started_at integer
--- @field callbacks fun(ok: boolean, err: string|nil)[]

--- @type table<string, DevDocsJob>
M.jobs = {}
--- @type string[]
M.queue = {}
M.active = 0
M.listeners = {}

M.MAX_ATTEMPTS = 4
--- Seconds to wait before attempt n (1-based): 2, 4, 8, 16 ... capped.
--- @param attempt integer
--- @return integer
function M.backoff(attempt)
  return math.min(60, 2 ^ attempt)
end

--- Listen to the jobs THIS Neovim asked for, wherever they run (in-process or in the shared service):
--- `fn(event, job)` with event "start"|"progress"|"done"|"error". The client side lives in svc/install.lua.
--- @param fn fun(event: "start"|"progress"|"done"|"error", job: DevDocsJob)
function M.on(fn)
  require("devdocs.svc.install").on(fn)
end

--- @param fn function
function M.off(fn)
  require("devdocs.svc.install").off(fn)
end

--- The engine's own listeners (the jobs this process runs itself): core.on_event forwards them.
--- @param fn fun(event: string, job: DevDocsJob)
function M.engine_on(fn)
  M.listeners[#M.listeners + 1] = fn
end

--- A copy of a job that is plain data: no callbacks, no config (functions), no lock handle.
local function snapshot_of(job)
  local out = {}
  for k, v in pairs(job) do
    if k ~= "callbacks" and k ~= "cfg" and k ~= "lock" then
      out[k] = vim.deepcopy(v)
    end
  end
  return out
end

local function emit(event, job)
  local snapshot = snapshot_of(job)
  vim.schedule(function()
    for _, l in ipairs(M.listeners) do
      pcall(l, event, snapshot)
    end
  end)
end

-- ---------------------------------------------------------------- pure planning

--- Decide what to do for each slug. `installed` maps slug -> meta (or nil).
--- @param slugs string[]
--- @param docs table<string, DevDocsDoc> manifest by slug
--- @param installed table<string, table|nil>
--- @param opts { force?: boolean, update?: boolean }|nil
--- @return { slug: string, action: "install"|"update"|"skip"|"unknown" }[]
function M.plan(slugs, docs, installed, opts)
  opts = opts or {}
  local out = {}
  for _, slug in ipairs(slugs) do
    local doc, meta = docs[slug], installed[slug]
    local action
    if not doc then
      action = "unknown"
    elseif not meta or opts.force then
      action = "install"
    elseif (opts.update or opts.update == nil) and M.is_outdated(meta, doc) then
      action = "update"
    else
      action = "skip"
    end
    out[#out + 1] = { slug = slug, action = action }
  end
  return out
end

--- @param meta table installed meta.json
--- @param doc DevDocsDoc manifest entry
--- @return boolean
function M.is_outdated(meta, doc)
  return type(meta.mtime) == "number" and type(doc.mtime) == "number" and doc.mtime > meta.mtime
end

--- Installed slugs whose manifest entry is newer.
--- @param docs DevDocsDoc[]
--- @return string[]
function M.outdated(docs)
  local by_slug = require("devdocs.manifest").by_slug(docs)
  local out = {}
  for _, slug in ipairs(store.managed()) do
    local meta, doc = store.meta(slug), by_slug[slug]
    if meta and doc and M.is_outdated(meta, doc) then
      out[#out + 1] = slug
    end
  end
  return out
end

-- ---------------------------------------------------------------- the pipeline

local pump

--- Drop the cross-instance lock of this slug (no-op when the job holds none).
local function unlock(job)
  if job.lock then
    require("devdocs.lock").release(job.lock)
    job.lock = nil
  end
end

local function finish(job, ok, err)
  unlock(job)
  job.stage = ok and "done" or "error"
  job.err = err
  job.progress = ok and 1 or job.progress
  M.active = math.max(0, M.active - 1)
  emit(job.stage, job)
  local cbs = job.callbacks
  job.callbacks = {}
  vim.schedule(function()
    for _, cb in ipairs(cbs) do
      pcall(cb, ok, err)
    end
  end)
  -- keep done/error jobs visible for the UI until the next start of the same slug
  pump()
end

--- Staging dirs `tmp/<slug>.<pid>` of a worker that died (kill -9 leaves them). Called with the slug's lock
--- held: nobody else is installing this slug, so every other pid's dir of it is stale.
local function sweep_tmp(slug)
  local dir = vim.fs.dirname(paths.tmp_dir(slug))
  local mine = vim.fs.basename(paths.tmp_dir(slug))
  local h = vim.uv.fs_scandir(dir)
  while h do
    local name = vim.uv.fs_scandir_next(h)
    if not name then
      break
    end
    if name ~= mine and name:find("^" .. vim.pesc(slug) .. "%.%d+$") then
      vim.fn.delete(dir .. "/" .. name, "rf")
    end
  end
end

local function cleanup_tmp(tmp)
  if tmp and vim.uv.fs_stat(tmp) then
    vim.fn.delete(tmp, "rf")
  end
end

-- curl exit codes worth a retry: resolve, connect, timeout, ssl connect, recv, send
local TRANSIENT_CURL = { [6] = true, [7] = true, [28] = true, [35] = true, [52] = true, [55] = true, [56] = true }

local function transient(res)
  return res.status == 429 or res.status >= 500 or TRANSIENT_CURL[res.code or 0] == true
end

local function fail(job, tmp, err, res)
  cleanup_tmp(tmp)
  if res and transient(res) and job.attempt < M.MAX_ATTEMPTS then
    unlock(job) -- re-taken when the retry starts
    local delay = M.backoff(job.attempt)
    job.attempt = job.attempt + 1
    job.stage = "queued"
    job.err = ("%s (retrying in %ds)"):format(err, delay)
    M.active = math.max(0, M.active - 1)
    emit("progress", job)
    vim.defer_fn(function()
      table.insert(M.queue, 1, job.slug)
      pump()
    end, delay * 1000)
    return
  end
  finish(job, false, err)
end

local function set_stage(job, stage, progress)
  job.stage = stage
  job.progress = progress
  emit("progress", job)
end

--- Move the converted tree into docs/<slug>, replacing any previous install, then mark it enabled.
--- The state update waits for its lock on a timer (store.update_state_async), not by sleeping.
--- `cb(ok, err)` once the doc is in place and the state is written.
local function commit(job, tmp, out, cb)
  local dest = paths.doc_dir(job.slug)
  local old = tmp .. "/old"
  if vim.uv.fs_stat(dest) then
    local ok, err = vim.uv.fs_rename(dest, old)
    if not ok then
      cb(false, ("could not replace the old install: %s"):format(err))
      return
    end
  end
  fetch.mkdirp(paths.docs_dir())
  local ok, err = vim.uv.fs_rename(out, dest)
  if not ok then
    if vim.uv.fs_stat(old) then
      vim.uv.fs_rename(old, dest)
    end
    cb(false, ("could not move the doc into place: %s"):format(err))
    return
  end
  cleanup_tmp(tmp)
  store.invalidate(job.slug)
  store.update_state_async(function(st)
    st.enabled[job.slug] = true
    return st
  end, function()
    cb(true)
  end)
end

local function convert(job, tmp, src)
  set_stage(job, "convert", 0.4)
  local out = tmp .. "/out"
  local script = vim.fn.fnamemodify(debug.getinfo(1, "S").source:gsub("^@", ""), ":p:h:h:h")
    .. "/scripts/convert_doc.lua"
  local done, total = 0, 0
  local last_line = ""
  vim.system({ vim.v.progpath, "--headless", "-u", "NONE", "-l", script, src, out }, {
    text = true,
    stdout = function(_, data)
      if not data then
        return
      end
      for line in data:gmatch "[^\n]+" do
        last_line = line
        local d, t = line:match "^progress (%d+) (%d+)$"
        if d then
          done, total = tonumber(d), tonumber(t)
          job.progress = 0.4 + 0.55 * (total > 0 and done / total or 0)
          emit("progress", job)
        end
      end
    end,
  }, function(res)
    vim.schedule(function()
      if res.code ~= 0 then
        local msg = last_line:match "^error (.*)$" or vim.trim(res.stderr or "")
        fail(job, tmp, ("conversion failed: %s"):format(msg ~= "" and msg or ("exit " .. res.code)))
        return
      end
      set_stage(job, "convert", 0.97)
      commit(job, tmp, out, function(ok, err)
        if not ok then
          fail(job, tmp, err)
          return
        end
        -- the toast and the install hook belong to the client that asked (svc/install.lua): the job only
        -- reports what it did
        local meta = store.meta(job.slug)
        job.result = { pages = meta and meta.page_count or 0, skipped = meta and meta.skipped and #meta.skipped or 0 }
        finish(job, true)
      end)
    end)
  end)
end

local function download_tarball(job, tmp)
  local cfg = job.cfg
  local archive = tmp .. "/doc.tar.gz"
  local src = tmp .. "/src"
  set_stage(job, "download", 0.05)
  fetch.download(
    paths.doc_url(cfg.install.tarball_url, job.slug, ""),
    archive,
    { curl = cfg.install.curl },
    function(res)
      vim.schedule(function()
        if not res.ok then
          fail(job, tmp, ("download failed: %s"):format(res.err), res)
          return
        end
        set_stage(job, "extract", 0.3)
        fetch.untar(archive, src, { tar = cfg.install.tar }, function(ok, err)
          vim.schedule(function()
            if not ok then
              fail(job, tmp, ("extract failed: %s"):format(err))
              return
            end
            os.remove(archive)
            if not vim.uv.fs_stat(src .. "/meta.json") and job.doc then
              store.write_file(src .. "/meta.json", vim.json.encode(job.doc))
            end
            convert(job, tmp, src)
          end)
        end)
      end)
    end
  )
end

local function download_json(job, tmp)
  local cfg = job.cfg
  local src = tmp .. "/src"
  set_stage(job, "download", 0.05)
  local files = { "index.json", "db.json" }
  local function step(i)
    if i > #files then
      if job.doc then
        store.write_file(src .. "/meta.json", vim.json.encode(job.doc))
      end
      convert(job, tmp, src)
      return
    end
    fetch.download(
      paths.doc_url(cfg.install.doc_url, job.slug, files[i]),
      src .. "/" .. files[i],
      { curl = cfg.install.curl },
      function(res)
        vim.schedule(function()
          if not res.ok then
            fail(job, tmp, ("download of %s failed: %s"):format(files[i], res.err), res)
            return
          end
          job.progress = 0.05 + 0.15 * i
          emit("progress", job)
          step(i + 1)
        end)
      end
    )
  end
  step(1)
end

local function start(job)
  M.active = M.active + 1
  job.started_at = os.time()
  -- one install of a slug at a time across every Neovim instance: a second
  -- request reports it instead of downloading again
  local lock, lerr = require("devdocs.lock").try("install." .. job.slug, { exclusive = true })
  if not lock then
    emit("start", job)
    finish(job, false, ("already installing %s (%s)"):format(job.slug, lerr))
    return
  end
  job.lock = lock
  store.invalidate(job.slug)
  if store.is_installed(job.slug) and not job.force then
    emit("start", job) -- another Neovim finished this install while we were queued
    finish(job, true, "already installed")
    return
  end
  local tmp = paths.tmp_dir(job.slug)
  sweep_tmp(job.slug)
  cleanup_tmp(tmp)
  fetch.mkdirp(tmp)
  emit("start", job)
  if job.cfg.install.source == "json" then
    download_json(job, tmp)
  else
    download_tarball(job, tmp)
  end
end

pump = function()
  -- the limit of the job at the head of the queue: it carries the config its requester sent
  local head = M.jobs[M.queue[1] or ""]
  local max = math.max(1, ((head and head.cfg) or config.get()).install.max_jobs)
  while M.active < max and #M.queue > 0 do
    local slug = table.remove(M.queue, 1)
    local job = M.jobs[slug]
    if job and job.stage == "queued" then
      start(job)
    end
  end
end

-- ---------------------------------------------------------------- public API

--- @param slug string
--- @return boolean
function M.is_running(slug)
  local j = M.jobs[slug]
  return j ~= nil and j.stage ~= "done" and j.stage ~= "error"
end

--- Install (or reinstall) one doc in the background, through the shared service when this Neovim uses it
--- (svc/install.lua). `opts.in_process` forces this process: the startup paths use it, they never connect.
--- `opts.install` overlays the install settings for this request only (the mirror): nothing shared changes.
--- @param slug string
--- @param opts { force?: boolean, doc?: DevDocsDoc, in_process?: boolean, install?: table }|nil
--- @param cb fun(ok: boolean, err: string|nil)|nil
function M.install(slug, opts, cb)
  require("devdocs.svc.install").install(slug, opts, cb)
end

--- The engine: install (or reinstall) one doc in THIS process. Runs inside the service too. One writer per
--- slug: a second request joins the running job; another process holding the slug's lock makes it fail with
--- "already installing".
--- @param slug string
--- @param opts { force?: boolean, doc?: DevDocsDoc }|nil
--- @param cb fun(ok: boolean, err: string|nil)|nil
function M.run(slug, opts, cb)
  opts = opts or {}
  cb = cb or function() end
  if not paths.valid_slug(slug) then
    cb(false, ("invalid doc slug %q"):format(tostring(slug)))
    return
  end
  if store.is_local(slug) then
    cb(false, "a local source (config `sources`), read from its folder: nothing to install")
    return
  end
  if M.is_running(slug) then
    table.insert(M.jobs[slug].callbacks, cb)
    return
  end
  if store.is_installed(slug) and not opts.force then
    cb(true, "already installed")
    return
  end
  M.jobs[slug] = {
    slug = slug,
    stage = "queued",
    progress = 0,
    attempt = 1,
    doc = opts.doc,
    force = opts.force,
    started_at = os.time(),
    callbacks = { cb },
    -- the config this job runs with, taken NOW: a later stage runs on a timer or a process exit, outside
    -- whatever per-request config (config.scoped) was active when it was asked for
    cfg = config.get(),
  }
  M.queue[#M.queue + 1] = slug
  emit("progress", M.jobs[slug])
  pump()
end

--- Install several docs; `cb` runs once with counts when every job settled.
--- @param slugs string[]
--- @param opts { force?: boolean, docs?: table<string, DevDocsDoc>, in_process?: boolean, install?: table }|nil
--- @param cb fun(summary: { ok: integer, failed: integer, errors: table<string, string> })|nil
function M.install_many(slugs, opts, cb)
  opts = opts or {}
  local pending, summary = #slugs, { ok = 0, failed = 0, errors = {} }
  if pending == 0 then
    if cb then
      cb(summary)
    end
    return
  end
  for _, slug in ipairs(slugs) do
    M.install(slug, {
      force = opts.force,
      doc = opts.docs and opts.docs[slug],
      in_process = opts.in_process,
      install = opts.install,
    }, function(ok, err)
      if ok then
        summary.ok = summary.ok + 1
      else
        summary.failed = summary.failed + 1
        summary.errors[slug] = err
      end
      pending = pending - 1
      if pending == 0 and cb then
        cb(summary)
      end
    end)
  end
end

--- Remove an installed doc. Refuses while a job for it runs. The state update waits on a timer.
--- `cb(ok, err)`.
--- @param slug string
--- @param cb fun(ok: boolean, err: string|nil)
function M.uninstall_async(slug, cb)
  if not paths.valid_slug(slug) then
    return cb(false, ("invalid doc slug %q"):format(tostring(slug)))
  end
  if store.is_local(slug) then
    return cb(false, "a local source (config `sources`): remove it from the config, devdocs never deletes its folder")
  end
  if M.is_running(slug) then
    return cb(false, "an install of this doc is in progress")
  end
  local dir = paths.doc_dir(slug)
  if not vim.uv.fs_stat(dir) then
    return cb(false, "not installed")
  end
  -- belt and braces: only ever delete inside docs_dir()
  assert(vim.startswith(dir, paths.docs_dir() .. "/"))
  -- not while another Neovim installs or updates the same doc
  local lock, lerr = require("devdocs.lock").try("install." .. slug, { exclusive = true })
  if not lock then
    return cb(false, ("already installing %s (%s)"):format(slug, lerr))
  end
  local deleted = vim.fn.delete(dir, "rf")
  require("devdocs.lock").release(lock)
  if deleted ~= 0 then
    return cb(false, "could not delete " .. dir)
  end
  store.invalidate(slug)
  store.update_state_async(function(st)
    st.enabled[slug] = nil
    return st
  end, function()
    M.jobs[slug] = nil
    cb(true)
  end)
end

--- Remove an installed doc (waits for the answer).
--- @param slug string
--- @return boolean ok, string|nil err
function M.uninstall(slug)
  return require("devdocs.sync").await(function(done) -- client-only
    M.uninstall_async(slug, done)
  end)
end

--- Uninstall several docs, carrying on past failures.
--- @param slugs string[]
--- @return integer removed, string[] errors  "slug: reason", in input order
function M.uninstall_many(slugs)
  local n, errors = 0, {}
  for _, slug in ipairs(slugs) do
    local ok, err = M.uninstall(slug)
    if ok then
      n = n + 1
    else
      errors[#errors + 1] = ("%s: %s"):format(tostring(slug), err)
    end
  end
  return n, errors
end

--- Bytes on disk used by installed docs (`du -skc`), nil when none of them exist or du fails. For the
--- "how much does this free" line of a confirm. `cb(bytes|nil)` once du finished, without blocking.
--- @param slugs string[]
--- @param cb fun(bytes: integer|nil)
function M.disk_usage_async(slugs, cb)
  local dirs = {}
  for _, slug in ipairs(slugs) do
    if paths.valid_slug(slug) and vim.uv.fs_stat(paths.doc_dir(slug)) then
      dirs[#dirs + 1] = paths.doc_dir(slug)
    end
  end
  if #dirs == 0 then
    vim.schedule(function()
      cb(nil)
    end)
    return
  end
  local cmd = { "du", "-skc" }
  vim.list_extend(cmd, dirs)
  local ok = pcall(vim.system, cmd, { text = true }, function(res)
    vim.schedule(function()
      if res.code ~= 0 then
        cb(nil)
        return
      end
      local kb = (res.stdout or ""):match "(%d+)%s+total%s*$"
      cb(kb and tonumber(kb) * 1024 or nil)
    end)
  end)
  if not ok then
    vim.schedule(function()
      cb(nil)
    end)
  end
end

--- disk_usage_async, waiting for the answer.
--- @param slugs string[]
--- @return integer|nil
function M.disk_usage(slugs)
  return require("devdocs.sync").await(function(done) -- client-only
    M.disk_usage_async(slugs, done)
  end)
end

--- Snapshot of every job (queued, running, and the last done/error ones).
--- @return DevDocsJob[]
function M.status()
  local out = {}
  for _, j in pairs(M.jobs) do
    out[#out + 1] = snapshot_of(j)
  end
  table.sort(out, function(a, b)
    return a.slug < b.slug
  end)
  return out
end

--- @return boolean
function M.is_busy()
  -- a job waiting out a retry backoff is neither active nor queued, but it is not done
  return M.active > 0 or #M.queue > 0 or next(M.pending_slugs()) ~= nil
end

--- Slugs of the jobs that have not ended (queued, running, or waiting for a retry).
--- @return table<string, true>
function M.pending_slugs()
  local out = {}
  for slug, j in pairs(M.jobs) do
    if j.stage ~= "done" and j.stage ~= "error" then
      out[slug] = true
    end
  end
  return out
end

--- Forget finished jobs (the UI calls this after showing them).
function M.clear_finished()
  for slug, j in pairs(M.jobs) do
    if j.stage == "done" or j.stage == "error" then
      M.jobs[slug] = nil
    end
  end
end

return M
