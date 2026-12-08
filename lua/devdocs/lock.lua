--- Locks shared by every Neovim instance that uses the same data_dir.
---
--- <data_dir>/locks/<name>.lock is flock(2)'d (LOCK_EX | LOCK_NB) through
--- LuaJIT's ffi: the kernel drops the lock when the process dies, so a crashed
--- editor never leaves a stale lock. Where flock is not usable (no ffi, no
--- flock symbol, a file system without locks) the fallback is an atomic
--- `mkdir <data_dir>/locks/<name>.d` holding the owner's pid; a directory
--- whose pid is dead is taken over (see DECISIONS.md).
---
--- Names in use: "state" (read-modify-write of state.json and projects.json)
--- and "install.<slug>" (one install, update or removal of a doc).
---
--- Within one process a lock is re-entrant: a second try() of a name this
--- process already holds succeeds and counts, so nested code never deadlocks
--- against itself (flock on a second descriptor of the same file would).
local M = {}

local uv = vim.uv

local LOCK_EX, LOCK_NB = 2, 4
local EINTR, EWOULDBLOCK = 4, 11

local flock -- fun(fd): boolean ok, boolean busy ; nil when flock is unusable
do
  local ok, ffi = pcall(require, "ffi")
  if ok and uv.os_uname().sysname ~= "Windows_NT" then
    local declared = pcall(ffi.cdef, "int flock(int fd, int operation);")
    if declared and pcall(function()
      return ffi.C.flock
    end) then
      flock = function(fd)
        if ffi.C.flock(fd, bit.bor(LOCK_EX, LOCK_NB)) == 0 then
          return true, false
        end
        local errno = ffi.errno()
        return false, errno == EWOULDBLOCK or errno == EINTR
      end
    end
  end
end

--- Test hook: force the mkdir fallback.
--- @param on boolean
function M.force_mkdir(on)
  M._force_mkdir = on or nil
end

local held = {} -- path -> { count, fd?, dir? }

local function locks_dir()
  return require("devdocs.paths").data_dir() .. "/locks"
end

local function pid_alive(pid)
  if not pid or pid <= 0 then
    return false
  end
  local ok, err = uv.kill(pid, 0)
  -- EPERM: the process exists but belongs to someone else
  return ok == 0 or (err ~= nil and tostring(err):find("EPERM", 1, true) ~= nil)
end

local function read_pid(file)
  local f = io.open(file, "rb")
  if not f then
    return nil
  end
  local text = f:read "*a"
  f:close()
  return tonumber(text:match "%d+")
end

--- Pid of whoever holds `name`, when known.
--- @param name string
--- @return integer|nil
function M.holder(name)
  local base = locks_dir() .. "/" .. name
  return read_pid(base .. ".d/pid") or read_pid(base .. ".lock")
end

--- @return table|nil entry, boolean busy|nil, string|nil err
local function try_flock(path)
  local fd, err = uv.fs_open(path, "a", 384) -- O_APPEND | O_CREAT, 0600; close-on-exec
  if not fd then
    return nil, false, err
  end
  local ok, busy = flock(fd)
  if not ok then
    uv.fs_close(fd)
    return nil, busy
  end
  uv.fs_ftruncate(fd, 0)
  uv.fs_write(fd, tostring(uv.os_getpid()) .. "\n", 0)
  return { fd = fd }
end

local function try_mkdir(dir)
  for _ = 1, 2 do
    if uv.fs_mkdir(dir, 448) then
      local f = io.open(dir .. "/pid", "wb")
      if f then
        f:write(tostring(uv.os_getpid()), "\n")
        f:close()
      end
      return { dir = dir }
    end
    local pid = read_pid(dir .. "/pid")
    local st = uv.fs_stat(dir)
    -- no pid yet: the owner is between mkdir and the pid write; give it 2 s
    local fresh = st and (os.time() - st.mtime.sec) < 2
    if pid and pid_alive(pid) or (not pid and (fresh or not st)) then
      return nil, true
    end
    -- stale: rename aside (atomic, one taker wins), then try the mkdir again
    local aside = ("%s.stale.%d.%d"):format(dir, uv.os_getpid(), uv.hrtime() % 1000000)
    if uv.fs_rename(dir, aside) then
      vim.fn.delete(aside, "rf")
    end
  end
  return nil, true
end

--- Take `name` without waiting. `opts.exclusive`: not re-entrant, a name this process already holds is busy
--- (installs: one writer per slug, whoever in this process asks).
--- @param name string
--- @param opts { exclusive?: boolean }|nil
--- @return table|nil handle, string|nil err  err says who holds it when busy
function M.try(name, opts)
  local base = locks_dir() .. "/" .. name
  local mine = held[base]
  if mine then
    if opts and opts.exclusive then
      return nil, ("locked by this Neovim (pid %d)"):format(uv.os_getpid())
    end
    mine.count = mine.count + 1
    return { base = base }
  end
  vim.fn.mkdir(locks_dir(), "p")
  local entry, busy, err
  if flock and not M._force_mkdir then
    entry, busy, err = try_flock(base .. ".lock")
  end
  if not entry and not busy then
    -- flock unusable here (no ffi, odd file system, file cannot be opened): the mkdir lock
    entry, busy = try_mkdir(base .. ".d")
  end
  if not entry then
    local pid = M.holder(name)
    return nil, busy and ("locked by another Neovim%s"):format(pid and (" (pid %d)"):format(pid) or "") or tostring(err)
  end
  entry.count = 1
  held[base] = entry
  return { base = base }
end

--- Take `name`, polling for up to `timeout_ms` (default 5000).
--- @param name string
--- @param timeout_ms integer|nil
--- @return table|nil handle, string|nil err
function M.wait(name, timeout_ms)
  return require("devdocs.sync").lock_wait(name, timeout_ms) -- client-only
end

--- Take the flock of an arbitrary file without waiting (a presence file, a service lock). Not
--- re-entrant: a second try of the same path from this process is busy, like another process's.
--- @param path string
--- @return table|nil handle { fd }, boolean|nil busy, string|nil err
function M.try_file(path)
  if not flock then
    return nil, false, "flock is not available"
  end
  local fd, err = uv.fs_open(path, "a", 384)
  if not fd then
    return nil, false, err
  end
  local ok, busy = flock(fd)
  if not ok then
    uv.fs_close(fd)
    return nil, busy
  end
  return { fd = fd, path = path }
end

--- @param handle table|nil from try_file()
function M.release_file(handle)
  if handle and handle.fd then
    uv.fs_close(handle.fd)
    handle.fd = nil
  end
end

--- @param handle table|nil from try() or wait()
function M.release(handle)
  local entry = handle and held[handle.base]
  if not entry then
    return
  end
  entry.count = entry.count - 1
  if entry.count > 0 then
    return
  end
  held[handle.base] = nil
  if entry.fd then
    uv.fs_close(entry.fd) -- drops the flock; the (empty) file stays
  else
    vim.fn.delete(entry.dir, "rf")
  end
end

--- Run `fn` holding `name` (waits up to `timeout_ms`). Errors in `fn` still
--- release the lock, then propagate.
--- @generic T
--- @param name string
--- @param fn fun(): T
--- @param timeout_ms integer|nil
--- @return boolean ok, T|string result_or_err
function M.with(name, fn, timeout_ms)
  local handle, err = M.wait(name, timeout_ms)
  if not handle then
    return false, err
  end
  local ok, res = pcall(fn)
  M.release(handle)
  if not ok then
    error(res, 0)
  end
  return true, res
end

--- Run `fn` holding `name`, trying ONCE: busy answers `false, err` at once. What the service uses.
--- @generic T
--- @param name string
--- @param fn fun(): T
--- @return boolean ok, T|string result_or_err
function M.try_with(name, fn)
  local handle, err = M.try(name)
  if not handle then
    return false, err
  end
  local ok, res = pcall(fn)
  M.release(handle)
  if not ok then
    error(res, 0)
  end
  return true, res
end

return M
