--- The client side of installs: what a Neovim does when IT asks for a doc to be installed, whether the job
--- runs in this process (the in-process backend, the startup paths) or in the shared service.
---
--- The engine (installer.run) only reports: it has no hooks and no toasts, because a service has no
--- config hooks and nobody to show a toast to. Here, per client:
---   * a request registers the slug as ASKED by this client;
---   * install events (`backend.on_event`) for an asked slug drive the toast ("installed X (N pages)") and the
---     `hooks.on_install` hook, once per slug per ask, on the client that asked and on no other;
---   * `on(fn)` listeners (the list, the manager, the statusline) see the events of the asked slugs only, as
---     they saw only their own jobs before the service existed.
--- Another client's install of the same slug joins this one in the service: both asked, both get the toast
--- and the hook, once each. A client that did not ask sees nothing.
---
--- Subscription: the service client subscribes this Neovim to install events when it has an event listener,
--- on every (re)connect (svc/client.lua), so a reconnect or a respawned service loses nothing.
---
--- Options per request, never shared state: `opts.install` overlays `config.install` for this request only
--- (the mirror's file:// source); `opts.in_process` keeps the job in this process (setup()'s delayed sync and
--- the FileType install never connect).
local backend = require "devdocs.backend"
local config = require "devdocs.config"

local M = {}

local asked = {} -- slug -> number of outstanding asks of this client
local seen = {} -- slug -> last event job snapshot of an asked slug (status)
local listeners = {}
local attached -- { b = backend, off = fun }

local function notify(msg, level)
  if config.get().notify then
    vim.schedule(function()
      vim.notify("devdocs: " .. msg, level or vim.log.levels.INFO)
    end)
  end
end

local function fire_hook(slug)
  local hook = config.get().hooks.on_install
  if type(hook) == "function" then
    pcall(hook, slug)
  end
end

--- One install event. Called for every event the backend delivers (in-process or from the service).
--- @param ev { topic: string, event: string, job: table }
local function handle(ev)
  if type(ev) ~= "table" or ev.topic ~= "install" or type(ev.job) ~= "table" then
    return
  end
  local job = ev.job
  local slug = job.slug
  if not asked[slug] then
    return
  end
  seen[slug] = job
  for _, l in ipairs(vim.list_slice(listeners)) do
    pcall(l, ev.event, job)
  end
  if ev.event == "done" then
    if not job.err then
      local r = job.result or {}
      notify(
        ("installed %s (%d pages%s)"):format(
          slug,
          r.pages or 0,
          (r.skipped or 0) > 0 and (", " .. r.skipped .. " skipped") or ""
        )
      )
    end
    -- after the callbacks of this job (they are scheduled right behind the event)
    vim.schedule(function()
      fire_hook(slug)
    end)
  end
end

--- Listen on the active backend (re-attached when it changes: the service client replaces the in-process one).
local function ensure_attached()
  local b = backend.get()
  if attached and attached.b == b then
    return
  end
  if attached then
    pcall(attached.off)
  end
  attached = { b = b, off = b.on_event(handle) }
end

--- The backend changed (the service client was made active): listen on it.
function M.reattach()
  if #listeners > 0 or next(asked) ~= nil then
    ensure_attached()
  end
end

--- Events of the installs this Neovim asked for. `fn(event, job)`.
--- @param fn fun(event: string, job: table)
function M.on(fn)
  listeners[#listeners + 1] = fn
  ensure_attached()
end

--- @param fn function
function M.off(fn)
  for i, l in ipairs(listeners) do
    if l == fn then
      table.remove(listeners, i)
      return
    end
  end
end

--- Snapshot of the jobs this Neovim asked for (last event each), sorted by slug.
--- @return table[]
function M.status()
  local out = {}
  for _, job in pairs(seen) do
    out[#out + 1] = job
  end
  table.sort(out, function(a, b)
    return a.slug < b.slug
  end)
  return out
end

--- Whether an install this Neovim asked for has not ended.
--- @param slug string
--- @return boolean
function M.is_running(slug)
  local j = seen[slug]
  return asked[slug] ~= nil and j ~= nil and j.stage ~= "done" and j.stage ~= "error"
end

--- Forget the finished jobs.
function M.clear_finished()
  for slug, j in pairs(seen) do
    if j.stage == "done" or j.stage == "error" then
      seen[slug] = nil
    end
  end
end

--- @param slug string
local function release_ask(slug)
  asked[slug] = (asked[slug] or 1) - 1
  if asked[slug] <= 0 then
    asked[slug] = nil
  end
end

--- The wire config of this request: this Neovim's, with the install overlay.
--- @param overlay table|nil
--- @return table
local function wire_for(overlay)
  local wire = config.wire()
  if overlay then
    wire.install = vim.tbl_extend("force", wire.install, overlay)
  end
  return wire
end

--- Install (or reinstall) one doc. Same contract as the engine: `cb(ok, err)` once, later.
--- @param slug string
--- @param opts { force?: boolean, doc?: table, in_process?: boolean, install?: table }|nil
--- @param cb fun(ok: boolean, err: string|nil)|nil
function M.install(slug, opts, cb)
  opts = opts or {}
  cb = cb or function() end
  local installer = require "devdocs.installer"
  ensure_attached()
  asked[slug] = (asked[slug] or 0) + 1
  local settled = false
  local function done(ok, err)
    if settled then
      return
    end
    settled = true
    release_ask(slug)
    cb(ok, err)
  end
  if opts.in_process or backend.get().name == "local" then
    config.scoped(opts.install and { install = opts.install } or nil, function()
      installer.run(slug, { force = opts.force, doc = opts.doc }, done)
    end)
    return
  end
  local args = { slugs = { slug }, opts = { force = opts.force } }
  if opts.doc then
    args.docs = { [slug] = opts.doc }
  end
  backend.request("install", args, wire_for(opts.install), {}, function(err, res)
    if err then
      return done(false, err.msg or err.code)
    end
    local job = res and res.jobs and res.jobs[1]
    if not job then
      return done(false, "the service answered without a job")
    end
    done(job.ok == true, job.err)
  end)
end

--- Test hook: forget everything (listeners, asks, the attachment).
function M._reset()
  asked, seen, listeners = {}, {}, {}
  if attached then
    pcall(attached.off)
  end
  attached = nil
end

return M
