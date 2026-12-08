--- The shared devdocs service: a headless Neovim that answers `devdocs.core` for every client.
---
--- Started by a client (lua/devdocs/svc/client.lua) as
---   nvim --headless -u NONE -i NONE -S <plugin>/lua/devdocs/svc/boot.lua
--- with a curated environment (`DD_*`, see M.boot_from_env). One per (data dir, build): the socket path says so.
---
--- Rules (tests/spec/svc_hol_spec.lua lints them): no blocking call in a handler, no UI call, no terminal job.
--- Every request is `core.dispatch(...)`, which replies later; the answer goes out as an rpcnotify to the
--- channel of the client that asked, found by the token it set with nvim_set_client_info. Anything a client can
--- reach over the socket it could do with nvim_exec_lua: the boundary is the 0700 directory chain, not an API list.
---
--- Lifetime: no client channel, no running install and no child process for `idle_ms` -> two-phase quit:
--- hide the socket (rename), wait `dying_ms`, count the channels again; a client arrived -> put it back,
--- else kill the children, remove the files and exit. The kernel drops the flock with the process, last.
local core = require "devdocs.core"
local lock = require "devdocs.lock"

local uv = vim.uv

local M = {}

--- State of this process (one service per process).
M.state = {
  run = nil,
  idle_ms = 30000,
  dying_ms = 200,
  build = nil,
  quitting = false,
  idle_since = nil,
}

local children = {} -- pid -> true, every vim.system child
local subscribers = {} -- token -> true
local chans = {} -- token -> channel id (cache)
local timer
local started_ms

local function log(msg)
  io.stderr:write(("[%s] %s\n"):format(os.date "%H:%M:%S", msg))
end

-- ---------------------------------------------------------------- channels

local function is_client(c)
  return c.mode == "rpc" and c.stream == "socket"
end

--- @return integer
local function nclients()
  local n = 0
  for _, c in ipairs(vim.api.nvim_list_chans()) do
    if is_client(c) then
      n = n + 1
    end
  end
  return n
end

--- The channel of the client that set `token`, or nil when it is gone.
--- @param token string
--- @return integer|nil
local function chan_for(token)
  local cached = chans[token]
  if cached then
    local info = vim.api.nvim_get_chan_info(cached)
    if info and info.id == cached then
      return cached
    end
    chans[token] = nil
  end
  for _, c in ipairs(vim.api.nvim_list_chans()) do
    local attrs = c.client and c.client.attributes
    if is_client(c) and attrs and attrs.token == token then
      chans[token] = c.id
      return c.id
    end
  end
end

local function send(token, code, args)
  local ch = chan_for(token)
  if ch then
    pcall(vim.rpcnotify, ch, "nvim_exec_lua", code, args)
  end
  return ch ~= nil
end

-- ---------------------------------------------------------------- children

--- Track every `vim.system` child (rg, the installer's `nvim -l` workers, curl, tar): they are killed
--- before the service exits and keep it alive while they run.
local function track_children()
  local orig = vim.system
  vim.system = function(cmd, opts, on_exit)
    if type(opts) == "function" then
      on_exit, opts = opts, nil
    end
    local obj
    local function done(res)
      if obj then
        children[obj.pid] = nil
      end
      if on_exit then
        return on_exit(res)
      end
    end
    obj = orig(cmd, opts, done)
    children[obj.pid] = true
    return obj
  end
end

local function kill_children()
  for pid in pairs(children) do
    pcall(uv.kill, pid, "sigkill")
  end
end

--- @return integer
local function nchildren()
  return vim.tbl_count(children)
end

-- ---------------------------------------------------------------- requests

--- Methods the host answers itself (they need the requester's token) before core sees them.
local own = {}

function own.subscribe(token, args, cfg, reply, key)
  subscribers[token] = true
  core.dispatch("subscribe", args, cfg, reply, key)
end

function own.cancel(token, args, cfg, reply, key)
  core.dispatch("cancel", { id = token .. ":" .. tostring(args.id) }, cfg, reply, key)
end

function own.stats(_, args, cfg, reply, key)
  core.dispatch("stats", args, cfg, function(err, res)
    if res then
      res.clients = nclients()
      res.children = nchildren()
      res.build = M.state.build
      res.idle_ms = M.state.idle_ms
      res.uptime_ms = math.floor(uv.now() - started_ms)
    end
    reply(err, res)
  end, key)
end

--- Entry point of every request (called by `nvim_exec_lua` from the client).
--- @param token string the client's token
--- @param id integer the client's request id
--- @param method string
--- @param args table|nil
--- @param cfg table|nil
function M.req(token, id, method, args, cfg)
  local key = token .. ":" .. tostring(id)
  local replied = false
  local function reply(err, res)
    if replied then
      return
    end
    replied = true
    send(token, "require('devdocs.svc.client')._reply(...)", { token, id, err, res })
  end
  if type(args) ~= "table" then
    args = {}
  end
  if type(cfg) ~= "table" then
    cfg = {}
  end
  local handler = own[method]
  local ok, e = pcall(function()
    if handler then
      handler(token, args, cfg, reply, key)
    else
      core.dispatch(method, args, cfg, reply, key)
    end
  end)
  if not ok then
    reply(core.err("internal", tostring(e)))
  end
end

--- Install events go to every subscriber, whoever started the install.
local function forward_events()
  core.on_event(function(ev)
    for token in pairs(subscribers) do
      if not send(token, "require('devdocs.svc.client')._event(...)", { token, ev }) then
        subscribers[token] = nil
      end
    end
  end)
end

-- ---------------------------------------------------------------- quit

local function remove_files()
  local run = M.state.run
  for _, f in ipairs { "svc.sock", "svc.sock.dying", "svc.pid" } do
    os.remove(run .. "/" .. f)
  end
end

--- Leave now: children first, files next, the process (and with it the flock) last.
function M.shutdown()
  if M.state.exiting then
    return
  end
  M.state.exiting = true
  if timer then
    timer:stop()
  end
  kill_children()
  remove_files()
  vim.cmd "qa!"
end

local function idle_tick()
  local st = M.state
  if st.quitting then
    return
  end
  if nclients() > 0 or nchildren() > 0 or require("devdocs.installer").is_busy() then
    st.idle_since = nil
    return
  end
  st.idle_since = st.idle_since or uv.hrtime()
  if (uv.hrtime() - st.idle_since) / 1e6 < st.idle_ms then
    return
  end
  -- two-phase: connects fail during the window, and a client's connect loop retries for free
  st.quitting = true
  os.rename(st.run .. "/svc.sock", st.run .. "/svc.sock.dying")
  vim.defer_fn(function()
    if nclients() > 0 or nchildren() > 0 then
      os.rename(st.run .. "/svc.sock.dying", st.run .. "/svc.sock")
      st.quitting = false
      st.idle_since = nil
      return
    end
    M.shutdown()
  end, st.dying_ms)
end

-- ---------------------------------------------------------------- boot

--- Every module a request can reach is loaded now, so the plugin files changing under a running service
--- are never half-loaded (a new build gets its own service anyway).
local function require_all(root)
  local skip = { init = true, commands = true, health = true, mirror = true, sync = true }
  local function scan(dir, prefix)
    local h = uv.fs_scandir(dir)
    while h do
      local name, typ = uv.fs_scandir_next(h)
      if not name then
        break
      end
      if typ == "file" and name:match "%.lua$" then
        local mod = prefix .. name:gsub("%.lua$", "")
        if not skip[mod:gsub("^devdocs%.", "")] then
          local ok, err = pcall(require, mod)
          if not ok then
            log(("require %s failed: %s"):format(mod, err))
          end
        end
      elseif typ == "directory" and name ~= "ui" and name ~= "svc" then
        scan(dir .. "/" .. name, prefix .. name .. ".")
      end
    end
  end
  scan(root .. "/lua/devdocs", "devdocs.")
end

--- @param opts { run: string, idle_ms: integer, dying_ms?: integer, data_dir: string, build: string, root: string }
--- @return boolean started false when another service holds the lock (this process exits)
function M.boot(opts)
  local st = M.state
  st.run, st.idle_ms, st.dying_ms, st.build = opts.run, opts.idle_ms, opts.dying_ms or 200, opts.build
  started_ms = uv.now()
  vim.o.shadafile = "NONE"
  -- one service per run directory: the flock goes first, the loser leaves
  local handle, busy, err = lock.try_file(opts.run .. "/svc.lock")
  if not handle then
    log(busy and "another service holds svc.lock" or ("svc.lock: " .. tostring(err)))
    vim.schedule(function()
      vim.cmd "qa!"
    end)
    return false
  end
  M.state.lock = handle -- held for the life of the process
  uv.fs_chmod(opts.run .. "/svc.lock", 384)
  -- 077 before the socket exists, so it is born 0600
  local ffi = require "ffi"
  pcall(ffi.cdef, "int umask(int);")
  pcall(ffi.C.umask, 63)
  os.remove(opts.run .. "/svc.sock")
  os.remove(opts.run .. "/svc.sock.dying")
  require("devdocs.config").resolve { data_dir = opts.data_dir, notify = false }
  core.mode = "service"
  core.build = opts.build
  core.on_quit = function()
    vim.defer_fn(M.shutdown, 50) -- the reply to `quit` leaves first
  end
  track_children()
  require_all(opts.root)
  forward_events()
  local addr = vim.fn.serverstart(opts.run .. "/svc.sock")
  if addr == "" then
    log "serverstart failed"
    vim.schedule(function()
      vim.cmd "qa!"
    end)
    return false
  end
  uv.fs_chmod(opts.run .. "/svc.sock", 384)
  local f = io.open(opts.run .. "/svc.pid", "w")
  if f then
    f:write(tostring(uv.os_getpid()))
    f:close()
  end
  local step = math.max(50, math.floor(st.idle_ms / 5))
  timer = uv.new_timer()
  timer:start(step, step, vim.schedule_wrap(idle_tick))
  log(("devdocs service %d up (%s, build %s, idle %d ms)"):format(uv.os_getpid(), opts.run, opts.build, st.idle_ms))
  return true
end

--- Boot from the environment the client spawns us with.
--- @return boolean
function M.boot_from_env()
  local env = vim.env
  return M.boot {
    run = env.DD_RUN,
    idle_ms = tonumber(env.DD_IDLE_MS) or 30000,
    dying_ms = tonumber(env.DD_DYING_MS) or 200,
    data_dir = env.DD_DATA,
    build = env.DD_BUILD,
    root = env.DD_ROOT,
  }
end

return M
