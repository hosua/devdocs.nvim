--- The client of the shared devdocs service: a `devdocs.backend` implementation.
---
--- `client.new(opts)` makes one client (the plugin uses the one from `devdocs.svc`; specs make several in one
--- Neovim). It is fully asynchronous: it never calls rpcrequest, never waits for a reply, and every request
--- carries a deadline. What it does:
---   * connects lazily (a request or a window opening starts it), never at startup;
---   * starts the service when there is none (spawn lock + service lock: one spawn, one survivor), with
---     `vim.v.progpath` and a curated environment;
---   * sends `bye` (closes the channel) when the last window closed / the last command request finished,
---     so the service's idle clock starts;
---   * on a service that does not answer: `timeout` at the deadline, two in a row mark the channel broken, the
---     next request reconnects (respawns a dead one); a service that stays stuck makes this Neovim use the
---     in-process backend for the rest of the session (one WARN);
---   * on a service that cannot start (unsafe or missing runtime directory, spawn failure, protocol
---     mismatch): the in-process backend answers instead (one WARN).
local backend = require "devdocs.backend"
local build = require "devdocs.svc.build"
local lock = require "devdocs.lock"
local rundir = require "devdocs.svc.rundir"

local uv = vim.uv

local M = {}
M.__index = M

--- token -> client, so a reply from a service reaches the client whose channel it came through.
local registry = setmetatable({}, { __mode = "v" })

--- Defaults (ms). A client may override them in `new`.
M.CONNECT_MS = 1500 -- how long one request waits for a service to come up before the in-process answer
M.SPAWN_EVERY_MS = 400 -- at most one spawn per this
M.RETRY_LOCAL_MS = 5000 -- after a failed connect, requests go in-process for this long before trying again
M.LINGER_MS = 300 -- a command's connection stays this long after its last reply (windows: none)
M.WATCH_MS = 100 -- how often a client with requests in flight checks that its channel is still open

local function now()
  return uv.hrtime() / 1e6
end

--- Environment variables a service may inherit (no DISPLAY/WAYLAND_DISPLAY: it never touches a clipboard).
local ENV_KEEP = {
  "PATH",
  "HOME",
  "LANG",
  "LC_ALL",
  "TMPDIR",
  "XDG_DATA_HOME",
  "XDG_CONFIG_HOME",
  "XDG_STATE_HOME",
  "XDG_CACHE_HOME",
  "HTTP_PROXY",
  "HTTPS_PROXY",
  "NO_PROXY",
  "http_proxy",
  "https_proxy",
  "no_proxy",
  "SSL_CERT_FILE",
  "SSL_CERT_DIR",
}

--- @class DevDocsSvcClientOpts
--- @field data_dir string|nil default config.get().data_dir
--- @field idle_ms integer|nil default config service.idle_ms (only the client that spawns decides)
--- @field rundir table|nil options of rundir.root (tests: { env, run_user = false, tmp })
--- @field root string|nil plugin root (default: this checkout)
--- @field build string|nil build override (tests)
--- @field connect_ms integer|nil
--- @field linger_ms integer|nil
--- @field dying_ms integer|nil passed to the service (tests)
--- @field extra_env table|nil more variables for the service (tests)

--- @param opts DevDocsSvcClientOpts|nil
--- @return table client
function M.new(opts)
  opts = opts or {}
  local self = setmetatable({}, M)
  self.opts = opts
  self.token = ("%d-%d-%d"):format(uv.os_getpid(), uv.hrtime() % 1000000007, math.random(1, 1e9))
  registry[self.token] = self
  self.ch = nil
  self.pending = {} -- id -> { id, method, args, cfg, cb, retried }
  self.waiters = {}
  self.windows = 0
  self.suspect = 0 -- timeouts in a row
  self.broken_n = 0 -- times the channel was marked broken without an answer in between
  self.spawns = 0
  self.forced_local = nil -- reason; set for the session
  self.retry_local_until = 0
  self.warned = {}
  self.listeners = {}
  self.subscribed = nil
  self.connecting = false
  self.backend = {
    name = "service",
    request = function(method, args, cfg, o, cb)
      return self:request(method, args, cfg, o, cb)
    end,
    cancel = function(id)
      return self:cancel(id)
    end,
    on_event = function(fn)
      return self:on_event(fn)
    end,
  }
  return self
end

-- ---------------------------------------------------------------- configuration

function M:data_dir()
  return self.opts.data_dir or require("devdocs.config").get().data_dir
end

function M:idle_ms()
  return self.opts.idle_ms or require("devdocs.config").get().service.idle_ms
end

function M:root()
  return self.opts.root or build.root()
end

--- @return string build
function M:build()
  if self.opts.build then
    return self.opts.build
  end
  -- one directory walk per connect, not one per 20 ms step
  self._build = self._build or build.compute(self:root())
  return self._build
end

--- The service directory for this client (data dir x build), created 0700, every level checked.
--- @param create boolean|nil
--- @return string|nil dir, string|nil why
function M:dir(create)
  local root, why = rundir.root(self.opts.rundir, create)
  if not root then
    return nil, why
  end
  return rundir.service_dir(root, self:data_dir(), self:build(), create)
end

local function warn_once(self, key, msg)
  if self.warned[key] then
    return
  end
  self.warned[key] = true
  vim.schedule(function()
    vim.notify("devdocs: " .. msg, vim.log.levels.WARN)
  end)
end

--- Why requests are answered in-process right now, or nil when the service is in use.
--- @return string|nil
function M:local_reason()
  if require("devdocs.config").get().service.mode == "never" then
    return "service.mode = never"
  end
  if self.forced_local then
    return self.forced_local
  end
  if now() < self.retry_local_until then
    return self.retry_reason or "service unavailable"
  end
end

-- ---------------------------------------------------------------- connect

local function service_alive(dir)
  -- The service holds an flock on svc.lock for its whole life (starting, serving and dying). Read it from
  -- /proc/locks: probing with our own flock could make a service that is booting right now lose the race.
  local st = uv.fs_stat(dir .. "/svc.lock")
  if not st then
    return false
  end
  local f = io.open("/proc/locks", "r")
  if f then
    local found = false
    for line in f:lines() do
      local ino = line:match "%s%x+:%x+:(%d+)%s+%d+%s+%S+%s*$"
      if ino and tonumber(ino) == st.ino and line:find("FLOCK", 1, true) then
        found = true
        break
      end
    end
    f:close()
    return found
  end
  local h, busy = lock.try_file(dir .. "/svc.lock")
  if h then
    lock.release_file(h)
    return false
  end
  return busy == true
end
M.service_alive = service_alive

local function try_connect(dir)
  local ok, ch = pcall(vim.fn.sockconnect, "pipe", dir .. "/svc.sock", { rpc = true })
  if ok and ch and ch > 0 then
    return ch
  end
end

--- Where the dependencies of the plugin live (the service needs plenary for the installer).
local function dep_dirs()
  local out = {}
  for _, f in ipairs(vim.api.nvim_get_runtime_file("lua/plenary/path.lua", false)) do
    out[#out + 1] = vim.fn.fnamemodify(f, ":h:h:h")
  end
  return table.concat(out, ":")
end

--- Start a service for `dir` (the caller holds start.lock).
--- @return boolean ok, string|nil err
function M:_spawn(dir)
  self.spawns = self.spawns + 1
  local env = {}
  for _, k in ipairs(ENV_KEEP) do
    if vim.env[k] and vim.env[k] ~= "" then
      env[k] = vim.env[k]
    end
  end
  env.DD_RUN = dir
  env.DD_ROOT = self:root()
  env.DD_RTP = dep_dirs()
  env.DD_DATA = self:data_dir()
  env.DD_BUILD = self:build()
  env.DD_IDLE_MS = tostring(self:idle_ms())
  if self.opts.dying_ms then
    env.DD_DYING_MS = tostring(self.opts.dying_ms)
  end
  for k, v in pairs(self.opts.extra_env or {}) do
    env[k] = v
  end
  local boot = self:root() .. "/lua/devdocs/svc/boot.lua"
  local ok, err = pcall(vim.system, {
    "sh",
    "-c",
    'exec "$0" --headless -u NONE -i NONE -S "$1" -c "lua if not vim.g.devdocs_svc then vim.cmd(\'cquit 2\') end" >>"$2" 2>&1',
    vim.v.progpath,
    boot,
    dir .. "/svc.log",
  }, { detach = true, env = env, clear_env = true, cwd = dir, stdin = false })
  if not ok then
    return false, tostring(err)
  end
  return true
end

function M:_drop_channel()
  self.subscribed = nil
  if self.ch then
    pcall(vim.fn.chanclose, self.ch)
    self.ch = nil
  end
end

local function channel_open(ch)
  local ok, info = pcall(vim.api.nvim_get_chan_info, ch)
  return ok and info and info.id == ch
end

--- Connect (and start the service when there is none); `cb(err, ch)` for every caller, later. A hello
--- handshake on a new channel checks the wire protocol.
--- @param cb fun(err: table|nil, ch: integer|nil)
function M:_connect(cb)
  if self.ch and channel_open(self.ch) then
    return vim.schedule(function()
      cb(nil, self.ch)
    end)
  end
  self.ch = nil
  self.subscribed = nil -- a new channel (or service) knows no subscription
  self._build = nil
  self.waiters[#self.waiters + 1] = cb
  if self.connecting then
    return
  end
  self.connecting = true
  local t_end = now() + (self.opts.connect_ms or M.CONNECT_MS)
  local last_spawn = -1e9
  local start_fd

  local function finish(err, ch)
    self.connecting = false
    if start_fd then
      lock.release_file(start_fd)
      start_fd = nil
    end
    local ws = self.waiters
    self.waiters = {}
    for _, w in ipairs(ws) do
      pcall(w, err, ch)
    end
  end

  local function handshake(ch)
    vim.fn.rpcnotify(ch, "nvim_set_client_info", "devdocs", {}, "remote", {}, { token = self.token })
    local guarded = backend.guard(function(err, res)
      self.pending[self.seq_hello] = nil
      if err then
        pcall(vim.fn.chanclose, ch)
        return finish(backend.err("no_service", "no hello from the service: " .. err.msg))
      end
      if res.proto ~= require("devdocs.core").PROTO then
        pcall(vim.fn.chanclose, ch)
        self.forced_local = ("service speaks protocol %s, this client %s"):format(
          tostring(res.proto),
          tostring(require("devdocs.core").PROTO)
        )
        return finish(backend.err("proto", self.forced_local))
      end
      self.ch = ch
      self.service_pid = res.pid
      self:_subscribe() -- before the waiting requests go out: an install's events follow it
      finish(nil, ch)
    end, 1000)
    self.seq_hello = backend.next_id()
    local id = self.seq_hello
    self.pending[id] = { id = id, method = "hello", cb = guarded, internal = true }
    pcall(
      vim.fn.rpcnotify,
      ch,
      "nvim_exec_lua",
      "require('devdocs.svc.host').req(...)",
      { self.token, id, "hello", { proto = require("devdocs.core").PROTO }, {} }
    )
  end

  local function step()
    local dir, why = self:dir(true)
    if not dir then
      self.dir_error = why
      return finish(backend.err("no_service", "no safe runtime directory: " .. tostring(why)))
    end
    local ch = try_connect(dir)
    if ch then
      return handshake(ch)
    end
    if now() > t_end then
      return finish(backend.err("no_service", "the service did not come up in time"))
    end
    if now() - last_spawn > M.SPAWN_EVERY_MS and not service_alive(dir) then
      start_fd = start_fd or (lock.try_file(dir .. "/start.lock"))
      if start_fd then
        last_spawn = now()
        local ok, err = self:_spawn(dir)
        if not ok then
          return finish(backend.err("no_service", "cannot start the service: " .. err))
        end
      end
    end
    vim.defer_fn(step, 20)
  end
  step()
end

-- ---------------------------------------------------------------- requests

function M:_wire_send(rec)
  local ok = pcall(
    vim.fn.rpcnotify,
    self.ch,
    "nvim_exec_lua",
    "require('devdocs.svc.host').req(...)",
    { self.token, rec.id, rec.method, rec.args or {}, rec.cfg or {} }
  )
  return ok
end

--- A reply from the service (called over rpc by host.req).
--- @param id integer
--- @param err table|nil
--- @param res any
function M._reply_for(self, id, err, res)
  local rec = self.pending[id]
  if not rec then
    return -- late (after a deadline or a cancel): dropped
  end
  self.pending[id] = nil
  self.suspect = 0
  self.broken_n = 0
  if err == vim.NIL then
    err = nil
  end
  if res == vim.NIL then
    res = nil
  end
  rec.cb(err, res)
  self:_after_request()
end

--- Called by the service through nvim_exec_lua: route to the client that owns the channel.
--- @param token string
--- @param id integer
--- @param err table|nil
--- @param res any
function M._reply(token, id, err, res)
  local c = registry[token]
  if c then
    c:_reply_for(id, err, res)
  end
end

--- @param token string
--- @param ev table
function M._event(token, ev)
  local c = registry[token]
  if not c then
    return
  end
  for _, fn in ipairs(vim.list_slice(c.listeners)) do
    pcall(fn, ev)
  end
end

--- Ask the service to push install events to this client. Done on every (re)connect while there is an event
--- listener (the host forgets a client that said bye or a service that died); the answer carries nothing.
function M:_subscribe()
  if self.subscribed or #self.listeners == 0 or not self.ch then
    return
  end
  self.subscribed = true
  pcall(
    vim.fn.rpcnotify,
    self.ch,
    "nvim_exec_lua",
    "require('devdocs.svc.host').req(...)",
    { self.token, backend.next_id(), "subscribe", { topics = { "install" } }, {} }
  )
end

function M:on_event(fn)
  self.listeners[#self.listeners + 1] = fn
  if self.ch and channel_open(self.ch) then
    self:_subscribe() -- connected already: now; otherwise the next connect does it
  end
  local off_local = backend["local"].on_event(fn)
  return function()
    off_local()
    for i, l in ipairs(self.listeners) do
      if l == fn then
        table.remove(self.listeners, i)
        return
      end
    end
  end
end

--- Two timeouts in a row: the channel is broken; a second time without any answer in between: in-process.
function M:_timed_out(id)
  self.pending[id] = nil
  self.suspect = self.suspect + 1
  if self.suspect >= 2 then
    self.suspect = 0
    self.broken_n = self.broken_n + 1
    self.broken = true
    self:_drop_channel()
    if self.broken_n >= 2 then
      self.forced_local = "the devdocs service does not answer; using in-process devdocs for this session"
      warn_once(self, "stuck", self.forced_local)
    end
  end
  self:_after_request()
end

--- Is any request still waiting?
function M:_busy()
  return next(self.pending) ~= nil
end

-- the watcher: a service that died under a request closes the channel; the request goes again once
function M:_watch()
  if self.watching then
    return
  end
  self.watching = true
  local function tick()
    if not self:_busy() then
      self.watching = false
      return
    end
    if self.ch and not channel_open(self.ch) then
      self.ch = nil
      local recs = {}
      for _, r in pairs(self.pending) do
        recs[#recs + 1] = r
      end
      for _, r in ipairs(recs) do
        if r.internal then
          self.pending[r.id] = nil
        elseif r.retried then
          self.pending[r.id] = nil
          r.cb(backend.err("no_service", "the service went away"))
        else
          r.retried = true
          self:_connect(function(err)
            if err or not self.pending[r.id] then
              if self.pending[r.id] then
                self.pending[r.id] = nil
                r.cb(err)
              end
              return
            end
            self:_wire_send(r)
          end)
        end
      end
    end
    vim.defer_fn(tick, M.WATCH_MS)
  end
  vim.defer_fn(tick, M.WATCH_MS)
end

--- backend.request. Same contract as backend.local.
function M:request(method, args, cfg, opts, cb)
  if self:local_reason() then
    return backend["local"].request(method, args, cfg, opts, cb)
  end
  local id = backend.next_id()
  self.linger_cancel = true
  local rec
  local guarded = backend.guard(cb, backend.deadline_for(method, opts), function()
    self:_timed_out(id)
  end)
  rec = { id = id, method = method, args = args, cfg = cfg, cb = guarded }
  self.pending[id] = rec
  self:_watch()
  self:_connect(function(err)
    if self.pending[id] ~= rec then
      return -- answered, cancelled or timed out meanwhile
    end
    if err then
      self.pending[id] = nil
      -- the service cannot be used: this request goes in-process
      self.retry_local_until = now() + M.RETRY_LOCAL_MS
      self.retry_reason = err.msg
      warn_once(self, "fallback", "shared service unavailable (" .. err.msg .. "); using in-process devdocs")
      backend["local"].request(method, args, cfg, opts, guarded)
      self:_after_request()
      return
    end
    self.broken = nil
    self:_wire_send(rec)
  end)
  return id
end

--- @param id integer
--- @return boolean
function M:cancel(id)
  local rec = self.pending[id]
  if not rec then
    return backend["local"].cancel(id)
  end
  self.pending[id] = nil
  if self.ch and channel_open(self.ch) then
    pcall(
      vim.fn.rpcnotify,
      self.ch,
      "nvim_exec_lua",
      "require('devdocs.svc.host').req(...)",
      { self.token, backend.next_id(), "cancel", { id = id }, {} }
    )
  end
  vim.schedule(function()
    rec.cb(backend.err("cancelled", "cancelled"))
  end)
  self:_after_request()
  return true
end

-- ---------------------------------------------------------------- lifetime

--- Say goodbye: close the channel (the service's idle clock starts when none is left).
function M:bye()
  self.linger_cancel = true
  self:_drop_channel()
  self.subscribed = nil
end

function M:_after_request()
  if self.windows > 0 or self:_busy() or self.connecting then
    return
  end
  -- a command's connection lingers briefly (a second command right after reuses it), then `bye`
  self.linger_cancel = false
  local linger = self.opts.linger_ms or M.LINGER_MS
  vim.defer_fn(function()
    if not self.linger_cancel and self.windows == 0 and not self:_busy() then
      self:bye()
    end
  end, linger)
end

--- A devdocs window opened: connect now (the service starts when there is none).
function M:window_opened()
  self.windows = self.windows + 1
  self.linger_cancel = true
  if not self:local_reason() then
    self:_connect(function() end)
  end
end

--- A devdocs window closed. The last one: `bye`, unless requests are still in flight (their reply does it).
function M:window_closed()
  self.windows = math.max(0, self.windows - 1)
  if self.windows == 0 and not self:_busy() and not self.connecting then
    self:bye()
  end
end

--- Close everything now (specs, VimLeave).
function M:close()
  self:bye()
  for id, rec in pairs(self.pending) do
    self.pending[id] = nil
    pcall(rec.cb, backend.err("cancelled", "client closed"))
  end
  registry[self.token] = nil
end

-- ---------------------------------------------------------------- status and stop

--- @return table state
function M:state()
  local dir = self:dir(false)
  local reason = self:local_reason()
  return {
    mode = reason and "local" or "service",
    reason = reason,
    connected = self.ch ~= nil and channel_open(self.ch),
    spawns = self.spawns,
    windows = self.windows,
    pending = vim.tbl_count(self.pending),
    broken = self.broken or false,
    dir = dir,
    pid = self.service_pid,
    suspect = self.suspect,
  }
end

--- Every service directory under the runtime root, with what is known about each.
--- @return table[] rows { dir, hash, build, pid, alive, sock, current }
function M:list()
  local root = rundir.root(self.opts.rundir, false)
  local rows = {}
  if not root then
    return rows
  end
  local cur = self:dir(false)
  local h = uv.fs_scandir(root)
  while h do
    local name = uv.fs_scandir_next(h)
    if not name then
      break
    end
    local dir = root .. "/" .. name
    local hash, b = name:match "^(%x+)%-(%x+)$"
    if hash and rundir.check(dir) then
      local pid
      local f = io.open(dir .. "/svc.pid")
      if f then
        pid = tonumber(f:read "*a")
        f:close()
      end
      rows[#rows + 1] = {
        dir = dir,
        hash = hash,
        build = b,
        pid = pid,
        alive = service_alive(dir),
        sock = uv.fs_lstat(dir .. "/svc.sock") ~= nil,
        current = dir == cur,
      }
    end
  end
  table.sort(rows, function(a, b)
    return a.dir < b.dir
  end)
  return rows
end

--- Is `pid` a devdocs service (its command line says so)? The only case we ever signal.
--- @param pid integer
--- @return boolean
local function is_service(pid)
  local f = io.open(("/proc/%d/cmdline"):format(pid), "rb")
  if not f then
    return false
  end
  local s = f:read "*a"
  f:close()
  return s:find("devdocs/svc/boot.lua", 1, true) ~= nil
end
M.is_service = is_service

local STOP_LUA = "local h = package.loaded['devdocs.svc.host']; if h then h.shutdown() else vim.cmd('qa!') end"

--- Stop the service of `dir`: ask it over the socket; when that does not work (stuck) and the lock says
--- something is alive, signal the pid only when its command line is the service's. `cb(result)` later:
--- "stopped", "not running", "killed", "failed: ...".
--- @param dir string
--- @param cb fun(result: string)
function M:_stop_dir(dir, cb)
  if not service_alive(dir) then
    return vim.schedule(function()
      cb "not running"
    end)
  end
  local ch = try_connect(dir)
  if ch then
    pcall(vim.fn.rpcnotify, ch, "nvim_exec_lua", STOP_LUA, {})
    pcall(vim.fn.chanclose, ch)
  end
  local t_end = now() + 3000
  local signalled
  local function poll()
    if not service_alive(dir) then
      return cb(signalled and "killed" or "stopped")
    end
    if now() > t_end and not signalled then
      local pid
      local f = io.open(dir .. "/svc.pid")
      if f then
        pid = tonumber(f:read "*a")
        f:close()
      end
      if not (pid and is_service(pid)) then
        return cb "failed: still running, and its pid is unknown or not a devdocs service"
      end
      signalled = true
      uv.kill(pid, "sigcont")
      uv.kill(pid, "sigterm")
      t_end = now() + 1500
    elseif now() > t_end and signalled then
      local f = io.open(dir .. "/svc.pid")
      local pid = f and tonumber(f:read "*a")
      if f then
        f:close()
      end
      if pid and is_service(pid) then
        uv.kill(pid, "sigkill")
      end
      if now() > t_end + 1500 then
        return cb "failed: would not die"
      end
    end
    vim.defer_fn(poll, 25)
  end
  poll()
end

--- @param opts { all?: boolean }|nil all: every build's service of this user, not only this client's
--- @param cb fun(results: table[]) rows { dir, result }
function M:stop(opts, cb)
  opts = opts or {}
  local dirs = {}
  for _, r in ipairs(self:list()) do
    if opts.all or r.current then
      dirs[#dirs + 1] = r.dir
    end
  end
  self:bye()
  local results = {}
  local function nextdir(i)
    if i > #dirs then
      return cb(results)
    end
    self:_stop_dir(dirs[i], function(res)
      results[#results + 1] = { dir = dirs[i], result = res }
      nextdir(i + 1)
    end)
  end
  nextdir(1)
end

--- Start the service now when there is none (`:DevDocs service start`).
--- @param cb fun(err: table|nil, pid: integer|nil)
function M:start(cb)
  self:_connect(function(err)
    if err then
      return cb(err)
    end
    local pid = self.service_pid
    self:_after_request()
    cb(nil, pid)
  end)
end

return M
