--- Blocking helpers for CLIENT-ONLY code. Nothing the shared service can reach may require this module
--- except on a line that ends in `-- client-only` (tests/spec/core_nonblocking_spec.lua checks both the
--- text and, at run time, that no core method blocks).
---
--- The async API (`devdocs.core`, `devdocs.backend`) is the real implementation; the synchronous names
--- the UI already calls (`search.entries`, `store.update_state`, `installer.disk_usage`, `lock.wait`)
--- are thin wrappers over it that wait here, so they behave exactly as before.
local M = {}

local uv = vim.uv

--- Run `start(done)` and wait until `done(...)` was called; returns what `done` got.
--- @param start fun(done: fun(...))
--- @param timeout_ms integer|nil default 60000
--- @return ... results
function M.await(start, timeout_ms)
  local res, finished = nil, false
  start(function(...)
    res, finished = vim.F.pack_len(...), true
  end)
  vim.wait(timeout_ms or 60000, function()
    return finished
  end, 1)
  if not finished then
    error("devdocs: an async call did not finish", 2)
  end
  return vim.F.unpack_len(res)
end

--- `lock.wait`: poll the try-once lock for up to `timeout_ms` (default 5000), sleeping between tries.
--- @param name string
--- @param timeout_ms integer|nil
--- @return table|nil handle, string|nil err
function M.lock_wait(name, timeout_ms)
  local lock = require "devdocs.lock"
  local deadline = uv.hrtime() + (timeout_ms or 5000) * 1e6
  while true do
    local handle, err = lock.try(name)
    if handle or uv.hrtime() >= deadline then
      return handle, err
    end
    uv.sleep(5)
  end
end

return M
