-- 2. A crashed service (kill -9) leaves a stale socket; the next request starts a new one. An install asked
-- twice for the same slug joins the running job.
local support = require "support"
local lib = require "svc_lib"
local config = require "devdocs.config"

describe("svc crash", function()
  it("kill -9: stale socket, the next request respawns a new service (new pid)", function()
    lib.run(function(env)
      local c = lib.client(env)
      local old = lib.hello(c)
      local dir = assert(c:dir(false))
      vim.uv.kill(old, "sigkill")
      ok(
        lib.wait(3000, function()
          return not lib.alive(old)
        end)
      )
      ok(vim.uv.fs_lstat(dir .. "/svc.sock") ~= nil, "the socket file is left behind")
      eq(false, require("devdocs.svc.client").service_alive(dir), "the kernel dropped the flock")
      local err, res = lib.request(c, "hello", {})
      assert(not err, vim.inspect(err))
      ok(res.pid ~= old, "a new service answered")
      eq({ res.pid }, lib.services(env))
      eq(2, c.spawns)
    end)
  end)

  it("a second client after the crash joins the same new service", function()
    lib.run(function(env)
      local a, b = lib.client(env), lib.client(env)
      local old = lib.hello(a)
      lib.hello(b)
      vim.uv.kill(old, "sigkill")
      lib.wait(3000, function()
        return not lib.alive(old)
      end)
      local pa, pb = lib.hello(a), lib.hello(b)
      eq(pa, pb)
      ok(pa ~= old)
    end)
  end)

  it("an install asked twice for one slug joins the running job", function()
    local fx = support.install_fixtures { install = false }
    local env = lib.env()
    env.data = fx.data
    lib.run(function()
      local a, b = lib.client(env), lib.client(env)
      lib.hello(a)
      lib.hello(b)
      local cfg = config.wire()
      local docs = require("devdocs.manifest").by_slug(fx.manifest)
      local got = {}
      for name, c in pairs { a = a, b = b } do
        c.backend.request("install", { slugs = { "alpha" }, docs = docs }, cfg, nil, function(err, res)
          got[name] = { err = err, res = res }
        end)
      end
      ok(
        lib.wait(30000, function()
          return got.a and got.b
        end),
        "both installs answered"
      )
      assert(not got.a.err, vim.inspect(got.a.err))
      assert(not got.b.err, vim.inspect(got.b.err))
      eq(true, got.a.res.jobs[1].ok)
      eq(true, got.b.res.jobs[1].ok)
      ok(
        (got.a.res.jobs[1].joined == true) ~= (got.b.res.jobs[1].joined == true),
        "exactly one of them joined the other's job"
      )
      require("devdocs.store").invalidate()
      ok(require("devdocs.store").is_installed "alpha")
    end, env)
  end)
end)
