-- What the plugin keeps in memory: per-doc caches are bounded and released, big anchors files are read
-- one page at a time, a search keeps nothing but its hits, a page is cut at view.max_page_kb, and a
-- grep stops its ripgrep at max_results.
local app_viewer = require "devdocs.ui.app_viewer"
local config = require "devdocs.config"
local index = require "devdocs.index"
local paths = require "devdocs.paths"
local rank = require "devdocs.rank"
local search = require "devdocs.search"
local store = require "devdocs.store"

local function install_fake(slug, entries, pages, anchors)
  store.write_json(paths.meta_file(slug), { slug = slug, name = slug }, "meta")
  store.write_file(paths.entries_file(slug), store.encode_entries(entries))
  for page, lines in pairs(pages or {}) do
    store.write_file(paths.page_file(slug, page), table.concat(lines, "\n") .. "\n")
  end
  if anchors then
    store.write_json(paths.anchors_file(slug), { pages = anchors }, "anchors")
  end
end

local function numbered(n, prefix)
  local out = {}
  for i = 1, n do
    out[i] = { name = ("%s%d"):format(prefix, i), path = ("p/%s%d"):format(prefix, i), type = "T" }
  end
  return out
end

describe("memory: anchors", function()
  config.resolve { data_dir = tmpdir() }
  store.invalidate()
  local anchors = {}
  for p = 1, 200 do
    anchors["dir/page" .. p] = { ["frag-" .. p] = p, ['we"ird}'] = 7, other = 3 }
  end
  anchors["has/brace"] = { ["a}b"] = 4, ["c:{d"] = 5 }
  anchors["empty/page"] = {}
  install_fake("big", {}, nil, anchors)
  store.invalidate()

  it("reads one page of anchors.json without decoding the rest", function()
    eq({ ["frag-17"] = 17, ['we"ird}'] = 7, other = 3 }, store.page_anchors("big", "dir/page17"))
    eq({ ["a}b"] = 4, ["c:{d"] = 5 }, store.page_anchors("big", "has/brace"))
    eq({}, store.page_anchors("big", "empty/page"))
    eq({}, store.page_anchors("big", "no/such/page"))
    eq({}, store.page_anchors("missing-doc", "x"))
  end)

  it("answers like the whole table for every page", function()
    store.release()
    local all = store.anchors "big"
    for page, frags in pairs(all) do
      eq(frags, store.page_anchors("big", page))
    end
  end)

  it("keeps ANCHOR_PAGES decoded pages and drops them on release and invalidate", function()
    store.release()
    local first = store.page_anchors("big", "dir/page1")
    ok(rawequal(first, store.page_anchors("big", "dir/page1")), "a second ask is served from the cache")
    for p = 2, store.ANCHOR_PAGES + 2 do
      store.page_anchors("big", "dir/page" .. p)
    end
    ok(not rawequal(first, store.page_anchors("big", "dir/page1")), "the oldest page was evicted")
    local again = store.page_anchors("big", "dir/page1")
    store.invalidate "big"
    ok(not rawequal(again, store.page_anchors("big", "dir/page1")), "invalidate forgets the doc's pages")
  end)

  it("sees an anchors.json rewritten by an install after invalidate", function()
    eq({ other = 3, ["frag-5"] = 5, ['we"ird}'] = 7 }, store.page_anchors("big", "dir/page5"))
    anchors["dir/page5"] = { moved = 99 }
    store.write_json(paths.anchors_file "big", { pages = anchors }, "anchors")
    store.invalidate "big"
    eq({ moved = 99 }, store.page_anchors("big", "dir/page5"))
  end)

  it("serves index.section from a page's anchors", function()
    install_fake(
      "sec",
      { { name = "b", path = "pg#b", type = "T" } },
      { pg = { "# a", "text", "## b", "body", "## c" } },
      { pg = { b = 3 } }
    )
    store.invalidate()
    eq({ "## b", "body" }, (index.section("sec", "pg#b")))
  end)
end)

describe("memory: entries cache", function()
  config.resolve { data_dir = tmpdir() }
  store.invalidate()
  for _, slug in ipairs { "a", "b", "c" } do
    install_fake(slug, numbered(30, slug), {})
  end
  store.invalidate()

  it("stays under ENTRIES_BUDGET and always keeps the doc asked for last", function()
    local saved = store.ENTRIES_BUDGET
    store.ENTRIES_BUDGET = 70
    store.entries "a"
    store.entries "b"
    eq(60, store.cached_entries())
    store.entries "c" -- 90 > 70: the oldest (a) goes
    eq(60, store.cached_entries())
    store.ENTRIES_BUDGET = 10
    local c = store.entries "c"
    eq(30, #c) -- one doc is over the budget alone and is still kept
    eq(30, store.cached_entries())
    store.ENTRIES_BUDGET = saved
  end)

  it("names follow their entries out of the cache", function()
    store.release()
    store.names "a"
    store.release()
    eq(0, store.cached_entries())
    eq(30, #store.names "a")
  end)

  it("release drops entries but keeps meta", function()
    store.entries "a"
    store.release()
    eq(0, store.cached_entries())
    eq("a", store.meta("a").name)
    eq(30, #store.entries "a")
  end)
end)

describe("memory: meta and the index tree", function()
  local function lua_mib()
    for _ = 1, 3 do
      collectgarbage "collect"
    end
    return collectgarbage "count" / 1024
  end

  config.resolve { data_dir = tmpdir() }
  store.invalidate()
  local types = {}
  for t = 1, 300 do
    types[t] = { name = "Type " .. t, slug = "type-" .. t, count = t }
  end
  for d = 1, 150 do
    local slug = "doc" .. d
    store.write_json(paths.meta_file(slug), { slug = slug, name = slug, db_size = d, types = types }, "meta")
  end

  it("store.meta keeps the small record: `types` (97% of a meta.json) is read only for the glossary", function()
    store.invalidate()
    collectgarbage "collect"
    local before = lua_mib()
    eq(150, #store.installed())
    local grown = lua_mib() - before
    ok(grown < 1, ("150 docs of 300 types cost %.1f MiB of Lua heap"):format(grown))
    eq(nil, store.meta("doc7").types)
    eq(7, store.meta("doc7").db_size)
    eq(300, #store.meta_full("doc7").types)
    eq("Type 300", store.meta_full("doc7").types[300].name)
  end)

  it("the glossary of a doc still lists the types of its meta.json", function()
    install_fake("typed", { { name = "a", path = "a", type = "Empty" }, { name = "b", path = "b", type = "T" } })
    store.write_json(
      paths.meta_file "typed",
      { slug = "typed", name = "typed", types = { { name = "T" }, { name = "Empty" } } },
      "meta"
    )
    store.invalidate()
    local doc = app_viewer.doc "typed"
    -- entries are seen Empty first; meta.types puts T first, so the order proves meta.types was read
    eq(
      { "T", "Empty" },
      vim.tbl_map(function(g)
        return g.label
      end, doc.tree)
    )
  end)

  it("the viewer's index is the glossary's tree, built without an entry table per line", function()
    local glossary = require "devdocs.ui.glossary"
    local index_mod = require "devdocs.index"
    -- the previous builder: glossary.build over store.entries, kept here as the reference
    local function reference(slug, path)
      local entries = store.entries(slug)
      local tree = glossary.build(slug, store.meta_full(slug), entries)
      local at = path and index_mod.entry_for_path(slug, path)
      local flat, wire, i = {}, {}, 0
      local function leaf(e)
        local id = "e" .. i
        i = i + 1
        flat[#flat + 1] = { path = e.path, name = e.name }
        return { id = id, label = e.name }
      end
      for k, g in ipairs(tree.groups) do
        if #g.entries > 0 then
          local leaves, has = {}, false
          for _, e in ipairs(g.entries) do
            leaves[#leaves + 1] = leaf(e)
            has = has or e == at
          end
          if tree.flat then
            vim.list_extend(wire, leaves)
          else
            wire[#wire + 1] =
              { id = "g" .. k, label = g.name, hint = tostring(#g.entries), children = leaves, expanded = has or nil }
          end
        end
      end
      return { slug = slug, name = (store.meta(slug) or {}).name or slug, tree = wire, entries = flat }
    end
    local entries = {
      { name = "b1", path = "b#x", type = "B" },
      { name = "none", path = "n", type = "" },
      { name = "a1", path = "a", type = "A" },
      { name = "a2", path = "a#frag", type = "A" },
      { name = "b2", path = "b#y", type = "B" },
      { name = "c1", path = "c", type = "C" },
      { name = "n2", path = "n2", type = "" },
    }
    install_fake("mixed", entries)
    store.write_json(
      paths.meta_file "mixed",
      {
        slug = "mixed",
        name = "Mixed",
        types = { { name = "A" }, { name = "Unused" }, { name = "Other" }, { name = "B" } },
      },
      "meta"
    )
    install_fake("single", { { name = "x", path = "x", type = "T" }, { name = "y", path = "y#z", type = "T" } })
    store.invalidate()
    for _, case in ipairs {
      { "mixed", nil },
      { "mixed", "a#frag" },
      { "mixed", "a#other" }, -- no exact entry: the first of page a
      { "mixed", "b#y" },
      { "mixed", "c" },
      { "mixed", "n2" },
      { "mixed", "nowhere" },
      { "single", "y" },
      { "single", nil },
    } do
      store.release()
      local want = reference(case[1], case[2])
      store.release()
      eq(want, app_viewer.doc(case[1], case[2]), vim.inspect(case))
    end
    -- the scan leaves nothing in the cache
    store.release()
    app_viewer.doc "mixed"
    eq(0, store.cached_entries())
  end)

  it("release gives back what an index of 50 000 entries took (compiled traces pin the tree)", function()
    install_fake("huge", numbered(50000, "entry"))
    store.invalidate()
    jit.flush()
    local before = lua_mib()
    local doc = app_viewer.doc "huge"
    eq(50000, #doc.entries)
    doc = nil
    store.release()
    local left = lua_mib() - before
    ok(left < 2, ("%.1f MiB of Lua heap left after the index was dropped and released"):format(left))
  end)

  it("keeps no lowercased copy of every name in the tree", function()
    local glossary = require "devdocs.ui.glossary"
    local tree = glossary.build(
      "x",
      {},
      { { name = "Foo", path = "f", type = "T" }, { name = "Bar", path = "b", type = "T" } }
    )
    eq(nil, tree.groups[1].lower)
    local rows = glossary.rows(tree, glossary.new { filter = "fo" })
    eq(nil, tree.groups[1].lower, "a filter does not write into the tree")
    ok(#rows > 1, "the filter still finds Foo")
  end)
end)

describe("memory: entry search", function()
  config.resolve { data_dir = tmpdir() }
  store.invalidate()
  local docs = { "alpha", "beta", "gamma", "delta" }
  local names = {
    "map",
    "Map()",
    "hashmap",
    "array.map()",
    "std::map",
    "m_a_p",
    "find_map",
    "Mapping",
    "mxaxp",
    "unordered_map<K,V>",
    "os.path.join()",
    "path_join",
    "joinpath",
    "reduce",
    "filter",
    "mapcat",
    "xmap",
    "x",
    "ä",
    "a b",
    "abcdefgh",
    "abcdefXgh",
    "aXbXcXdXeXfXgXh",
    "readFileSync",
    "readfile",
    "read_file_sync",
  }
  for _, slug in ipairs(docs) do
    local entries = {}
    for i, n in ipairs(names) do
      entries[i] =
        { name = n .. (slug == "beta" and i % 2 == 0 and "()" or ""), path = ("%s/%d"):format(slug, i), type = "T" }
    end
    install_fake(slug, entries, {})
  end
  store.invalidate()

  local function key(h)
    return ("%s|%s|%s|%.1f"):format(h.slug, h.entry.path, h.entry.name, h.score)
  end

  it("ranks like rank.lookup over every doc, for short queries and long fuzzy ones", function()
    local tiers = { alpha = 1, beta = 2, gamma = 2, delta = 2 }
    for _, q in ipairs {
      "map",
      "MAP",
      "m",
      "x",
      "ab",
      "abcdefgh",
      "abcdefg",
      "abcdfgh",
      "readfilesync",
      "read_file",
      "std::map",
      "join",
      "pj",
      "ä",
      "a b",
      "()",
      "Map()",
      "zzz",
    } do
      local want = rank.lookup({ q }, index.sources(docs, tiers), { limit = 1000, min_score = 20 })
      local got = search.entries(q, docs, { limit = 1000 })
      eq(vim.tbl_map(key, want), vim.tbl_map(key, got), "query " .. q)
    end
  end)

  it("keeps only the best hits while scoring a query that matches thousands of lines", function()
    local many = {}
    for i = 1, 6000 do
      many[i] =
        { name = (i % 7 == 0 and "map" or "x") .. string.rep("m", i % 13) .. "map" .. i, path = "m/" .. i, type = "T" }
    end
    install_fake("many", many, {})
    store.invalidate "many"
    local one = { "many" }
    for _, q in ipairs { "map", "m", "mmmap" } do
      local want = rank.lookup({ q }, index.sources(one, { many = 1 }), { limit = 5, min_score = 20 })
      eq(vim.tbl_map(key, want), vim.tbl_map(key, search.entries(q, one, { limit = 5 })), "query " .. q)
    end
  end)

  it("keeps no entries afterwards", function()
    store.release()
    search.entries("map", docs, { limit = 50 })
    eq(0, store.cached_entries())
  end)

  it("falls back to reading the docs one at a time without ripgrep", function()
    local saved = config.get().search.rg
    config.get().search.rg = "no-such-ripgrep-binary"
    local got = search.entries("map", docs, { limit = 5 })
    config.get().search.rg = saved
    eq(5, #got)
    ok(store.cached_entries() <= store.ENTRIES_BUDGET)
  end)
end)

describe("memory: grep", function()
  local root = tmpdir()
  config.resolve { data_dir = root }
  store.invalidate()
  local pages = {}
  for i = 1, 300 do
    pages["p" .. i] = { "# p" .. i, "needle one", "needle two", "needle three", "needle four" }
  end
  install_fake("hay", numbered(1, "h"), pages)
  store.invalidate()

  it("stops at max_results hits and ends ripgrep", function()
    if vim.fn.executable "rg" ~= 1 then
      return
    end
    local got
    local proc = search.grep("needle", { "hay" }, { max_results = 7 }, function(hits)
      got = hits
    end)
    ok(
      vim.wait(10000, function()
        return got ~= nil
      end),
      "grep never returned"
    )
    eq(7, #got)
    ok(proc and proc.wait, "grep hands back the process")
    ok(proc:wait(5000).code ~= nil)
  end)
end)

describe("memory: page cut", function()
  it("leaves a page under the limit alone", function()
    local lines = { "# t", "text" }
    eq(lines, (app_viewer.limit(lines, 1000)))
    eq(lines, (app_viewer.limit(lines, 0)))
  end)

  it("cuts at a whole line, says so, and tells how much is shown", function()
    local lines = {}
    for i = 1, 100 do
      lines[i] = ("line %03d"):format(i) -- 9 bytes with its newline
    end
    local out, cut = app_viewer.limit(lines, 90)
    eq(900, cut.total)
    eq(90, cut.shown)
    eq("line 010", out[10])
    eq("", out[11])
    ok(out[12]:find("goes on", 1, true) and out[12]:find("`e`", 1, true), out[12])
    eq(12, #out)
  end)

  it("closes a code fence the cut falls in", function()
    local lines = { "# t", "```lua", "a = 1", "b = 2", "c = 3", "```", "after" }
    local out = app_viewer.limit(lines, 22)
    eq({ "# t", "```lua", "a = 1", "```" }, vim.list_slice(out, 1, 4))
    local out4 = app_viewer.limit({ "# t", "````md", "```", "x", "yyyyyyyyyyyyyyyy" }, 24)
    eq("````", out4[#out4 - 2])
  end)

  it("is applied to the page the viewer asks for, from view.max_page_kb", function()
    config.resolve { data_dir = tmpdir(), view = { max_page_kb = 1 } }
    store.invalidate()
    local body = {}
    for i = 1, 400 do
      body[i] = ("row %d of a long table"):format(i)
    end
    install_fake("long", { { name = "long", path = "long", type = "T" } }, { long = body })
    store.invalidate()
    local page = app_viewer.page("long", "long")
    ok(page.cut and page.cut.shown <= 1024 and page.cut.total > 4000, vim.inspect(page.cut))
    ok(#page.md < 1300, #page.md)
    config.resolve { data_dir = config.get().data_dir, view = { max_page_kb = 0 } }
    eq(nil, app_viewer.page("long", "long").cut)
  end)
end)
