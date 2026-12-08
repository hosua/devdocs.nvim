-- devdocs.core through devdocs.backend (in-process): every method, against the synchronous APIs the UI still
-- uses (same results), large inputs, stale caches, per-request config, chunking and cancel.
local support = require "support"
local lib = require "core_lib"
local backend = require "devdocs.backend"
local config = require "devdocs.config"
local core = require "devdocs.core"
local glossary = require "devdocs.ui.glossary"
local index = require "devdocs.index"
local paths = require "devdocs.paths"
local search = require "devdocs.search"
local store = require "devdocs.store"

local request, rok = lib.request, lib.ok

describe("core: methods answer like the synchronous API", function()
  local env = support.install_fixtures()

  it("hello, stats, docs_installed, meta", function()
    local hello = rok "hello"
    eq(core.PROTO, hello.proto)
    eq(vim.uv.os_getpid(), hello.pid)
    eq(store.installed(), rok "docs_installed")
    eq(store.meta "alpha", rok("meta", { slug = "alpha" }))
    local full = rok("meta", { slug = "alpha", full = true })
    ok(full.types, "full meta carries the types")
    local err = request("meta", { slug = "nope" })
    eq("not_installed", err.code)
    eq("bad_request", (request("meta", { slug = "../x" })).code)
    eq("bad_request", (request "no_such_method").code)
    local st = rok "stats"
    eq("local", st.mode)
    eq(0, st.slow)
  end)

  it("manifest and releases", function()
    local res = rok "manifest"
    eq(#env.manifest, #res.docs)
    eq(require("devdocs.manifest").cached()[1].slug, res.docs[1].slug)
    eq({ dates = {} }, rok("releases", { docs = res.docs }))
  end)

  it("groups and group_slice equal glossary.build", function()
    local tree = glossary.build("alpha", store.meta_full "alpha", store.entries "alpha")
    local g = rok("groups", { slug = "alpha" })
    eq(tree.total, g.total)
    eq(tree.flat, g.flat)
    eq(tree.name, g.name)
    eq(tree.version, g.version)
    eq(
      vim.tbl_map(function(x)
        return { name = x.name, count = #x.entries }
      end, tree.groups),
      g.groups
    )
    for _, grp in ipairs(tree.groups) do
      local s = rok("group_slice", { slug = "alpha", group = grp.name, etag = g.etag })
      eq(#grp.entries, s.total)
      eq(grp.entries, s.entries)
      eq(nil, s.stale)
    end
    local s = rok("group_slice", { slug = "alpha", group = "API", offset = 1, limit = 1, etag = "old" })
    eq(1, #s.entries)
    eq(true, s.stale)
  end)

  it("anchors and page equal index.section", function()
    for _, path in ipairs { "index#greet", "lib/text#parse", "index", "lib/text#unknown" } do
      local page, frag = paths.split_fragment(path)
      local want = store.page_anchors("alpha", page)
      eq(want, rok("anchors", { slug = "alpha", page = page }))
      local lines, start = index.section("alpha", path)
      local res = rok("page", { slug = "alpha", path = path })
      eq(lines, res.lines, path)
      eq(start, res.start, path)
      eq(nil, res.truncated)
      ok(frag == nil or frag ~= "" or true)
    end
    eq("not_found", (request("page", { slug = "alpha", path = "no/such" })).code)
  end)

  it("entries, lookup and grep equal search.*", function()
    local slugs = { "alpha", "beta~2" }
    eq(search.entries("greet", slugs, { limit = 10 }), rok("entries", { query = "greet", slugs = slugs, limit = 10 }))
    local hits, docs = search.lookup({ "greet" }, slugs, { alpha = 1 }, { limit = 5 })
    local res = rok("lookup", { cands = { "greet" }, slugs = slugs, tiers = { alpha = 1 }, limit = 5 })
    eq(backend.normalize(hits), res.hits)
    eq(docs, res.docs)
    local got
    search.grep("greet", slugs, { threads = 1 }, function(h)
      got = h
    end)
    vim.wait(10000, function()
      return got ~= nil
    end, 5)
    local g = rok("grep", { query = "greet", slugs = slugs, opts = { threads = 1 } })
    eq(backend.normalize(got), g.hits)
    ok(#g.hits > 0)
    eq("bad_request", (request("grep", { query = 1 })).code)
  end)

  it("install, update, uninstall and events", function()
    local fresh = support.install_fixtures { install = false }
    store.invalidate()
    local events = {}
    local off = backend.on_event(function(ev)
      events[#events + 1] = ev.event .. ":" .. ev.job.slug
    end)
    rok("subscribe", { topics = { "install" } })
    local res =
      rok("install", { slugs = { "alpha", "beta~2" }, docs = require("devdocs.manifest").by_slug(fresh.manifest) })
    eq(2, res.ok)
    eq("alpha", res.jobs[1].slug)
    eq(true, res.jobs[1].ok)
    ok(store.is_installed "alpha" and store.is_installed "beta~2")
    ok(vim.tbl_contains(events, "done:alpha"), vim.inspect(events))
    off()
    -- an install of what is installed answers at once
    eq(true, rok("install", { slugs = { "alpha" } }).jobs[1].ok)
    local un = rok("uninstall", { slugs = { "beta~2", "nope" } })
    eq(1, un.removed)
    eq(1, #un.errors)
    ok(not store.is_installed "beta~2")
    eq(false, store.state().enabled["beta~2"] == true)
    -- update reinstalls
    local up = rok("update", { slugs = { "alpha" } })
    eq(1, up.ok)
    eq("bad_request", (request("install", { slugs = "alpha" })).code)
  end)

  it("a cancelled grep answers cancelled", function()
    local got
    local id = backend.request("grep", { query = "greet", slugs = { "alpha" } }, nil, nil, function(err)
      got = err or "no error"
    end)
    eq(true, backend.cancel(id))
    vim.wait(5000, function()
      return got ~= nil
    end, 1)
    eq("cancelled", got.code)
  end)

  it("release drops the caches", function()
    store.entries "alpha"
    ok(store.cached_entries() > 0)
    rok "release"
    eq(0, store.cached_entries())
  end)
end)

describe("core: results are what msgpack would hand over", function()
  it("a result goes through mpack, a function in it is an error", function()
    core.methods.__echo = function(args, reply)
      reply(nil, args.value)
    end
    local res = rok(
      "__echo",
      { value = { a = setmetatable({ n = 1 }, { __index = { extra = true } }), b = { 1, vim.NIL, 3 }, c = false } }
    )
    eq(nil, res.a.extra, "a metatable does not cross the wire")
    eq(1, res.a.n)
    eq(vim.NIL, res.b[2])
    eq(false, res.c)
    local err = request("__echo", { value = { f = function() end } })
    eq("internal", err.code)
    core.methods.__echo = nil
  end)

  it("request never calls back before it returned", function()
    local sync = true
    local flagged
    backend.request("hello", {}, nil, nil, function()
      flagged = sync
    end)
    sync = false
    vim.wait(2000, function()
      return flagged ~= nil
    end, 1)
    eq(false, flagged)
  end)

  it("a deadline answers timeout and drops the late answer", function()
    core.methods.__slow = function(_, reply)
      vim.defer_fn(function()
        reply(nil, { late = true })
      end, 300)
    end
    local calls = {}
    backend.request("__slow", {}, nil, { deadline_ms = 50 }, function(err, res)
      calls[#calls + 1] = err and err.code or res
    end)
    vim.wait(800, function()
      return false
    end, 10)
    eq({ "timeout" }, calls)
    core.methods.__slow = nil
  end)
end)

describe("core: stale caches", function()
  local data = tmpdir()
  config.resolve { data_dir = data, notify = false, list = { release_dates = false } }
  store.invalidate()
  lib.install_fake("doc", { meta = { name = "One" }, entries = { { name = "a", path = "p", type = "T" } } })

  it("a meta.json written behind the cache's back is seen by the next call", function()
    eq("One", rok("meta", { slug = "doc" }).name)
    store.write_json(paths.meta_file "doc", { slug = "doc", name = "Two, longer" }, "meta")
    eq("Two, longer", rok("meta", { slug = "doc" }).name)
  end)

  it("so is a doc installed or removed behind its back", function()
    eq({ "doc" }, rok "docs_installed")
    lib.install_fake("doc2", {})
    store.write_file(paths.meta_file "doc2", vim.json.encode { slug = "doc2", version = 1 })
    eq({ "doc", "doc2" }, rok "docs_installed")
    vim.fn.delete(paths.doc_dir "doc2", "rf")
    eq({ "doc" }, rok "docs_installed")
  end)

  it("and the state file", function()
    store.update_state(function(st)
      st.enabled.x = true
      return st
    end)
    eq(true, store.state().enabled.x)
    local rec = store.read_json(paths.state_file())
    rec.enabled.x = nil
    rec.enabled.yy = true
    store.write_file(paths.state_file(), vim.json.encode(rec))
    local st = store.state()
    eq(true, st.enabled.yy)
    eq(nil, st.enabled.x)
  end)
end)

describe("core: per-request config", function()
  local data = tmpdir()
  config.resolve { data_dir = data, notify = false, list = { release_dates = false } }
  store.invalidate()
  local body = {}
  for i = 1, 3000 do
    body[i] = ("line %d of the page, long enough to matter"):format(i)
  end
  lib.install_fake("pg", { pages = { index = table.concat(body, "\n") .. "\n" } })
  local src = tmpdir()
  store.write_file(src .. "/index.json", vim.json.encode { entries = { { name = "Mine", path = "m", type = "T" } } })
  store.write_file(src .. "/m.md", "# Mine\n")

  it("max_page_kb of each request decides where its page is cut", function()
    local a = rok("page", { slug = "pg", path = "index" }, { max_page_kb = 1 })
    local b = rok("page", { slug = "pg", path = "index" }, { max_page_kb = 4096 })
    eq("max_page_kb", a.truncated)
    ok(#table.concat(a.lines, "\n") <= 1024)
    eq(nil, b.truncated)
    eq(3000, #b.lines)
    eq(#table.concat(b.lines, "\n") + 1, b.bytes)
  end)

  it("sources of each request name its local docs, and only its own", function()
    local with = rok("docs_installed", nil, { sources = { { name = "mine", path = src } } })
    ok(vim.tbl_contains(with, "mine~local"), vim.inspect(with))
    local without = rok("docs_installed", nil, { sources = {} })
    ok(not vim.tbl_contains(without, "mine~local"), vim.inspect(without))
    local g = rok("groups", { slug = "mine~local" }, { sources = { { name = "mine", path = src } } })
    eq(1, g.total)
    eq("not_installed", (request("groups", { slug = "mine~local" }, { sources = {} })).code)
  end)
end)

describe("core: large inputs", function()
  local data = tmpdir()
  config.resolve { data_dir = data, notify = false, list = { release_dates = false } }
  store.invalidate()

  it("a page over the cap is cut at the cap, over max_page_kb at max_page_kb", function()
    local line = ("x"):rep(79) .. "\n"
    local f = assert(io.open(data .. "/big.md", "wb"))
    for _ = 1, 110000 do
      f:write(line)
    end
    f:close()
    lib.install_fake("huge", { pages = { api = "" } })
    vim.uv.fs_copyfile(data .. "/big.md", paths.page_file("huge", "api"))
    local cap = rok("page", { slug = "huge", path = "api" }, { max_page_kb = 8192 })
    eq("cap", cap.truncated)
    ok(#table.concat(cap.lines, "\n") <= core.CAP_BYTES)
    ok(#table.concat(cap.lines, "\n") > core.CAP_BYTES - 200, "cut at the last line before the cap")
    eq(110000 * 80, cap.bytes, "the whole size is reported")
    local kb = rok("page", { slug = "huge", path = "api" }, { max_page_kb = 256 })
    eq("max_page_kb", kb.truncated)
    ok(#table.concat(kb.lines, "\n") <= 256 * 1024)
  end)

  it("a fragment in a page over EXACT_BYTES is a window from the anchor", function()
    local lines = {}
    for i = 1, 60000 do
      lines[i] = (i % 1000 == 1) and ("## Section " .. i) or ("text of line " .. i .. (" y"):rep(10))
    end
    lib.install_fake("win", {
      pages = { api = table.concat(lines, "\n") .. "\n" },
      anchors = { api = { s2001 = 2001 } },
    })
    local res = rok("page", { slug = "win", path = "api#s2001" })
    eq(2001, res.start)
    eq("## Section 2001", res.lines[1])
    eq(1000, #res.lines, "to the next heading of the same level")
    eq(nil, res.truncated)
  end)

  it("group_slice returns 50 000 rows, and groups of a 300 000-entry doc never hold the loop", function()
    local entries = {}
    for i = 1, 300000 do
      entries[i] = { name = "name" .. i, path = "p/" .. i, type = "T" .. (i % 5) }
    end
    lib.install_fake("many", { entries = entries })
    local s = rok("group_slice", { slug = "many", group = "T0", limit = 50000 })
    eq(50000, #s.entries)
    eq(60000, s.total)
    eq({ name = "name5", path = "p/5", type = "T0" }, s.entries[1])
    local gap = lib.max_gap(function(done)
      backend.request("groups", { slug = "many" }, nil, { deadline_ms = 60000 }, function(err, g)
        assert(not err, vim.inspect(err))
        eq(300000, g.total)
        done()
      end)
    end)
    ok(gap < 40, ("the loop was held for %.1f ms"):format(gap))
    eq(0, rok("stats").slow, "no handler's synchronous part took 20 ms")
  end)

  it("anchors of a big doc: a worker slices the first page, anchors.idx serves the rest", function()
    local anchors = {}
    for p = 1, 12000 do
      anchors["dir/page" .. p] = { ["frag-" .. p] = p, ['we"ird}'] = 7, ["pad" .. ("z"):rep(60)] = 3 }
    end
    anchors["has/brace"] = { ["a}b"] = 4, ["c:{d"] = 5 }
    lib.install_fake("bigan", { anchors = anchors })
    ok(vim.uv.fs_stat(paths.anchors_file "bigan").size > store.IDX_MIN_BYTES, "the fixture must be a big file")
    eq(nil, vim.uv.fs_stat(paths.anchors_idx_file "bigan"))
    eq(
      { ["frag-17"] = 17, ['we"ird}'] = 7, ["pad" .. ("z"):rep(60)] = 3 },
      rok("anchors", { slug = "bigan", page = "dir/page17" })
    )
    ok(
      vim.wait(20000, function()
        return vim.uv.fs_stat(paths.anchors_idx_file "bigan") ~= nil
      end, 20),
      "the worker writes anchors.idx"
    )
    eq({}, vim.fn.glob(paths.doc_dir "bigan" .. "/*.tmp", false, true), "atomic: no temp file left")
    -- from here on no process is started
    store.release()
    local real_system, started = vim.system, 0
    vim.system = function(...)
      started = started + 1
      return real_system(...)
    end
    local ok_run, e = pcall(function()
      eq({ ["a}b"] = 4, ["c:{d"] = 5 }, rok("anchors", { slug = "bigan", page = "has/brace" }))
      eq(
        { ["frag-11999"] = 11999, ['we"ird}'] = 7, ["pad" .. ("z"):rep(60)] = 3 },
        rok("anchors", { slug = "bigan", page = "dir/page11999" })
      )
      eq({}, rok("anchors", { slug = "bigan", page = "no/such/page" }))
    end)
    vim.system = real_system
    assert(ok_run, e)
    eq(0, started, "the idx answered; no worker was started")
    -- a doc rewritten under the idx makes the idx stale: the worker answers again, and the idx is rebuilt
    store.release()
    anchors["dir/page17"] = { changed = 1 }
    store.write_json(paths.anchors_file "bigan", { pages = anchors }, "anchors")
    eq({ changed = 1 }, rok("anchors", { slug = "bigan", page = "dir/page17" }))
  end)
end)
