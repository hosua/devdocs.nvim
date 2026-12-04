--- Frames of the index list: a doc with two types (one folded), a big doc folded, an empty doc.
local support = require "support"
support.use_core()
local frames = require "frames_lib"
if not frames.core() then
  return support.skip("index frames", "opentui-nvim is not built (make build in opentui.nvim)")
end

local index = require "devdocs.ui.index"
local model = require "devdocs.ui.index_model"
local store = require "devdocs.store"

support.install_fixtures()

local function wire(slug, opts)
  return frames.capture("list", function()
    index.open(slug, opts)
  end)
end

describe("index frames", function()
  it("a small doc opens flat; fold and move with the standard keys", function()
    frames.check(
      wire "alpha",
      { { wait = "idle" }, { frame = "index-flat" }, { key = "J" }, { key = "return" }, { frame = "index-folded" } },
      "100x14"
    )
  end)

  it("a big doc opens folded except the type of the entry it was opened from", function()
    local saved = store.entries
    store.entries = function()
      local out = {}
      for i = 1, model.OPEN_LIMIT + 5 do
        out[i] = { name = ("fn%03d"):format(i), path = "p#" .. i, type = "Function" }
      end
      out[#out + 1] = { name = "Widget", path = "w", type = "Class" }
      return out
    end
    local w = wire("beta~2", { path = "w", name = "Widget" })
    store.entries = saved
    frames.check(w, { { wait = "idle" }, { frame = "index-big" } }, "100x14")
  end)

  it("a doc with no entries says so", function()
    local saved = store.entries
    store.entries = function()
      return {}
    end
    local w = wire "alpha"
    store.entries = saved
    frames.check(w, { { wait = "idle" }, { frame = "index-empty" } }, "100x14")
  end)
end)
