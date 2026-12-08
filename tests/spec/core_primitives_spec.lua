-- The small non-blocking pieces core is built from: anchors.idx, try-once locks, timer-retried state
-- updates, chunked entry scans, per-request config.
local anchors_idx = require "devdocs.anchors_idx"
local config = require "devdocs.config"
local lock = require "devdocs.lock"
local paths = require "devdocs.paths"
local store = require "devdocs.store"

describe("anchors_idx", function()
  local pages = {
    ["a/b"] = { x = 1, ["we}ird"] = 2 },
    ['q"uote'] = { ["k:{"] = 3 },
    empty = {},
    z = { y = 9 },
  }
  local raw = vim.json.encode { pages = pages, version = 1 }
  local reversed = raw:gsub("^{(.*)}$", "{%1}") -- key order is whatever the encoder chose
  local text = anchors_idx.build(reversed, #reversed, 1234)

  it("lists every page with the byte range of its object", function()
    for page, frags in pairs(pages) do
      local off, len = anchors_idx.find(text, page)
      if next(frags) == nil then
        eq(nil, off, "a page without anchors (written as []) is not listed, and the pages after it still are")
        goto continue
      end
      ok(off, page .. " is listed")
      eq(frags, vim.json.decode(reversed:sub(off + 1, off + len)), page)
      ::continue::
    end
    eq(nil, anchors_idx.find(text, "no/such"))
  end)

  it("works when `version` comes before `pages`", function()
    local r2 = '{"version":1,"pages":{"p":{"a":1},"q":{"b":2}}}'
    local t2 = anchors_idx.build(r2, #r2, 5)
    local off, len = anchors_idx.find(t2, "q")
    eq({ b = 2 }, vim.json.decode(r2:sub(off + 1, off + len)))
  end)

  it("is valid only for the file it was built from", function()
    ok(anchors_idx.valid(text, { size = #reversed, mtime = { sec = 1234 } }))
    ok(not anchors_idx.valid(text, { size = #reversed + 1, mtime = { sec = 1234 } }))
    ok(not anchors_idx.valid(text, { size = #reversed, mtime = { sec = 1235 } }))
  end)
end)

describe("locks that never wait", function()
  local root = tmpdir()
  config.resolve { data_dir = root }
  store.invalidate()

  it("try_with answers busy at once when another descriptor holds the lock", function()
    vim.fn.mkdir(root .. "/locks", "p")
    local held = assert(lock.try_file(root .. "/locks/state.lock"))
    local t0 = vim.uv.hrtime()
    local ran = false
    local okw, err = lock.try_with("state", function()
      ran = true
    end)
    ok((vim.uv.hrtime() - t0) / 1e6 < 100, "it did not wait")
    eq(false, okw)
    ok(not ran)
    ok(tostring(err):find("locked", 1, true), err)
    local ok2, err2, busy = store.update_state_try(function(st)
      return st
    end)
    eq({ false, true }, { ok2, busy })
    ok(err2:find("could not lock", 1, true), err2)
    lock.release_file(held)
    ok((store.update_state_try(function(st)
      st.enabled.t = true
      return st
    end)))
  end)

  it("update_state_async retries on a timer until the lock is free, then gives up at the timeout", function()
    local held = assert(lock.try_file(root .. "/locks/state.lock"))
    local result
    store.update_state_async(function(st)
      st.enabled.after = true
      return st
    end, function(okw, err)
      result = { okw, err }
    end, 3000)
    vim.wait(150, function()
      return false
    end, 10)
    eq(nil, result, "still waiting, and the loop kept running meanwhile")
    lock.release_file(held)
    ok(vim.wait(3000, function()
      return result ~= nil
    end, 10))
    eq(true, result[1])
    eq(true, store.state().enabled.after)
    local held2 = assert(lock.try_file(root .. "/locks/state.lock"))
    local r2
    store.update_state_async(function(st)
      return st
    end, function(okw, err)
      r2 = { okw, err }
    end, 120)
    ok(vim.wait(2000, function()
      return r2 ~= nil
    end, 10))
    eq(false, r2[1])
    lock.release_file(held2)
  end)
end)

describe("chunked reads", function()
  config.resolve { data_dir = tmpdir() }
  store.invalidate()

  it("scan_entries_async visits every entry in file order and yields between slices", function()
    local entries = {}
    for i = 1, 20000 do
      entries[i] = { name = "n" .. i, path = "p/" .. i, type = (i % 3 == 0) and "" or "T" }
    end
    store.write_json(paths.meta_file "many", { slug = "many" }, "meta")
    store.write_file(paths.entries_file "many", store.encode_entries(entries))
    store.invalidate()
    local seen, finished = {}, false
    local slices = 0
    local saved = store.SLICE_MS
    store.SLICE_MS = 0 -- every 64 entries is a slice: the chunking is what is under test
    local defer = vim.defer_fn
    vim.defer_fn = function(fn, ms)
      slices = slices + 1
      return defer(fn, ms)
    end
    store.scan_entries_async("many", function(name, path, typ)
      seen[#seen + 1] = name .. "|" .. path .. "|" .. typ
    end, function(err)
      eq(nil, err)
      finished = true
    end)
    ok(vim.wait(10000, function()
      return finished
    end, 1))
    vim.defer_fn = defer
    store.SLICE_MS = saved
    eq(20000, #seen)
    eq("n1|p/1|T", seen[1])
    eq("n3|p/3|", seen[3])
    ok(slices > 100, "it yielded " .. slices .. " times")
    -- the same entries as scan_entries
    local want = {}
    store.scan_entries("many", function(n, p, t)
      want[#want + 1] = n .. "|" .. p .. "|" .. t
    end)
    eq(want, seen)
  end)

  it("read_file_async reads a file, and says missing for a missing one", function()
    local f = tmpdir() .. "/x.txt"
    store.write_file(f, ("abc\n"):rep(100000))
    local got, miss
    store.read_file_async(f, function(c)
      got = c
    end)
    store.read_file_async(f .. ".nope", function(c, err)
      miss = { c, err }
    end)
    ok(vim.wait(5000, function()
      return got and miss
    end, 1))
    eq(400000, #got)
    eq({ nil, "missing" }, { miss[1], miss[2] })
  end)
end)

describe("config.scoped", function()
  config.resolve { data_dir = tmpdir(), view = { max_page_kb = 77 } }

  it("lays a request's config over this one for the call only", function()
    eq(77, config.get().view.max_page_kb)
    local seen = config.scoped(
      { max_page_kb = 5, search = { rg = "myrg" }, sources = { { name = "n", path = "/x" } } },
      function()
        return {
          config.get().view.max_page_kb,
          config.get().search.rg,
          #config.get().sources,
          config.get().search.max_results,
        }
      end
    )
    eq({ 5, "myrg", 1, 200 }, seen)
    eq(77, config.get().view.max_page_kb)
    eq("rg", config.get().search.rg)
    local okp = pcall(config.scoped, { max_page_kb = 1 }, function()
      error "boom"
    end)
    eq(false, okp)
    eq(77, config.get().view.max_page_kb, "restored after an error")
  end)

  it("wire() is plain data", function()
    local w = config.wire()
    eq(w, vim.mpack.decode(vim.mpack.encode(w)))
  end)
end)
