-- 17. Children of the service (rg, installer workers, anything vim.system started) die with it, with no grace:
-- on `quit`, on `:DevDocs service stop` and on the idle exit path (which cannot happen while one runs).
local support = require "support"
local lib = require "svc_lib"
local config = require "devdocs.config"

local function start_children(env, c)
  local pid = lib.hello(c)
  local cfg = config.wire()
  cfg.search = vim.tbl_extend("force", cfg.search, { rg = lib.slow_rg(30) })
  c.backend.request("grep", { query = "greet", slugs = { "alpha" } }, cfg, { deadline_ms = 60000 }, function() end)
  lib.exec_in_service(
    c,
    "vim.system({ 'sleep', '30' }); vim.system({ vim.v.progpath, '--headless', '-u', 'NONE', '-c', 'sleep 30' })"
  )
  ok(
    lib.wait(5000, function()
      return #lib.children_of(pid) >= 3
    end),
    "rg, sleep and a worker nvim are running: " .. vim.inspect(lib.children_of(pid))
  )
  return pid, lib.children_of(pid)
end

describe("svc children", function()
  it("quit: every child of the service is dead when it is", function()
    local fx = support.install_fixtures()
    local env = lib.env()
    env.data = fx.data
    lib.run(function()
      local c = lib.client(env)
      local pid, kids = start_children(env, c)
      local err = lib.request(c, "quit", {})
      assert(not err, vim.inspect(err))
      ok(
        lib.wait(3000, function()
          return not lib.alive(pid)
        end),
        "service exited"
      )
      for _, k in ipairs(kids) do
        ok(not lib.alive(k), "child " .. k .. " is dead")
      end
      eq({}, lib.procs(env))
    end, env)
  end)

  it(":DevDocs service stop does the same", function()
    local fx = support.install_fixtures()
    local env = lib.env()
    env.data = fx.data
    lib.run(function()
      local c = lib.client(env)
      local pid, kids = start_children(env, c)
      local res
      c:stop({}, function(r)
        res = r
      end)
      ok(lib.wait(8000, function()
        return res
      end))
      eq("stopped", res[1].result)
      ok(not lib.alive(pid))
      for _, k in ipairs(kids) do
        ok(not lib.alive(k), "child " .. k .. " is dead")
      end
      eq({}, lib.procs(env))
    end, env)
  end)

  it("stop on a stuck service signals it, only because its command line is the service's", function()
    lib.run(function(env)
      local c = lib.client(env)
      local pid = lib.hello(c)
      vim.uv.kill(pid, "sigstop")
      local res
      c:stop({}, function(r)
        res = r
      end)
      ok(lib.wait(10000, function()
        return res
      end))
      eq("killed", res[1].result)
      ok(not lib.alive(pid))
      -- and a pid that is not a service is never signalled
      local sleeper = vim.system { "sleep", "30" }
      eq(false, require("devdocs.svc.client").is_service(sleeper.pid))
      sleeper:kill "sigkill"
    end)
  end)
end)
