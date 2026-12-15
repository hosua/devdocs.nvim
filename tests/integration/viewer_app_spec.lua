--- The viewer on the core over the fake host: `viewer.open` opens the app with the doc's index and
--- the page, the handlers answer, and the original viewer takes over where the app cannot.
local support = require "support"
support.use_core()
local fake, why = support.fake_host()
if not fake then
  return support.skip("viewer app (fake host)", why)
end

local config = require "devdocs.config"
local core = require "devdocs.ui.core"
local store = require "devdocs.store"
local viewer = require "devdocs.ui.viewer"
local app_viewer = require "devdocs.ui.app_viewer"

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")
local SLUG = "opentui~local"

local function resolve(extra)
  config.resolve(vim.tbl_extend("force", {
    data_dir = tmpdir(),
    notify = false,
    sources = { { name = "opentui", path = root .. "/tests/fixtures/localdocs/api" } },
  }, extra or {}))
  store.invalidate()
  core.set(nil)
end

local function with_rig(fn)
  local rec = fake.rig()
  local success, err = pcall(fn, rec)
  viewer.close()
  rec.done()
  assert(success, err)
end

--- The args the app was mounted with.
local function mounted(rec)
  local env = rec.last "mount"
  return env and env.payload
end

describe("viewer app (core, fake host)", function()
  it("opens the app for a float page: the index, the page, the handlers", function()
    resolve()
    with_rig(function(rec)
      viewer.open { slug = SLUG, path = "ui.notice", mode = "section" }
      eq(1, rec.launched)
      local id = support.ready(rec)
      local m = mounted(rec)
      ok(m, "no mount message")
      eq("app", m.spec.kind)
      eq(app_viewer.ENTRY, m.spec.entry)
      eq("ui.notice", m.spec.args.page.path)
      ok(m.spec.args.page.md:find("ui.notice(lines, opts)", 1, true))
      ok(not m.spec.args.page.md:find("<!-- type", 1, true), "the type marker is for the index")
      local names = vim.deepcopy(m.spec.handlers)
      table.sort(names)
      eq({ "browser", "buffer", "link", "page", "yank" }, names)
      -- the index is the app's to build: the window is told what to read (a local folder has no files,
      -- so its entries go over as the text of an entries.tsv), and the group that starts open
      local doc = m.spec.args.doc
      eq({ slug = SLUG, name = doc.name }, { slug = doc.slug, name = doc.name })
      eq(nil, doc.tree)
      eq(nil, doc.entries)
      eq("ui.notice", doc.source.open)
      eq(4, #vim.split(doc.source.tsv, "\n", { plain = true }))
      ok(doc.source.tsv:find("ui.notice\tfunction", 1, true) or doc.source.tsv:find("\tui.notice\t", 1, true))
      eq(SLUG, viewer.current_view().slug)
      eq("ui.notice", viewer.current_view().path)
      ok(id)
    end)
  end)

  it("tells the app what the core can do (MdView active, renderBlock), from ui.features", function()
    resolve()
    with_rig(function(rec)
      viewer.open { slug = SLUG, path = "ui.notice", mode = "section" }
      support.ready(rec)
      local features = require("opentui.ui").features
      eq(
        { active = features.mdview_active == true, render_block = features.mdview_render_block == true },
        mounted(rec).spec.args.core
      )
    end)
  end)

  it("page, link and the missing page answer through the call channel", function()
    resolve()
    with_rig(function(rec)
      viewer.open { slug = SLUG, path = "ui.notice", mode = "page" }
      local id = support.ready(rec)
      local r = rec.peer(id, "call", { handler = "page", payload = { slug = SLUG, path = "levels" } })
      eq(true, r.ok)
      eq("levels", r.result.page.path)
      eq(nil, r.result.page.doc)
      eq("levels", viewer.current_view().path)

      r = rec.peer(id, "call", { handler = "link", payload = { slug = SLUG, path = "levels", href = "keys.md#x" } })
      eq("keys#x", r.result.page.path)
      r = rec.peer(id, "call", { handler = "link", payload = { slug = SLUG, path = "levels", href = "nope.md" } })
      eq({ error = "no page nope" }, r.result)
      r = rec.peer(id, "call", { handler = "page", payload = { slug = SLUG, path = "levels" } })
      r = rec.peer(id, "call", { handler = "page", payload = { slug = SLUG } })
      eq("page: needs { slug, path }", r.result.error)
    end)
  end)

  it("a link to another doc brings that doc's index along", function()
    local fx = support.install_fixtures()
    config.resolve {
      data_dir = fx.data,
      notify = false,
      install = dofile(root .. "/tests/fixtures/cdn.lua").config(fx.cdn),
      sources = { { name = "opentui", path = root .. "/tests/fixtures/localdocs/api" } },
    }
    store.invalidate()
    core.set(nil)
    with_rig(function(rec)
      viewer.open { slug = SLUG, path = "ui.notice", mode = "section" }
      local id = support.ready(rec)
      local entry = store.entries("alpha")[1]
      local r = rec.peer(id, "call", {
        handler = "link",
        payload = { slug = SLUG, path = "ui.notice", href = "devdocs://alpha/" .. entry.path },
      })
      eq("alpha", r.result.page.slug)
      eq("alpha", r.result.page.doc.slug)
      eq(true, r.result.page.web)
    end)
  end)

  it("an external link goes to the system opener", function()
    resolve()
    with_rig(function(rec)
      viewer.open { slug = SLUG, path = "ui.notice", mode = "page" }
      local id = support.ready(rec)
      local opened
      local real = vim.ui.open
      vim.ui.open = function(url)
        opened = url
        return true
      end
      local r = rec.peer(
        id,
        "call",
        { handler = "link", payload = { slug = SLUG, path = "ui.notice", href = "https://x.test/a" } }
      )
      vim.ui.open = real
      eq({ opened = true }, r.result)
      eq("https://x.test/a", opened)
    end)
  end)

  it("y copies the code block of the page (one block is not asked for)", function()
    resolve()
    with_rig(function(rec)
      viewer.open { slug = SLUG, path = "keys", mode = "page" }
      local id = support.ready(rec)
      local blocks = app_viewer.code_blocks(vim.split(app_viewer.page(SLUG, "keys").md, "\n", { plain = true }))
      -- the fixture page has several: pick the second, as the user would
      local real = vim.ui.select
      vim.ui.select = function(items, _, cb)
        cb(items[2])
      end
      rec.peer(id, "call", { handler = "yank", payload = { slug = SLUG, path = "keys" } })
      vim.wait(500, function()
        return vim.fn.getreg '"' ~= ""
      end, 5)
      vim.ui.select = real
      ok(#blocks >= 2, "the fixture page needs two blocks")
      eq(table.concat(blocks[2].lines, "\n"), vim.fn.getreg '"')
    end)
  end)

  it("e closes the window and opens the page as a buffer in a split", function()
    resolve()
    with_rig(function(rec)
      viewer.open { slug = SLUG, path = "levels", mode = "page" }
      local id = support.ready(rec)
      rec.peer(id, "call", { handler = "buffer", payload = { slug = SLUG, path = "levels" } })
      vim.wait(1000, function()
        return viewer.current_view() ~= nil and viewer.current_view().path == "levels" and not app_viewer.current_view()
      end, 10)
      ok(not app_viewer.current_view(), "the app window is still the current view")
      local view = viewer.current_view()
      ok(view and view.slug == SLUG, "the split viewer did not open")
      eq("page", view.mode)
    end)
  end)

  it("split and tab views, the examples and a missing core use the original viewer", function()
    resolve()
    with_rig(function(rec)
      viewer.open { slug = SLUG, path = "levels", mode = "page", view_mode = "vsplit" }
      eq(0, rec.launched)
      eq("levels", viewer.current_view().path)
      viewer.close()
      viewer.open { slug = SLUG, path = "levels", mode = "examples" }
      eq(0, rec.launched)
      viewer.close()
      config.resolve { data_dir = tmpdir(), notify = false, ui = { backend = "legacy" }, sources = config.get().sources }
      store.invalidate()
      viewer.open { slug = SLUG, path = "levels", mode = "page" }
      eq(0, rec.launched)
      ok(viewer.current_view(), "the original viewer did not open")
    end)
  end)

  it("without the binary or app_mdview there is no app: says why", function()
    resolve()
    local features = {}
    for _, name in ipairs(core.REQUIRED) do
      features[name] = true
    end
    features.app = true
    core.set { features = features }
    local app, reason = app_viewer.available()
    eq(nil, app)
    ok(reason:find("app_mdview", 1, true), tostring(reason))
  end)
end)
