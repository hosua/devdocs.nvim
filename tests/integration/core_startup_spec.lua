-- Startup paths are cheap disk work that never asks the backend: setup()'s delayed sync() and the FileType
-- check (maybe_install_for) read state, meta and the cached docs list from disk and, when a doc is missing,
-- install it IN THIS PROCESS (installer), exactly as before. The shared service is for open windows only,
-- so opening buffers in a plain session must create no request, no service, no socket.
local support = require "support"
local backend = require "devdocs.backend"
local core = require "devdocs.core"
local store = require "devdocs.store"

local cdnlib = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/fixtures/cdn.lua")

--- core's `stats` through dispatch (not the backend, which the spy replaces).
local function handled()
  local got
  core.dispatch("stats", {}, nil, function(err, res)
    assert(not err)
    got = res
  end)
  return got.handled
end

describe("startup never asks the backend", function()
  local requests = {}
  local spy = {
    name = "spy",
    request = function(method)
      requests[#requests + 1] = method
      return 0
    end,
    cancel = function()
      return false
    end,
    on_event = function()
      return function() end
    end,
  }

  local function startup(env, docs)
    require("devdocs").setup {
      data_dir = env.data,
      notify = false,
      install = cdnlib.config(env.cdn),
      import = { docs = docs },
      install_as_needed = true,
      list = { release_dates = false },
    }
    local prev = vim.api.nvim_get_current_buf()
    local buf = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_set_current_buf(buf)
    vim.bo[buf].filetype = "lua"
    vim.api.nvim_exec_autocmds("FileType", { buffer = buf })
    vim.wait(2800, function()
      return false
    end, 20) -- the 500 ms FileType delay and the 2 s sync delay
    vim.api.nvim_set_current_buf(prev)
    vim.api.nvim_buf_delete(buf, { force = true })
  end

  it("with everything installed: no request, no handler ran", function()
    local env = support.install_fixtures()
    local before = handled()
    backend.use(spy)
    startup(env, { "alpha", "beta~2" })
    backend.use(nil)
    eq({}, requests)
    eq(before + 1, handled(), "no handler ran at startup (only the stats call above)")
  end)

  it("with a doc missing: it installs in this process, still without a request", function()
    local env = support.install_fixtures { install = false }
    backend.use(spy)
    startup(env, { "alpha" })
    ok(
      vim.wait(20000, function()
        store.invalidate()
        return store.is_installed "alpha"
      end, 50),
      "sync() installs the doc named by import.docs"
    )
    backend.use(nil)
    eq({}, requests)
  end)
end)
