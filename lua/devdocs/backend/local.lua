--- backend.local: devdocs.core called in this process, with the same async signature as the service client.
--- Callbacks run through vim.schedule and results go through msgpack (backend.normalize), so the shapes are
--- the ones a service would send. The fallback when the service cannot start, and `service.mode = "never"`.
local backend = require "devdocs.backend"
local core = require "devdocs.core"

local M = { name = "local" }

local pending = {} -- id -> reply, for requests whose handler has not started yet

--- @param method string
--- @param args table|nil
--- @param cfg table|nil
--- @param opts { deadline_ms?: integer }|nil
--- @param cb fun(err: table|nil, res: any)
--- @return integer id
function M.request(method, args, cfg, opts, cb)
  local id = backend.next_id()
  local guarded = backend.guard(cb, backend.deadline_for(method, opts), function()
    core.cancel(id)
  end)
  local function reply(err, res)
    vim.schedule(function()
      if err then
        guarded(backend.err(err.code, err.msg))
        return
      end
      local norm, nerr = backend.normalize(res)
      if nerr then
        guarded(backend.err("internal", "result is not plain data: " .. nerr))
        return
      end
      guarded(nil, norm)
    end)
  end
  -- the request itself starts on the next loop turn: `request` never calls back, and never runs a
  -- handler while the caller is still in the middle of what it was doing
  pending[id] = reply
  vim.schedule(function()
    if not pending[id] then
      return -- cancelled before it started
    end
    pending[id] = nil
    local ok, e = pcall(core.dispatch, method, args, cfg, reply, id)
    if not ok then
      reply(core.err("internal", tostring(e)))
    end
  end)
  return id
end

--- @param id integer
--- @return boolean
function M.cancel(id)
  local before = pending[id]
  if before then
    pending[id] = nil
    before(core.err("cancelled", "cancelled"))
    return true
  end
  return core.cancel(id)
end

--- @param fn fun(ev: table)
--- @return fun() off
function M.on_event(fn)
  return core.on_event(function(ev)
    local norm = backend.normalize(ev)
    if norm then
      fn(norm)
    end
  end)
end

return M
