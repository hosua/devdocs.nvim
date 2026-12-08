--- Helpers of the specs of devdocs.core / devdocs.backend: a blocking `request` for tests (the product never
--- blocks), and docs written straight into a data dir.
local M = {}

local backend = require "devdocs.backend"
local paths = require "devdocs.paths"
local store = require "devdocs.store"

--- One request through the active backend, waiting (in the TEST) for the answer.
--- @return table|nil err, any res
function M.request(method, args, cfg, opts)
  local got
  backend.request(method, args, cfg, opts, function(err, res)
    got = { err = err, res = res }
  end)
  assert(
    vim.wait(30000, function()
      return got ~= nil
    end, 1),
    method .. ": no answer"
  )
  return got.err, got.res
end

--- request that fails the test on an error.
function M.ok(method, args, cfg, opts)
  local err, res = M.request(method, args, cfg, opts)
  assert(not err, method .. ": " .. vim.inspect(err))
  return res
end

--- Write an installed doc: meta.json, entries.tsv, pages and (optionally) anchors.json.
--- @param slug string
--- @param o { meta?: table, entries?: table[], pages?: table<string, string>, anchors?: table }
function M.install_fake(slug, o)
  store.write_json(paths.meta_file(slug), vim.tbl_extend("force", { slug = slug, name = slug }, o.meta or {}), "meta")
  store.write_file(paths.entries_file(slug), store.encode_entries(o.entries or {}))
  for page, text in pairs(o.pages or {}) do
    store.write_file(paths.page_file(slug, page), text)
  end
  if o.anchors then
    store.write_json(paths.anchors_file(slug), { pages = o.anchors }, "anchors")
  end
  store.invalidate()
end

--- A longest gap (ms) between ticks of a 5 ms timer while `fn` runs `start`'s work: how long the loop was
--- held. `start(done)` begins the work and calls `done()` at the end.
--- @param start fun(done: fun())
--- @return number max_gap_ms
function M.max_gap(start)
  local uv = vim.uv
  local finished, last, worst = false, uv.hrtime(), 0
  local timer = uv.new_timer()
  timer:start(
    5,
    5,
    vim.schedule_wrap(function()
      local now = uv.hrtime()
      worst = math.max(worst, (now - last) / 1e6)
      last = now
    end)
  )
  last = uv.hrtime()
  start(function()
    finished = true
  end)
  assert(vim.wait(60000, function()
    return finished
  end, 1))
  -- the end of the work counts as a tick: a block that ends the work is seen too
  worst = math.max(worst, (uv.hrtime() - last) / 1e6)
  timer:stop()
  timer:close()
  return worst
end

return M
