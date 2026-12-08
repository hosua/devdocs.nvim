-- 10. Version identity: a client of another build starts its own service beside the old one; the old one
-- leaves when its clients do; nothing is shared between builds.
local lib = require "svc_lib"
local build = require "devdocs.svc.build"

local IDLE = 1000

describe("svc versions", function()
  it("changing store.lua only gives a new service path; the old service dies after its clients", function()
    lib.run(function(env)
      local root = env.base .. "/plugin"
      vim.fn.mkdir(root .. "/lua", "p")
      vim.system({ "cp", "-r", build.root() .. "/lua/devdocs", root .. "/lua/devdocs" }):wait()
      local a = lib.client(env, { root = root, idle_ms = IDLE })
      a:window_opened()
      local pid_a = lib.hello(a)
      local dir_a = assert(a:dir(false))
      -- the plugin is updated on disk: store.lua only
      local f = io.open(root .. "/lua/devdocs/store.lua", "a")
      f:write "\n-- update\n"
      f:close()
      local b = lib.client(env, { root = root, idle_ms = IDLE })
      b:window_opened()
      local pid_b = lib.hello(b)
      local dir_b = assert(b:dir(false))
      ok(dir_a ~= dir_b, "new build, new directory")
      ok(pid_a ~= pid_b, "new build, new service")
      ok(lib.alive(pid_a) and lib.alive(pid_b), "both run side by side")
      eq(vim.fn.fnamemodify(dir_a, ":h"), vim.fn.fnamemodify(dir_b, ":h"), "same data dir: same hash")
      eq(2, #b:list(), "status lists both")
      -- A's client goes: its (old) service leaves, the new one is untouched
      a:window_closed()
      ok(
        lib.wait(IDLE + 3000, function()
          return not lib.alive(pid_a)
        end),
        "the old service leaves with its last client"
      )
      ok(lib.alive(pid_b), "the new service stays: B's window is open")
      eq({ pid_b }, lib.services(env), "only the new service is left")
      local _, hb = lib.request(b, "hello", {})
      eq(pid_b, hb.pid)
    end)
  end)

  it("a service's hello reports its build", function()
    lib.run(function(env)
      local c = lib.client(env)
      local err, res = lib.request(c, "hello", {})
      assert(not err, vim.inspect(err))
      eq(c:build(), res.build)
      eq(require("devdocs.core").PROTO, res.proto)
    end)
  end)

  it("a client with another data dir gets another service", function()
    lib.run(function(env)
      local a = lib.client(env)
      local b = lib.client(env, { data_dir = require("harness").tmpdir() })
      local pa, pb = lib.hello(a), lib.hello(b)
      ok(pa ~= pb)
      eq(2, #lib.services(env))
    end)
  end)
end)
