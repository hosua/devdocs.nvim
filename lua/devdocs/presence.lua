--- Presence: which Neovims have a devdocs window open right now.
---
--- A client with a window open holds the flock of `<dir>/<pid>`. The kernel drops it when the process
--- dies (even by SIGKILL), so a reader that can take a file's lock knows its owner is gone and sweeps the
--- file. `others(dir)` counts the live ones. The service uses it to know when the last window closed;
--- the `dir` is the service's run directory (lua/devdocs/svc), this module only does the files.
local lock = require "devdocs.lock"

local M = {}

local uv = vim.uv

--- Announce this process in `dir`. Calling it again while present returns the same handle.
--- @param dir string
--- @return table|nil handle, string|nil err
function M.enter(dir)
  vim.fn.mkdir(dir, "p", "0700")
  local pid = uv.os_getpid()
  local path = ("%s/%d"):format(dir, pid)
  local h, busy, err = lock.try_file(path)
  if not h then
    -- our own earlier handle holds it: the lock is not re-entrant across descriptors
    return nil, busy and "already present" or err
  end
  return { dir = dir, pid = pid, lock = h }
end

--- Leave: drop the lock and the file.
--- @param handle table|nil
function M.leave(handle)
  if not handle then
    return
  end
  os.remove(("%s/%d"):format(handle.dir, handle.pid))
  lock.release_file(handle.lock)
end

--- How many OTHER live clients are present in `dir`. Files of dead ones are removed.
--- @param dir string
--- @return integer
function M.others(dir)
  local own = tostring(uv.os_getpid())
  local n = 0
  local fd = uv.fs_scandir(dir)
  if not fd then
    return 0
  end
  while true do
    local name = uv.fs_scandir_next(fd)
    if not name then
      break
    end
    if name:match "^%d+$" and name ~= own then
      local path = dir .. "/" .. name
      local h, busy = lock.try_file(path)
      if h then
        os.remove(path)
        lock.release_file(h)
      elseif busy then
        n = n + 1
      end
    end
  end
  return n
end

return M
