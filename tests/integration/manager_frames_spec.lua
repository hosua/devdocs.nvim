--- Frames of the manager: installed and available docs with a mark, an install in progress, a
--- failed install, and the loading state before the docs list is known.
local support = require "support"
support.use_core()
local frames = require "frames_lib"
if not frames.core() then
  return support.skip("manager frames", "opentui-nvim is not built (make build in opentui.nvim)")
end

local installer = require "devdocs.installer"
local manager = require "devdocs.ui.manager"
local manifest = require "devdocs.manifest"
local store = require "devdocs.store"

local fixtures = support.install_fixtures()

--- The wire spec the manager opens with, given running jobs.
local function wire(jobs)
  local saved = installer.jobs
  installer.jobs = jobs or {}
  local result = frames.capture("table", function()
    manager.open()
  end)
  manager.teardown()
  installer.jobs = saved
  return result
end

describe("manager frames", function()
  ok(fixtures.data)
  -- the docs list is the fixture CDN's, read once so the manager has it from the cache
  local listed
  manifest.get(function(docs)
    listed = docs
  end, { force = true })
  vim.wait(10000, function()
    return listed ~= nil
  end)
  ok(listed, "the fixture manifest was not fetched")
  -- one doc is out of date: the manifest says it changed after it was installed
  local meta = store.meta "alpha"
  meta.mtime = 50
  store.write_json(require("devdocs.paths").meta_file "alpha", meta, "meta")
  store.invalidate()
  -- the other is available (not installed), so every state but "failed" has a row
  installer.uninstall "beta~2"
  store.invalidate()

  it("installed, out of date and available docs, then a marked row", function()
    local w = wire()
    frames.check(w, {
      { wait = "idle" },
      { frame = "manager-docs" },
      { key = " " },
      { key = "j" },
      { key = " " },
      { frame = "manager-marked" },
    }, "110x14")
  end)

  it("a doc being installed shows its progress in the row", function()
    local w =
      wire { ["beta~2"] = { slug = "beta~2", stage = "download", progress = 0.62, attempt = 1, callbacks = {} } }
    frames.check(w, { { wait = "idle" }, { frame = "manager-installing" } }, "110x14")
  end)

  it("a failed install says why in its row", function()
    local w = wire {
      ["beta~2"] = {
        slug = "beta~2",
        stage = "error",
        progress = 0,
        attempt = 1,
        err = "already installing beta~2 (locked by another Neovim (pid 4242))",
        callbacks = {},
      },
    }
    frames.check(w, { { wait = "idle" }, { frame = "manager-failed" } }, "110x14")
  end)

  it("while the docs list is not known yet it says so", function()
    local saved_cached = manifest.cached
    local saved_installed = store.installed
    manifest.cached = function()
      return nil
    end
    store.installed = function()
      return {}
    end
    local w = wire()
    manifest.cached, store.installed = saved_cached, saved_installed
    frames.check(w, { { wait = "idle" }, { frame = "manager-loading" } }, "110x14")
  end)

  it("a doc with several installed versions folds into a parent; a version is marked on its own", function()
    local model = require "devdocs.ui.manager_model"
    local function doc(v, extra)
      return vim.tbl_extend(
        "force",
        { slug = "python~" .. v, name = "Python", version = v, release = v .. ".1", mtime = 1.7e9, db_size = 6e6 },
        extra or {}
      )
    end
    local data = {
      docs = {
        doc "3.13",
        doc "3.12",
        doc "3.9",
        { slug = "lua~5.4", name = "Lua", version = "5.4", release = "5.4.1", mtime = 1.7e9, db_size = 1e6 },
      },
      installed = {
        ["python~3.12"] = { name = "Python", release = "3.12.1", mtime = 1.7e9, db_size = 6e6 },
        ["python~3.9"] = { name = "Python", release = "3.8.9", mtime = 1.6e9, db_size = 5e6 },
      },
      jobs = {},
      disabled = {},
      suggested = {},
      release_dates = {},
    }
    local rows = model.rows(data, { tree = true })
    local w = frames.capture("table", function()
      require("opentui.ui").table {
        id = "devdocs.manager",
        title = "DevDocs",
        columns = model.COLUMNS,
        rows = rows,
        multi = true,
        search = true,
        select_desc = "open",
        keys = model.keys(),
      }
    end)
    frames.check(w, {
      { wait = "idle" },
      { frame = "manager-versions" },
      { key = "j" },
      { key = " " },
      { frame = "manager-version-marked" },
    }, "110x14")
  end)
end)
