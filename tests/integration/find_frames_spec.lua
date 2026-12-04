--- Frames of the search window: results grouped by doc, the quiet no-results list, a full-text
--- result list. The host has no Lua behind it, so a preview pane shows what it shows with nothing
--- to ask (its own empty state); the preview text is tested over the fake host in find_spec.lua.
local support = require "support"
support.use_core()
local frames = require "frames_lib"
if not frames.core() then
  return support.skip("find frames", "opentui-nvim is not built (make build in opentui.nvim)")
end

local find = require "devdocs.ui.find"
local search = require "devdocs.search"

describe("find frames", function()
  local fixtures = support.install_fixtures()
  ok(fixtures.data)
  it("results, no results and text hits", function()
    local ui = require "devdocs.ui.core"
    ok(ui.available())
    local function shot(name, state, steps)
      local wire = frames.capture("list", function()
        require("opentui.ui").list(find.spec(state))
      end)
      frames.check(wire, steps or { { wait = "idle" }, { frame = name } }, "100x18")
    end
    shot("find-results", {
      query = "greet",
      mode = "entries",
      bufnr = 0,
      hits = search.entries("greet", { "alpha", "beta~2" }, {}),
    })
    shot("find-none", { query = "zzzqq", mode = "entries", bufnr = 0, hits = {} })
    shot("find-grep", {
      query = "banner",
      mode = "grep",
      bufnr = 0,
      hits = { { slug = "beta~2", page = "index", line = 6, col = 8, text = "Beta greeting banner.", priority = 1 } },
    })
    shot("find-moved", {
      query = "greet",
      mode = "entries",
      bufnr = 0,
      hits = search.entries("greet", { "alpha", "beta~2" }, {}),
    }, { { key = "J" }, { key = "j" }, { frame = "find-moved" } })
  end)
end)
