--- Helpers of the service specs: a throwaway runtime directory and data dir per spec, clients made against
--- them, a finder for every process a spec started (by the DD_RUN it carries in its environment), and a
--- teardown that kills them by pid and asserts nothing is left. The real runtime directory is never used.
local H = require "harness"
local client = require "devdocs.svc.client"

local uv = vim.uv
local M = {}

--- @class SvcEnv
--- @field base string XDG_RUNTIME_DIR of this spec (0700)
--- @field data string data dir
--- @field rundir table rundir options for clients
--- @field clients table[]

--- @return SvcEnv
function M.env()
  local base = H.tmpdir()
  uv.fs_chmod(base, 448)
  local data = H.tmpdir()
  return {
    base = base,
    data = data,
    rundir = { env = { XDG_RUNTIME_DIR = base }, run_user = false, tmp = base .. "/tmp" },
    clients = {},
  }
end

--- A client of this environment.
--- @param env SvcEnv
--- @param extra DevDocsSvcClientOpts|nil
--- @return table
function M.client(env, extra)
  local c =
    client.new(vim.tbl_extend("force", { data_dir = env.data, rundir = env.rundir, idle_ms = 30000 }, extra or {}))
  env.clients[#env.clients + 1] = c
  return c
end

local function read(path)
  local f = io.open(path, "rb")
  if not f then
    return nil
  end
  local s = f:read "*a"
  f:close()
  return s
end

local function alive(pid)
  local stat = read(("/proc/%d/stat"):format(pid))
  if not stat then
    return false
  end
  return stat:match "%) (%a)" ~= "Z"
end
M.alive = alive

--- Pids of every live process started for `env`: services, their children and spawn shells (they all carry
--- DD_RUN=<base>/... in their environment).
--- @param env SvcEnv
--- @return integer[]
function M.procs(env)
  local out = {}
  local h = uv.fs_scandir "/proc"
  local self_pid = uv.os_getpid()
  while h do
    local name = uv.fs_scandir_next(h)
    if not name then
      break
    end
    local pid = tonumber(name)
    if pid and pid ~= self_pid then
      local environ = read(("/proc/%d/environ"):format(pid))
      if environ and environ:find("DD_RUN=" .. env.base .. "/", 1, true) and alive(pid) then
        out[#out + 1] = pid
      end
    end
  end
  table.sort(out)
  return out
end

--- The service processes of `env` (their command line runs svc/boot.lua).
--- @param env SvcEnv
--- @return integer[]
function M.services(env)
  return vim.tbl_filter(function(pid)
    return client.is_service(pid)
  end, M.procs(env))
end

--- Wait up to `ms` for `fn()` to be truthy.
--- @param fn fun(): any
--- @param ms integer
--- @return boolean
function M.wait(ms, fn)
  return vim.wait(ms, function()
    return fn() and true or false
  end, 10)
end

--- Kill (SIGCONT first, then SIGKILL) and wait until gone.
--- @param pids integer[]
function M.kill(pids)
  for _, pid in ipairs(pids) do
    pcall(uv.kill, pid, "sigcont")
    pcall(uv.kill, pid, "sigkill")
  end
  for _, pid in ipairs(pids) do
    M.wait(3000, function()
      return not alive(pid)
    end)
  end
end

--- Close the clients, kill everything the spec started, and fail when something would not die.
--- @param env SvcEnv
function M.teardown(env)
  for _, c in ipairs(env.clients) do
    pcall(c.close, c)
  end
  M.kill(M.procs(env))
  local left = M.procs(env)
  assert(#left == 0, "processes of the spec are still alive: " .. vim.inspect(left))
end

--- Run `fn(env)` and always tear down.
--- @param fn fun(env: SvcEnv)
--- @param env SvcEnv|nil
function M.run(fn, env)
  env = env or M.env()
  local ok, err = xpcall(fn, debug.traceback, env)
  M.teardown(env)
  if not ok then
    error(err, 0)
  end
end

--- One request through `c`'s backend; waits (in the test) for the answer.
--- @param c table client
--- @return table|nil err, any res, number ms
function M.request(c, method, args, cfg, opts)
  local got, t0 = nil, uv.hrtime()
  c.backend.request(method, args, cfg, opts, function(err, res)
    got = { err = err, res = res, ms = (uv.hrtime() - t0) / 1e6 }
  end)
  assert(
    vim.wait(60000, function()
      return got ~= nil
    end, 1),
    method .. ": no answer"
  )
  return got.err, got.res, got.ms
end

--- The pid of the service `c` talks to (through hello).
--- @param c table client
--- @return integer pid
function M.hello(c)
  local err, res = M.request(c, "hello", {})
  assert(not err, vim.inspect(err))
  return res.pid
end

--- An executable script `sleep <secs>` (a stand-in for a slow rg: `search.rg` is a path).
--- @param secs number
--- @return string path
function M.slow_rg(secs)
  local path = H.tmpdir() .. "/slow-rg"
  vim.fn.writefile({ "#!/bin/sh", "exec sleep " .. secs }, path)
  uv.fs_chmod(path, 493)
  return path
end

--- Direct children of `pid`.
--- @param pid integer
--- @return integer[]
function M.children_of(pid)
  local out = {}
  local h = uv.fs_scandir "/proc"
  while h do
    local name = uv.fs_scandir_next(h)
    if not name then
      break
    end
    local c = tonumber(name)
    if c then
      local stat = read(("/proc/%d/stat"):format(c))
      local ppid = stat and stat:match "%) %a (%d+)"
      if ppid and tonumber(ppid) == pid and alive(c) then
        out[#out + 1] = c
      end
    end
  end
  return out
end

--- Run Lua inside the service (test only: the socket is a full Lua prompt by design).
--- @param c table client, connected
--- @param code string
function M.exec_in_service(c, code)
  assert(c.ch, "not connected")
  vim.fn.rpcnotify(c.ch, "nvim_exec_lua", code, {})
end

return M
