-- Run every core method with every way of blocking trapped: vim.wait, uv.sleep, SystemObj:wait and the
-- synchronous lock wait. Any call is recorded and raises. (The static half is tests/spec/core_lint_spec.lua.)
local support = require "support"
local backend = require "devdocs.backend"
local core = require "devdocs.core"
local paths = require "devdocs.paths"
local store = require "devdocs.store"

local real_wait = vim.wait

describe("core never blocks", function()
  local env = support.install_fixtures { install = false }
  local trapped = {}

  local function trap(what)
    return function()
      trapped[#trapped + 1] = what
      error("blocking call in service code: " .. what, 2)
    end
  end

  --- fn runs with the traps set; `req` is the traps-aware blocking request of the TEST (it uses the saved
  --- vim.wait, which the product code cannot reach).
  local function with_traps(fn)
    local sync = require "devdocs.sync"
    local saved = { wait = vim.wait, sleep = vim.uv.sleep, system = vim.system, lock_wait = sync.lock_wait }
    vim.wait = trap "vim.wait"
    vim.uv.sleep = trap "uv.sleep"
    sync.lock_wait = trap "lock.wait"
    vim.system = function(...)
      local obj = saved.system(...)
      obj.wait = trap "SystemObj:wait"
      return obj
    end
    local ok_run, err = pcall(fn)
    vim.wait, vim.uv.sleep, vim.system, sync.lock_wait = saved.wait, saved.sleep, saved.system, saved.lock_wait
    assert(ok_run, err)
  end

  local function req(method, args, cfg)
    local got
    backend.request(method, args, cfg, { deadline_ms = 60000 }, function(err, res)
      got = { err = err, res = res }
    end)
    assert(
      real_wait(60000, function()
        return got ~= nil
      end, 1),
      method .. ": no answer"
    )
    assert(not got.err, method .. ": " .. vim.inspect(got.err))
    return got.res
  end

  it("answers every method with the traps set", function()
    -- a doc with a big anchors.json, so the worker path runs too
    local anchors = {}
    for p = 1, 12000 do
      anchors["dir/page" .. p] = { ["f" .. p] = p, ["pad" .. ("z"):rep(60)] = 3 }
    end
    store.write_json(paths.meta_file "bigan", { slug = "bigan", name = "bigan" }, "meta")
    store.write_file(
      paths.entries_file "bigan",
      store.encode_entries { { name = "a", path = "dir/page1", type = "T" } }
    )
    store.write_json(paths.anchors_file "bigan", { pages = anchors }, "anchors")
    store.write_file(paths.page_file("bigan", "dir/page1"), "# a\n")
    store.invalidate()
    with_traps(function()
      local by_slug = require("devdocs.manifest").by_slug(env.manifest)
      req "hello"
      req("manifest", {})
      req("releases", { docs = env.manifest, fetch = true })
      req("install", { slugs = { "alpha", "beta~2" }, docs = by_slug })
      req "docs_installed"
      req("meta", { slug = "alpha", full = true })
      req("groups", { slug = "alpha" })
      req("group_slice", { slug = "alpha", group = "API" })
      req("anchors", { slug = "alpha", page = "index" })
      req("anchors", { slug = "bigan", page = "dir/page3" }) -- the worker process
      req("page", { slug = "alpha", path = "index#greet" })
      req("entries", { query = "greet", slugs = { "alpha" } })
      req("lookup", { cands = { "greet" }, slugs = { "alpha", "beta~2" } })
      req("grep", { query = "greet", slugs = { "alpha" } })
      req("subscribe", {})
      req("release", {})
      req "stats"
      req("update", { slugs = { "alpha" } })
      req("uninstall", { slugs = { "beta~2" } })
      req("cancel", { id = 0 })
      req "quit"
    end)
    eq({}, trapped)
    eq(0, req("stats").slow)
  end)

  it("covers every method core has", function()
    -- keep this list and the one above in step: a new method must be in the run
    local want = {
      "anchors",
      "cancel",
      "docs_installed",
      "entries",
      "group_slice",
      "groups",
      "grep",
      "hello",
      "install",
      "lookup",
      "manifest",
      "meta",
      "page",
      "quit",
      "release",
      "releases",
      "stats",
      "subscribe",
      "uninstall",
      "update",
    }
    table.sort(want)
    eq(want, core.method_names())
  end)
end)
