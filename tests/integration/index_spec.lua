--- A doc's index on the core, over the fake host.
local support = require "support"
support.use_core()
local fake, why = support.fake_host()
if not fake then
  return support.skip("index (fake host)", why)
end

local index = require "devdocs.ui.index"
local viewer = require "devdocs.ui.viewer"
local schema_lib = require "schema"
local core_root = vim.fn.fnamemodify(vim.api.nvim_get_runtime_file("lua/opentui/ui.lua", false)[1], ":p:h:h:h")
local schema = schema_lib.load(core_root)

support.install_fixtures()

local function with_rig(fn)
  local rec = fake.rig()
  local opened = {}
  local real = viewer.open
  viewer.open = function(v)
    opened[#opened + 1] = v
  end
  local success, err = pcall(fn, rec, opened)
  viewer.open = real
  rec.done()
  assert(success, err)
end

local function wait_for(fn)
  vim.wait(3000, fn, 5)
  ok(fn(), "timed out")
end

describe("index (core, fake host)", function()
  it("lists the doc's types as foldable sections with a valid spec", function()
    with_rig(function(rec)
      ok(index.open "alpha")
      support.ready(rec)
      local wire = rec.last("mount").payload.spec
      eq("devdocs.index", wire.id)
      eq("DevDocs: Alpha 1.0 · 2 entries", wire.title)
      eq(
        { "API" },
        vim.tbl_map(function(s)
          return s.title
        end, wire.sections)
      )
      eq({}, schema_lib.validate_message(schema, rec.last "mount"))
    end)
  end)

  it("starts on the entry of the page it was opened from", function()
    with_rig(function(rec)
      index.open("beta~2", { path = "index#widget", name = "Widget" })
      support.ready(rec)
      local wire = rec.last("mount").payload.spec
      eq("2:1", wire.start)
    end)
  end)

  it("⏎ on an entry closes the list and opens that entry in the viewer", function()
    with_rig(function(rec, opened)
      index.open "alpha"
      local id = support.ready(rec)
      rec.peer(id, "event", { action = "select", row = "1:2", marked = {}, query = "" })
      wait_for(function()
        return #opened == 1
      end)
      eq("alpha", opened[1].slug)
      eq("lib/text#parse", opened[1].path)
      eq("section", opened[1].mode)
    end)
  end)

  it("e opens the examples of the entry, ⌫ goes back to where the index was opened from", function()
    with_rig(function(rec, opened)
      local back = 0
      index.open("alpha", {
        on_back = function()
          back = back + 1
        end,
      })
      local id = support.ready(rec)
      rec.peer(id, "event", { action = "examples", row = "1:1", marked = {}, query = "" })
      wait_for(function()
        return #opened == 1
      end)
      eq("examples", opened[1].mode)
      rec.peer(id, "event", { action = "back", row = "1:1", marked = {}, query = "" })
      wait_for(function()
        return back == 1
      end)
    end)
  end)

  it("serves the preview pane the entry's section", function()
    with_rig(function(rec)
      index.open "alpha"
      local id = support.ready(rec)
      rec.peer(id, "event", { action = "preview", row = "1:2" })
      wait_for(function()
        return support.preview(rec) ~= nil
      end)
      ok(vim.inspect(support.preview(rec)):find("Splits", 1, true))
    end)
  end)

  it("viewer.open_index goes through the core when it is there", function()
    with_rig(function(rec)
      viewer.open_index "alpha"
      eq(1, rec.launched)
      support.ready(rec)
      eq("devdocs.index", rec.last("mount").payload.spec.id)
    end)
  end)
end)
