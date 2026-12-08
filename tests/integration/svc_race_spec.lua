-- 1. Many starters, one service: the flock on svc.lock lets one boot live; the spawn lock lets one client spawn.
local lib = require "svc_lib"

describe("svc race", function()
  it("8 services booted at once: exactly one stays alive and every client reaches it", function()
    lib.run(function(env)
      local c = lib.client(env)
      local dir = assert(c:dir(true))
      for _ = 1, 8 do
        assert(c:_spawn(dir))
      end
      ok(
        lib.wait(8000, function()
          return vim.uv.fs_stat(dir .. "/svc.sock") ~= nil and #lib.services(env) >= 1
        end),
        "a service came up"
      )
      -- the losers leave on their own; give them time, then it must stay at one
      ok(
        lib.wait(8000, function()
          return #lib.services(env) == 1
        end),
        "the losers exit: " .. vim.inspect(lib.services(env))
      )
      vim.wait(400, function()
        return false
      end, 20)
      eq(1, #lib.services(env), "still one")
      -- eight clients ask: one pid answers all of them
      local pids = {}
      for i = 1, 8 do
        local ci = lib.client(env)
        local err, res = lib.request(ci, "hello", {})
        assert(not err, vim.inspect(err))
        pids[i] = res.pid
      end
      eq(lib.services(env)[1], pids[1])
      for i = 2, 8 do
        eq(pids[1], pids[i])
      end
    end)
  end)

  it("8 clients start from nothing at the same time: one service, at most 2 spawns in all", function()
    lib.run(function(env)
      local cs, got = {}, {}
      for i = 1, 8 do
        cs[i] = lib.client(env)
      end
      for i = 1, 8 do
        cs[i].backend.request("hello", {}, nil, nil, function(err, res)
          got[i] = { err = err, res = res }
        end)
      end
      ok(
        lib.wait(10000, function()
          return vim.tbl_count(got) == 8
        end),
        "all answered"
      )
      local pid
      for i = 1, 8 do
        assert(not got[i].err, vim.inspect(got[i].err))
        pid = pid or got[i].res.pid
        eq(pid, got[i].res.pid, "client " .. i)
      end
      local spawns = 0
      for _, c in ipairs(cs) do
        spawns = spawns + c.spawns
      end
      ok(spawns <= 2, "the spawn lock keeps the starters to " .. spawns)
      eq({ pid }, lib.services(env))
    end)
  end)
end)
