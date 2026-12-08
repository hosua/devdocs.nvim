-- 9 (running half). What the service creates is private (0700 directories, 0600 socket and locks), and a
-- client checks the chain again before every connect: a directory that became open is not trusted.
local lib = require "svc_lib"

local uv = vim.uv
local function mode(p)
  return bit.band(assert(uv.fs_lstat(p)).mode, 511)
end

describe("svc runtime dir in use", function()
  it("0700 chain, 0600 socket and lock files, one directory for two clients", function()
    lib.run(function(env)
      local a, b = lib.client(env), lib.client(env)
      lib.hello(a)
      lib.hello(b)
      local dir = assert(a:dir(false))
      eq(dir, b:dir(false), "two clients, one path")
      eq(448, mode(dir))
      eq(448, mode(vim.fn.fnamemodify(dir, ":h")), "devdocs-<uid>")
      eq(448, mode(env.base))
      eq(uv.getuid(), uv.fs_lstat(dir).uid)
      eq(384, mode(dir .. "/svc.sock"), "socket 0600")
      eq(384, mode(dir .. "/svc.lock"))
      eq(384, mode(dir .. "/start.lock"))
      ok(#dir + #"/svc.sock" < 100)
    end)
  end)

  it("a directory that is opened up after the fact is not trusted: in-process, and no connect", function()
    lib.run(function(env)
      local c = lib.client(env, { linger_ms = 10 })
      lib.hello(c)
      local dir = assert(c:dir(false))
      ok(lib.wait(2000, function()
        return not c:state().connected
      end))
      uv.fs_chmod(dir, 493) -- 0755: another user could now reach the socket
      local msgs, orig = {}, vim.notify
      vim.notify = function(m)
        msgs[#msgs + 1] = m
      end
      local err, res = lib.request(c, "stats", {})
      vim.wait(30, function()
        return false
      end, 10)
      vim.notify = orig
      assert(not err, vim.inspect(err))
      eq("local", res.mode)
      eq(1, #msgs)
      ok(msgs[1]:find("mode 755", 1, true), msgs[1])
      uv.fs_chmod(dir, 448)
    end)
  end)

  it("the specs' services live under their own base, never the owner's runtime dir", function()
    lib.run(function(env)
      local c = lib.client(env)
      lib.hello(c)
      ok(vim.startswith(assert(c:dir(false)), env.base))
    end)
  end)
end)
