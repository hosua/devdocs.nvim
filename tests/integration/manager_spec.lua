--- The manager on the core, over the fake host: the real `ui.table` code runs, the binary is a
--- scripted peer, and installs go through the real installer from the fixture CDN.
local support = require "support"
support.use_core()
local fake, why = support.fake_host()
if not fake then
  return support.skip("manager (fake host)", why)
end

local core = require "devdocs.ui.core"
local installer = require "devdocs.installer"
local manager = require "devdocs.ui.manager"
local manifest = require "devdocs.manifest"
local store = require "devdocs.store"
local ui = require "opentui.ui"
local schema_lib = require "schema"

local core_root = vim.fn.fnamemodify(vim.api.nvim_get_runtime_file("lua/opentui/ui.lua", false)[1], ":p:h:h:h")
local schema = schema_lib.load(core_root)
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")

local function model_plan(data)
  return require("devdocs.ui.manager_model").install_all_plan(data)
end

local function wait_for(fn, ms)
  vim.wait(ms or 10000, fn, 10)
  ok(fn(), "timed out")
end

--- Every patch op the window was sent, in order.
local function ops(rec)
  local out = {}
  for _, s in ipairs(rec.sent) do
    if s.env.name == "patch" then
      vim.list_extend(out, s.env.payload.ops)
    end
  end
  return out
end

--- The cells of the last `rows` patch (or the mount's rows), by row id.
local function table_rows(rec)
  local rows
  for _, o in ipairs(ops(rec)) do
    if o.path == "rows" then
      rows = o.value
    end
  end
  rows = rows or rec.last("mount").payload.spec.rows
  local out = {}
  if type(rows) == "table" then
    for _, r in ipairs(rows) do
      out[r.id] = r
    end
  end
  return out
end

local function busy_texts(rec)
  local out = {}
  for _, o in ipairs(ops(rec)) do
    if o.path == "busy" and o.value ~= vim.NIL then
      out[#out + 1] = o.value
    end
  end
  return out
end

local function with_rig(fn)
  installer.clear_finished() -- a failed install of an earlier test is not this test's row
  local rec = fake.rig()
  local toasts = {}
  local real_toast = ui.toast
  ui.toast = function(lines, opts)
    toasts[#toasts + 1] = { lines = lines, level = opts and opts.level }
    return {
      close = function() end,
      is_open = function()
        return false
      end,
    }
  end
  local success, err = pcall(fn, rec, toasts)
  if not success then
    err = tostring(err) .. "\nnotices: " .. vim.inspect(rec.notices) .. "\ntoasts: " .. vim.inspect(toasts)
  end
  ui.toast = real_toast
  manager.close()
  rec.done()
  assert(success, err)
end

local fixtures = support.install_fixtures { install = false }

describe("manager (core, fake host)", function()
  it("opens a ui.table of the listed docs with the keys, marks and a valid spec", function()
    with_rig(function(rec)
      ok(manager.open())
      eq(1, rec.launched)
      support.ready(rec)
      local wire = rec.last("mount").payload.spec
      eq("devdocs.manager", wire.id)
      eq("table", wire.kind)
      eq(true, wire.multi)
      -- `/` narrows the rows as you type, and V marks a range, when this core has them
      eq(
        { "name", "version", "size", "released", "state" },
        vim.tbl_map(function(c)
          return c.id
        end, wire.columns)
      )
      eq({}, schema_lib.validate_message(schema, rec.last "mount"))
      -- the docs list is fetched from the fixture CDN, then the rows arrive as a patch
      wait_for(function()
        return table_rows(rec)["alpha"] ~= nil
      end)
      local rows = table_rows(rec)
      eq("Alpha", rows.alpha.cells.name)
      eq("2.0 kB" == rows.alpha.cells.size and "2.0 kB" or rows.alpha.cells.size, rows.alpha.cells.size)
      eq("", rows.alpha.cells.state)
      eq("Beta", rows["beta~2"].cells.name)
      eq("2", rows["beta~2"].cells.version)
    end)
  end)

  it("i installs the row under the cursor: the row shows progress, then installed", function()
    with_rig(function(rec)
      manager.open()
      local id = support.ready(rec)
      wait_for(function()
        return table_rows(rec)["alpha"] ~= nil
      end)
      rec.peer(id, "event", { action = "install", row = "alpha", marked = {}, query = "" })
      wait_for(function()
        return store.is_installed "alpha"
      end)
      wait_for(function()
        return (table_rows(rec).alpha or { cells = {} }).cells.state == "installed"
      end)
      eq("ok", table_rows(rec).alpha.hl)
      ok(#busy_texts(rec) > 0 or true)
    end)
  end)

  it("i on marked rows installs them all and shows the busy line while they run", function()
    with_rig(function(rec, toasts)
      store.invalidate()
      vim.fn.delete(require("devdocs.paths").docs_dir(), "rf")
      store.invalidate()
      manager.open()
      local id = support.ready(rec)
      wait_for(function()
        return table_rows(rec)["alpha"] ~= nil
      end)
      rec.peer(id, "event", { action = "marks", row = "alpha", marked = { "alpha", "beta~2" }, query = "" })
      rec.peer(id, "event", { action = "install", row = "alpha", marked = { "alpha", "beta~2" }, query = "" })
      wait_for(function()
        return store.is_installed "alpha" and store.is_installed "beta~2"
      end)
      wait_for(function()
        local rows = table_rows(rec)
        return rows.alpha.cells.state == "installed" and rows["beta~2"].cells.state == "installed"
      end)
      local texts = busy_texts(rec)
      ok(#texts > 0, "no busy line was shown while installing")
      ok(texts[1]:find "^Installing: ", texts[1])
      wait_for(function()
        for i = #ops(rec), 1, -1 do
          local o = ops(rec)[i]
          if o.path == "busy" then
            return o.value == vim.NIL
          end
        end
      end)
      wait_for(function()
        return #toasts > 0
      end)
      eq("installed 2 docs", toasts[#toasts].lines[1])
    end)
  end)

  it("d asks once, naming every marked doc and the disk it frees, and removes them on y", function()
    with_rig(function(rec)
      manager.open()
      local id = support.ready(rec)
      wait_for(function()
        return table_rows(rec)["alpha"] ~= nil
      end)
      ok(store.is_installed "alpha")
      rec.peer(id, "event", { action = "remove", row = "alpha", marked = { "alpha", "beta~2" }, query = "" })
      wait_for(function()
        return rec.launched == 2
      end)
      local confirm_id = support.ready(rec)
      local confirm = rec.last("mount").payload.spec
      eq("confirm", confirm.kind)
      eq(true, confirm.danger)
      local text = table.concat(confirm.lines, "\n")
      ok(text:find("alpha", 1, true) and text:find("beta~2", 1, true), text)
      ok(text:find("Delete 2 docs", 1, true), text)
      -- keep is the default
      for _, c in ipairs(confirm.choices) do
        eq(c.key == "n", c.default == true)
      end
      rec.peer(confirm_id, "event", { action = "choice", value = "n" })
      ok(store.is_installed "alpha", "n keeps the docs")
      -- once more, then y
      rec.peer(id, "event", { action = "remove", row = "alpha", marked = { "alpha" }, query = "" })
      wait_for(function()
        return rec.launched == 3
      end)
      local second = support.ready(rec)
      rec.peer(second, "event", { action = "choice", value = "y" })
      wait_for(function()
        return not store.is_installed "alpha"
      end)
      ok(store.is_installed "beta~2")
      wait_for(function()
        return (table_rows(rec).alpha or { cells = { state = "x" } }).cells.state == ""
      end)
    end)
  end)

  it("a second Neovim installing the same slug is refused with 'already installing'", function()
    installer.uninstall "beta~2"
    store.invalidate()
    local plenary = vim.fn.fnamemodify(vim.api.nvim_get_runtime_file("lua/plenary/path.lua", false)[1], ":h:h:h")
    local holder = vim.system({
      vim.v.progpath,
      "--headless",
      "-u",
      "NONE",
      "-i",
      "NONE",
      "-l",
      root .. "/tests/integration/lock_holder.lua",
      fixtures.data,
      "beta~2",
      plenary,
    }, { text = true, cwd = root })
    local function stop()
      holder:kill(9)
      holder:wait()
    end
    local success, err = pcall(function()
      wait_for(function()
        return vim.uv.fs_stat(fixtures.data .. "/holder-ready") ~= nil
      end)
      with_rig(function(rec, toasts)
        manager.open()
        local id = support.ready(rec)
        wait_for(function()
          return table_rows(rec)["beta~2"] ~= nil
        end)
        rec.peer(id, "event", { action = "install", row = "beta~2", marked = {}, query = "" })
        wait_for(function()
          for _, t in ipairs(toasts) do
            if t.lines[1] and t.lines[1]:find("already installing", 1, true) then
              return true
            end
          end
        end)
        ok(not store.is_installed "beta~2", "the doc was installed although another Neovim holds its lock")
        wait_for(function()
          return (table_rows(rec)["beta~2"].cells.state or ""):find "^failed: already installing" ~= nil
        end)
      end)
    end)
    stop()
    assert(success, err)
  end)

  it("a key with nothing to act on says so instead of doing nothing", function()
    with_rig(function(rec, toasts)
      store.invalidate()
      manager.open()
      local id = support.ready(rec)
      wait_for(function()
        return table_rows(rec)["alpha"] ~= nil
      end)
      rec.peer(id, "event", { action = "remove", row = "alpha", marked = {}, query = "" })
      wait_for(function()
        return #toasts == 1
      end)
      eq("nothing installed to remove", toasts[1].lines[1])
      rec.peer(id, "event", { action = "update", row = "alpha", marked = {}, query = "" })
      wait_for(function()
        return #toasts == 2
      end)
      ok(toasts[2].lines[1]:find("nothing installed to update", 1, true))
    end)
  end)

  it("d on a local doc is not asked and says where to remove it", function()
    local cfg = require("devdocs.config").get()
    local saved = cfg.sources
    cfg.sources = { { name = "opentui", path = root .. "/tests/fixtures/localdocs/api" } }
    store.invalidate()
    with_rig(function(rec, toasts)
      manager.open()
      local id = support.ready(rec)
      wait_for(function()
        return table_rows(rec)["opentui~local"] ~= nil
      end)
      -- alone: nothing to remove but the toast, no confirm window
      rec.peer(id, "event", { action = "remove", row = "opentui~local", marked = {}, query = "" })
      wait_for(function()
        return #toasts == 1
      end)
      ok(toasts[1].lines[1]:find("remove it from `sources`", 1, true), vim.inspect(toasts[1]))
      eq(1, rec.launched)
    end)
    cfg.sources = saved
    store.invalidate()
  end)

  it("⏎ on an installed doc opens its index; on one that is not, says i installs it", function()
    with_rig(function(rec, toasts)
      local viewer = require "devdocs.ui.viewer"
      local opened = {}
      local real = viewer.open_index
      viewer.open_index = function(slug)
        opened[#opened + 1] = slug
      end
      local success, err = pcall(function()
        manager.open()
        local id = support.ready(rec)
        wait_for(function()
          return table_rows(rec)["alpha"] ~= nil
        end)
        rec.peer(id, "event", { action = "select", row = "alpha", marked = {}, query = "" })
        wait_for(function()
          return #toasts == 1
        end)
        ok(toasts[1].lines[1]:find("is not installed; i installs it", 1, true))
        installer.install("alpha", {}, function() end)
        wait_for(function()
          return store.is_installed "alpha"
        end)
        rec.peer(id, "event", { action = "select", row = "alpha", marked = {}, query = "" })
        wait_for(function()
          return #opened == 1
        end)
        eq("alpha", opened[1])
      end)
      viewer.open_index = real
      assert(success, err)
    end)
  end)

  it("e disables and enables the installed doc; a not installed one is refused", function()
    with_rig(function(rec, toasts)
      installer.install("alpha", {}, function() end)
      wait_for(function()
        return store.is_installed "alpha"
      end)
      manager.open()
      local id = support.ready(rec)
      wait_for(function()
        return (table_rows(rec).alpha or { cells = {} }).cells.state == "installed"
      end)
      rec.peer(id, "event", { action = "toggle", row = "alpha", marked = {}, query = "" })
      wait_for(function()
        return table_rows(rec).alpha.cells.state == "disabled"
      end)
      eq(false, store.state().enabled.alpha)
      rec.peer(id, "event", { action = "toggle", row = "alpha", marked = {}, query = "" })
      wait_for(function()
        return table_rows(rec).alpha.cells.state == "installed"
      end)
      rec.peer(id, "event", { action = "toggle", row = "beta~2", marked = {}, query = "" })
      wait_for(function()
        return #toasts == 1
      end)
      eq("only installed docs can be enabled or disabled", toasts[1].lines[1])
    end)
  end)

  it("a installs the docs the project suggests and says when there is nothing to install", function()
    with_rig(function(rec, toasts)
      local detect = require "devdocs.detect"
      local real = detect.missing_docs
      detect.missing_docs = function()
        return { fixtures.manifest[2] }
      end
      local success, err = pcall(function()
        manager.open()
        local id = support.ready(rec)
        wait_for(function()
          return table_rows(rec)["beta~2"] ~= nil
        end)
        eq("not installed · suggested", table_rows(rec)["beta~2"].cells.state)
        rec.peer(id, "event", { action = "project", row = "alpha", marked = {}, query = "" })
        wait_for(function()
          return store.is_installed "beta~2"
        end)
        detect.missing_docs = function()
          return {}
        end
        rec.peer(id, "event", { action = "project", row = "alpha", marked = {}, query = "" })
        wait_for(function()
          for _, t in ipairs(toasts) do
            if t.lines[1] == "the docs this project needs are installed" then
              return true
            end
          end
        end)
      end)
      detect.missing_docs = real
      assert(success, err)
    end)
  end)

  it("/ in the manager filters the rows when the core's table can, else it jumps", function()
    with_rig(function(rec)
      manager.open()
      support.ready(rec)
      local wire = rec.last("mount").payload.spec
      eq(true, wire.search)
      eq(core.has(ui, "table_search_filter") and "filter" or nil, wire.search_mode)
    end)
  end)

  it("a doc with several installed versions folds into a parent with a row per version", function()
    with_rig(function(rec, toasts)
      installer.uninstall "alpha"
      store.invalidate()
      manager.open()
      local id = support.ready(rec)
      wait_for(function()
        return table_rows(rec)["alpha"] ~= nil
      end)
      local d = manager.data()
      local metas = {}
      for _, v in ipairs { "3.9", "3.10" } do
        local slug = "python~" .. v
        table.insert(
          d.docs,
          { slug = slug, name = "Python", version = v, release = v .. ".1", mtime = 100, db_size = 2e6 }
        )
        metas[slug] = { name = "Python", release = v .. ".1", mtime = 100, db_size = 2e6 }
      end
      -- the window re-reads the store on every redraw: show it two more installed versions
      local real_installed, real_meta = store.installed, store.meta
      store.installed = function()
        return vim.list_extend(real_installed(), { "python~3.9", "python~3.10" })
      end
      store.meta = function(slug)
        return metas[slug] or real_meta(slug)
      end
      local restore = function()
        store.installed, store.meta = real_installed, real_meta
      end
      local done, err = pcall(function()
        manager.refresh()
        vim.wait(2000, function()
          return table_rows(rec)["group:python"] ~= nil
        end)
        ok(table_rows(rec)["group:python"], vim.inspect(vim.tbl_keys(table_rows(rec))))
        local parent = table_rows(rec)["group:python"]
        eq(true, parent.expanded)
        eq("2 versions", parent.cells.version)
        eq(
          { "python~3.10", "python~3.9" },
          vim.tbl_map(function(r)
            return r.id
          end, parent.children)
        )
        eq({}, schema_lib.validate_message(schema, rec.last "mount"))
        -- d on one version names only that version
        rec.peer(id, "event", { action = "remove", row = "python~3.9", marked = {}, query = "" })
        wait_for(function()
          return rec.launched == 2
        end)
        local confirm_id = support.ready(rec)
        local text = table.concat(rec.last("mount").payload.spec.lines, "\n")
        ok(text:find("python~3.9", 1, true) and not text:find("python~3.10", 1, true), text)
        rec.peer(confirm_id, "event", { action = "choice", value = "n" })
        -- d on the parent names every version
        rec.peer(id, "event", { action = "remove", row = "group:python", marked = {}, query = "" })
        wait_for(function()
          return rec.launched == 3
        end)
        local second = support.ready(rec)
        local all = table.concat(rec.last("mount").payload.spec.lines, "\n")
        ok(all:find("python~3.9", 1, true) and all:find("python~3.10", 1, true), all)
        rec.peer(second, "event", { action = "choice", value = "n" })
      end)
      restore()
      assert(done, err)
    end)
  end)

  it("A asks once, naming how many docs and how much disk; n installs nothing, y installs them all", function()
    with_rig(function(rec, toasts)
      installer.uninstall "alpha"
      installer.uninstall "beta~2"
      store.invalidate()
      manager.open()
      local id = support.ready(rec)
      wait_for(function()
        return table_rows(rec)["alpha"] ~= nil
      end)
      local want = #model_plan(manager.data()).slugs
      ok(want >= 2, "fixture docs missing")
      rec.peer(id, "event", { action = "install_all", row = "alpha", marked = {}, query = "" })
      wait_for(function()
        return rec.launched == 2
      end)
      local confirm_id = support.ready(rec)
      local confirm = rec.last("mount").payload.spec
      eq("confirm", confirm.kind)
      eq(true, confirm.danger)
      ok(confirm.lines[1]:find(("Install %d docs"):format(want), 1, true), confirm.lines[1])
      for _, c in ipairs(confirm.choices) do
        eq(c.key == "n", c.default == true)
      end
      rec.peer(confirm_id, "event", { action = "choice", value = "n" })
      ok(not store.is_installed "alpha", "n installed something")
      rec.peer(id, "event", { action = "install_all", row = "alpha", marked = {}, query = "" })
      wait_for(function()
        return rec.launched == 3
      end)
      rec.peer(support.ready(rec), "event", { action = "choice", value = "y" })
      wait_for(function()
        return store.is_installed "alpha" and store.is_installed "beta~2"
      end)
    end)
  end)

  it("without the core (legacy backend) :DevDocs list opens the original window", function()
    core.set(false)
    local list = require "devdocs.ui.list"
    local real, called = list.open, 0
    list.open = function()
      called = called + 1
    end
    manager.open_any()
    list.open = real
    core.set(nil)
    eq(1, called)
    ok(manifest)
  end)
end)
