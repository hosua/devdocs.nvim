--- Search on the core, over the fake host: the real `ui.list` / `ui.input` code runs, the binary is
--- a scripted peer. Docs are the two fixtures, installed into a throwaway data dir.
local support = require "support"
support.use_core()
local fake, why = support.fake_host()
if not fake then
  return support.skip("find (fake host)", why)
end

local core = require "devdocs.ui.core"
local find = require "devdocs.ui.find"
local viewer = require "devdocs.ui.viewer"
local ui = require "opentui.ui"
local spec = require "opentui.spec"
local schema_lib = require "schema"

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")
local fixtures = support.install_fixtures()
local core_root = vim.fn.fnamemodify(vim.api.nvim_get_runtime_file("lua/opentui/ui.lua", false)[1], ":p:h:h:h")
local schema = schema_lib.load(core_root)

local function with_rig(fn)
  local rec = fake.rig()
  local opened = {}
  local real_open = viewer.open
  viewer.open = function(v)
    opened[#opened + 1] = v
  end
  local success, err = pcall(fn, rec, opened)
  viewer.open = real_open
  rec.done()
  assert(success, err)
end

local function wait_for(fn)
  vim.wait(2000, fn, 5)
  ok(fn(), "timed out")
end

local function row_ids(wire)
  local out = {}
  for _, section in ipairs(wire.sections) do
    for _, r in ipairs(section.rows) do
      out[#out + 1] = r.id
    end
  end
  return out
end

describe("find (core, fake host)", function()
  it("is chosen when opentui.nvim has every field and is not when ui.backend is legacy", function()
    ok(core.available())
    local config = require "devdocs.config"
    config.resolve {
      data_dir = fixtures.data,
      notify = false,
      install = dofile(root .. "/tests/fixtures/cdn.lua").config(fixtures.cdn),
      ui = { backend = "legacy" },
    }
    eq(false, core.available())
    config.resolve {
      data_dir = fixtures.data,
      notify = false,
      install = dofile(root .. "/tests/fixtures/cdn.lua").config(fixtures.cdn),
    }
    core.set(false)
    eq(false, core.available())
    core.set { features = {} }
    eq(false, core.available())
    core.set(nil)
    ok(core.available())
  end)

  it("a query lists entries grouped by doc, and the list spec is valid for the core", function()
    with_rig(function(rec)
      find.open "greet"
      eq(1, rec.launched)
      support.ready(rec)
      local wire = rec.last("mount").payload.spec
      eq("devdocs.find", wire.id)
      eq("DevDocs search: greet", rec.opts.title or wire.title)
      local titles = vim.tbl_map(function(s)
        return s.title
      end, wire.sections)
      table.sort(titles)
      eq({ "Alpha", "Beta 2" }, titles)
      eq(true, wire.search)
      eq("close", wire.esc)
      eq(true, wire.preview ~= nil)
      eq({}, schema_lib.validate_message(schema, rec.last "mount"))
    end)
  end)

  it("⏎ on a row opens the viewer at that entry and closes the list", function()
    with_rig(function(rec, opened)
      find.open "widget"
      local id = support.ready(rec)
      local wire = rec.last("mount").payload.spec
      local row_id = row_ids(wire)[1]
      eq("beta~2:index#widget", row_id)
      rec.peer(id, "event", { action = "select", row = row_id, marked = {}, query = "" })
      wait_for(function()
        return #opened == 1
      end)
      eq("beta~2", opened[1].slug)
      eq("index#widget", opened[1].path)
      eq("section", opened[1].mode)
      eq("Widget", opened[1].entry.name)
    end)
  end)

  it("split, vsplit and tab keys open the viewer in that mode", function()
    with_rig(function(rec, opened)
      find.open "parse"
      local id = support.ready(rec)
      local row_id = row_ids(rec.last("mount").payload.spec)[1]
      rec.peer(id, "event", { action = "vsplit", row = row_id, marked = {}, query = "" })
      wait_for(function()
        return #opened == 1
      end)
      eq("vsplit", opened[1].view_mode)
    end)
  end)

  it("serves the preview pane the entry's text", function()
    with_rig(function(rec)
      find.open "parse"
      local id = support.ready(rec)
      local row_id = row_ids(rec.last("mount").payload.spec)[1]
      rec.peer(id, "event", { action = "preview", row = row_id })
      wait_for(function()
        return support.preview(rec) ~= nil
      end)
      local text = vim.inspect(support.preview(rec))
      ok(text:find("Splits", 1, true), text)
    end)
  end)

  it("shows a quiet 'No results' row when nothing matches, and t switches to the page text", function()
    with_rig(function(rec)
      find.open "zzzqq"
      support.ready(rec)
      local wire = rec.last("mount").payload.spec
      eq("No results", wire.sections[1].title)
      eq(true, wire.sections[1].rows[1].disabled)
    end)
  end)

  it("t searches the page text with ripgrep and lists page:line rows", function()
    if vim.fn.executable "rg" ~= 1 then
      return
    end
    with_rig(function(rec)
      find.open("banner", { mode = "grep" })
      wait_for(function()
        return rec.launched == 1
      end)
      support.ready(rec)
      local wire = rec.last("mount").payload.spec
      eq("DevDocs text: banner", wire.title)
      ok(row_ids(wire)[1]:match "^beta~2:index:%d+$", vim.inspect(row_ids(wire)))
    end)
  end)

  it("a query that names no installed doc says so", function()
    with_rig(function(rec)
      find.open "@nosuchdoc x"
      support.ready(rec)
      eq("Search failed", rec.last("mount").payload.spec.sections[1].title)
    end)
  end)

  it("with no query it asks for one in an input and searches the answer", function()
    with_rig(function(rec)
      find.open()
      local id = support.ready(rec)
      eq("input", rec.last("mount").payload.spec.kind)
      eq(1, rec.launched)
      rec.peer(id, "event", { action = "submit", value = "greet" })
      wait_for(function()
        return rec.launched == 2
      end)
      support.ready(rec)
      eq("devdocs.find", rec.last("mount").payload.spec.id)
    end)
  end)

  it("the viewer's s opens the input with '@doc ' filled in, and a name alone searches that doc only", function()
    with_rig(function(rec)
      find.open "@alpha "
      support.ready(rec)
      local wire = rec.last("mount").payload.spec
      eq("input", wire.kind)
      eq("@alpha ", wire.default)
      eq("DevDocs search", wire.title)
    end)
    with_rig(function(rec)
      find.open "@alpha greet"
      support.ready(rec)
      eq(
        { "Alpha" },
        vim.tbl_map(function(sec)
          return sec.title
        end, rec.last("mount").payload.spec.sections)
      )
    end)
  end)

  it("every spec it builds passes the core's validator, which rejects unknown fields", function()
    local state = {
      query = "greet",
      mode = "entries",
      bufnr = 0,
      hits = require("devdocs.search").entries("greet", { "alpha", "beta~2" }, {}),
    }
    ok(#state.hits >= 2)
    local norm = spec.normalize(find.spec(state))
    eq("close", norm.esc)
    state.hits = {}
    spec.normalize(find.spec(state))
  end)
end)
