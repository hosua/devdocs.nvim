--- Tester: the core gate. An old or missing core must send every screen to its original window
--- (never an error), for each missing feature; ui.backend=core warns once; legacy never asks the core.
local support = require "support"
support.install_fixtures()
local core = require "devdocs.ui.core"
local config = require "devdocs.config"

local function fake(drop)
  local f = {}
  for _, name in ipairs(core.REQUIRED) do
    f[name] = name ~= drop or nil
  end
  return {
    features = f,
    list = function()
      error "core window opened on a fake"
    end,
    table = function()
      error "core window opened"
    end,
    input = function()
      error "core window opened"
    end,
  }
end

describe("core gate", function()
  local function reset()
    core.set(nil)
    config.get().ui.backend = "auto"
  end

  for _, name in ipairs(core.REQUIRED) do
    it("a core without '" .. name .. "' is treated as not installed", function()
      reset()
      core.set(fake(name))
      local ui, why = core.ui()
      eq(nil, ui)
      ok(why:find(name, 1, true), why)
      eq(false, core.available())
    end)
  end

  it("a core with no features table at all is too old", function()
    reset()
    core.set {}
    eq(nil, (core.ui()))
  end)

  it("a missing core opens the original manager, search and index with no error", function()
    reset()
    core.set(false)
    local list = require "devdocs.ui.list"
    local real, called = list.open, 0
    list.open = function()
      called = called + 1
    end
    local ok_, err = pcall(require("devdocs.ui.manager").open_any)
    list.open = real
    ok(ok_, tostring(err))
    eq(1, called)
  end)

  it("backend=legacy never asks the core, even when it is complete", function()
    reset()
    config.get().ui.backend = "legacy"
    local f = fake(nil)
    core.set(f)
    eq(nil, (core.ui()))
  end)

  it("backend=core with no core warns exactly once and falls back", function()
    reset()
    config.get().ui.backend = "core"
    core.set(false)
    local msgs, real = {}, vim.notify
    vim.notify = function(m)
      msgs[#msgs + 1] = m
    end
    core.ui()
    core.ui()
    core.ui()
    vim.notify = real
    eq(1, #msgs)
    ok(msgs[1]:find("original windows", 1, true))
  end)

  it("backend=auto with no core never warns", function()
    reset()
    core.set(false)
    local msgs, real = {}, vim.notify
    vim.notify = function(m)
      msgs[#msgs + 1] = m
    end
    core.ui()
    vim.notify = real
    eq(0, #msgs)
  end)
  reset()
end)
