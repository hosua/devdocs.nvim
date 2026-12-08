-- 14 (remote half). The same calls through backend.local and through the service return identical results
-- (deep-equal after msgpack), errors included; and the per-request config (max_page_kb, sources) is the
-- requester's own, not the service's.
local support = require "support"
local lib = require "svc_lib"
local backend = require "devdocs.backend"
local config = require "devdocs.config"

--- the same request through both backends: err, res
local function both(c, method, args, cfg, opts)
  local lerr, lres
  local done
  backend["local"].request(method, args, cfg, opts, function(err, res)
    lerr, lres, done = err, res, true
  end)
  assert(vim.wait(30000, function()
    return done
  end, 1))
  local rerr, rres = lib.request(c, method, args, cfg, opts)
  return { lerr, lres }, { rerr, rres }
end

describe("svc parity: local vs service", function()
  local fx = support.install_fixtures()
  local env = lib.env()
  env.data = fx.data
  local c

  local function same(method, args, cfg, opts)
    local l, r = both(c, method, args, cfg or config.wire(), opts)
    eq(l, r, method .. " " .. vim.inspect(args))
    return r[2], r[1]
  end

  it("every method and error code answers the same", function()
    lib.run(function()
      c = lib.client(env)
      local hello_l, hello_r = both(c, "hello", {}, config.wire())
      eq(hello_l[2].proto, hello_r[2].proto)
      same "docs_installed"
      same("meta", { slug = "alpha" })
      same("meta", { slug = "alpha", full = true })
      same("meta", { slug = "nope" })
      same("meta", { slug = "../x" })
      same("manifest", {})
      same("releases", { docs = fx.manifest })
      local g = same("groups", { slug = "alpha" })
      for _, grp in ipairs(g.groups) do
        same("group_slice", { slug = "alpha", group = grp.name, etag = g.etag })
      end
      same("group_slice", { slug = "alpha", group = "API", offset = 1, limit = 1, etag = "old" })
      for _, path in ipairs { "index#greet", "lib/text#parse", "index", "lib/text#unknown", "no/such" } do
        same("page", { slug = "alpha", path = path })
      end
      same("anchors", { slug = "alpha", page = "index" })
      same("entries", { query = "greet", slugs = { "alpha", "beta~2" }, limit = 10 })
      same("entries", { query = "zzzzz", slugs = { "alpha" }, limit = 10 })
      same("lookup", { cands = { "greet" }, slugs = { "alpha", "beta~2" }, tiers = { alpha = 1 }, limit = 5 })
      local g1 = same("grep", { query = "greet", slugs = { "alpha", "beta~2" }, opts = { threads = 1 } })
      ok(#g1.hits > 0, "grep found something")
      same("grep", { query = "no-such-text-anywhere", slugs = { "alpha" }, opts = { threads = 1 } })
      same("grep", { query = 1 })
      same "no_such_method"
      same("install", { slugs = "alpha" })
      same("install", { slugs = { "alpha" } }) -- installed already
      same("cancel", { id = 12345 })
      same "release"
      same("subscribe", { topics = { "install" } })
    end, env)
  end)

  it("the config is the requester's: max_page_kb and sources differ per client, one service", function()
    lib.run(function()
      local a, b = lib.client(env), lib.client(env)
      local big = {}
      for i = 1, 600 do
        big[#big + 1] = ("line %d with some filler text to make the page longer than one kilobyte"):format(i)
      end
      local src = env.base .. "/src"
      vim.fn.mkdir(src, "p")
      local cfg_a, cfg_b = config.wire(), config.wire()
      cfg_a.max_page_kb, cfg_b.max_page_kb = 1, 4096
      -- write a long page into alpha
      local paths = require "devdocs.paths"
      require("devdocs.store").write_file(paths.page_file("alpha", "long"), table.concat(big, "\n"))
      local ea, ra = lib.request(a, "page", { slug = "alpha", path = "long" }, cfg_a)
      local eb, rb = lib.request(b, "page", { slug = "alpha", path = "long" }, cfg_b)
      assert(not ea and not eb, vim.inspect { ea, eb })
      eq("max_page_kb", ra.truncated)
      eq(nil, rb.truncated)
      ok(#ra.lines < #rb.lines)
      eq(lib.hello(a), lib.hello(b), "one service for both")
      -- and the local backend agrees with each
      local l1 = both(a, "page", { slug = "alpha", path = "long" }, cfg_a)
      eq(l1[2].lines, ra.lines)
    end, env)
  end)
end)
