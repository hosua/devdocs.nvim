--- devdocs.svc: the shared service as this Neovim uses it.
---
---   svc.install()          make the service client the active `devdocs.backend` (cheap: connects to nothing)
---   svc.window_opened()    a devdocs window opened: connect now (starts the service when there is none)
---   svc.window_closed()    one closed; the last one says `bye`, so the service's idle clock starts
---   svc.status() / svc.stop(opts, cb) / svc.start(cb)   the `:DevDocs service` commands
---
--- Nothing here runs at startup: `setup()` and opening buffers never touch a socket. Windows (the UI port) and
--- `:DevDocs service` are the callers.
local M = {}

local default

--- The client of this Neovim.
--- @return table client
function M.client()
  if not default then
    default = require("devdocs.svc.client").new()
    vim.api.nvim_create_autocmd("VimLeavePre", {
      group = vim.api.nvim_create_augroup("DevDocsSvc", { clear = true }),
      callback = function()
        if default then
          default:close()
        end
      end,
    })
  end
  return default
end

--- Make the service client the active backend.
--- @return table client
function M.install()
  local c = M.client()
  require("devdocs.backend").use(c.backend)
  require("devdocs.svc.install").reattach() -- install events now come from the service too
  return c
end

function M.window_opened()
  M.install():window_opened()
end

function M.window_closed()
  if default then
    default:window_closed()
  end
end

--- @return string[] lines
function M.status_lines()
  local c = M.client()
  local st = c:state()
  local lines = {
    ("this Neovim: %s%s"):format(st.mode, st.reason and (" (" .. st.reason .. ")") or ""),
    ("  connected: %s, windows: %d, requests in flight: %d%s"):format(
      tostring(st.connected),
      st.windows,
      st.pending,
      st.broken and ", channel marked broken" or ""
    ),
  }
  local rows = c:list()
  if #rows == 0 then
    lines[#lines + 1] = "services: none running"
  end
  for _, r in ipairs(rows) do
    lines[#lines + 1] = ("service build %s data %s: %s, pid %s%s"):format(
      r.build,
      r.hash,
      r.alive and "running" or "not running",
      tostring(r.pid or "?"),
      r.current and " (this build)" or ""
    )
  end
  return lines
end

--- @param opts { all?: boolean }|nil
--- @param cb fun(results: table[])
function M.stop(opts, cb)
  M.client():stop(opts, cb)
end

--- @param cb fun(err: table|nil, pid: integer|nil)
function M.start(cb)
  M.install():start(cb)
end

return M
