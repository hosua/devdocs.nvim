--- The core's popup.nvim fallback (used when the binary is missing and cannot be built) draws every
--- screen too: same rows, no error. renderer = "popup" forces it.
local support = require "support"
support.use_core()
if not pcall(require, "opentui.fallback") then
  return support.skip("fallback", "opentui.nvim is not on the runtimepath")
end

local find = require "devdocs.ui.find"
local index = require "devdocs.ui.index"
local manager = require "devdocs.ui.manager"
local search = require "devdocs.search"
local ui = require "opentui.ui"

support.install_fixtures()

--- Open the spec a screen builds through the popup fallback and return the handle.
local function through_popup(kind, spec)
  spec.renderer = "popup"
  local h = ui[kind](spec)
  ok(h:is_open(), "the popup window did not open")
  return h
end

--- Text of the focused popup window.
local function screen()
  return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
end

describe("popup fallback", function()
  it("search results list the docs and entries", function()
    local h = through_popup(
      "list",
      find.spec {
        query = "greet",
        mode = "entries",
        bufnr = 0,
        hits = search.entries("greet", { "alpha", "beta~2" }, {}),
      }
    )
    local text = screen()
    ok(text:find("greet(name)", 1, true) and text:find("Beta 2", 1, true), text)
    h:close()
  end)

  it("search with no hits says so", function()
    local h = through_popup("list", find.spec { query = "zzqq", mode = "entries", bufnr = 0, hits = {} })
    ok(screen():find("No entry matches", 1, true), screen())
    h:close()
  end)

  it("the index lists the types and entries", function()
    local h = through_popup("list", index.spec "alpha")
    local text = screen()
    ok(text:find("API", 1, true) and text:find("parse(s)", 1, true), text)
    h:close()
  end)

  it("the manager lists the docs with their state", function()
    local real = ui.table
    local captured
    ui.table = function(spec)
      captured = spec
      return setmetatable({}, {
        __index = function()
          return function() end
        end,
      })
    end
    manager.open()
    manager.teardown()
    ui.table = real
    local h = through_popup("table", captured)
    local text = screen()
    ok(text:find("Alpha", 1, true) and text:find("installed", 1, true) and text:find("Beta", 1, true), text)
    h:close()
  end)
end)
