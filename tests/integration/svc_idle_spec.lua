-- 3 + 5. Idle exit after `bye`, the dying window, and the client's lifetime (connect while a window is open,
-- `bye` when the last one closes).
local lib = require "svc_lib"

local IDLE = 1000

local function files_gone(dir)
  return vim.uv.fs_lstat(dir .. "/svc.sock") == nil
    and vim.uv.fs_lstat(dir .. "/svc.sock.dying") == nil
    and vim.uv.fs_lstat(dir .. "/svc.pid") == nil
end

describe("svc idle", function()
  it("after bye and idle_ms the service and its files are gone; not before", function()
    lib.run(function(env)
      local c = lib.client(env, { idle_ms = IDLE })
      c:window_opened()
      local pid = lib.hello(c)
      local dir = assert(c:dir(false))
      eq(true, c:state().connected)
      -- while the window is open the service stays, however long
      vim.wait(IDLE + 1200, function()
        return false
      end, 20)
      ok(lib.alive(pid), "a connected client keeps the service")
      c:window_closed()
      eq(false, c:state().connected, "bye: the channel is closed at once")
      local t0 = vim.uv.hrtime()
      vim.wait(IDLE * 0.5, function()
        return false
      end, 20)
      ok(lib.alive(pid), "the idle clock has not run out yet")
      ok(
        lib.wait(IDLE + 2000, function()
          return not lib.alive(pid)
        end),
        "gone within idle_ms + 2 s"
      )
      ok((vim.uv.hrtime() - t0) / 1e6 >= IDLE * 0.7, "not earlier than idle_ms")
      ok(files_gone(dir), "socket and pid file removed")
      eq({}, lib.procs(env))
    end)
  end)

  it("a running child keeps the service alive; it leaves idle_ms after the child ended", function()
    lib.run(function(env)
      local c = lib.client(env, { idle_ms = IDLE })
      c:window_opened()
      local pid = lib.hello(c)
      lib.exec_in_service(c, "vim.system({ 'sleep', '2.5' })")
      lib.wait(2000, function()
        return #lib.children_of(pid) == 1
      end)
      c:window_closed()
      vim.wait(IDLE + 800, function()
        return false
      end, 20)
      ok(lib.alive(pid), "the child is still running: no idle exit")
      local t0 = vim.uv.hrtime()
      ok(
        lib.wait(6000, function()
          return not lib.alive(pid)
        end),
        "exits after the child"
      )
      ok((vim.uv.hrtime() - t0) / 1e6 > 400, "idle clock started after the child ended, not before")
      eq({}, lib.procs(env), "no child left")
    end)
  end)

  it("the dying window: connects fail and retry; a client that arrived in it keeps the service", function()
    lib.run(function(env)
      local c = lib.client(env, { idle_ms = IDLE, dying_ms = 1500 })
      c:window_opened()
      local pid = lib.hello(c)
      local dir = assert(c:dir(false))
      c:window_closed()
      ok(
        lib.wait(IDLE + 2000, function()
          return vim.uv.fs_lstat(dir .. "/svc.sock.dying") ~= nil
        end),
        "the socket is hidden while the service decides"
      )
      eq(nil, vim.uv.fs_lstat(dir .. "/svc.sock"))
      -- a client that was already accepted (connected to the renamed socket) cancels the quit
      local ch = vim.fn.sockconnect("pipe", dir .. "/svc.sock.dying", { rpc = true })
      ok(ch > 0)
      ok(
        lib.wait(3000, function()
          return vim.uv.fs_lstat(dir .. "/svc.sock") ~= nil
        end),
        "the socket came back"
      )
      eq(nil, vim.uv.fs_lstat(dir .. "/svc.sock.dying"))
      ok(lib.alive(pid), "same service, quit cancelled")
      vim.fn.chanclose(ch)
      ok(
        lib.wait(IDLE + 4000, function()
          return not lib.alive(pid)
        end),
        "and it leaves later, when idle again"
      )
    end)
  end)

  it("a request in the dying window is not lost: the connect loop retries and a new service answers", function()
    lib.run(function(env)
      local c = lib.client(env, { idle_ms = IDLE, dying_ms = 1200, connect_ms = 6000 })
      c:window_opened()
      local old = lib.hello(c)
      local dir = assert(c:dir(false))
      c:window_closed()
      ok(lib.wait(IDLE + 2000, function()
        return vim.uv.fs_lstat(dir .. "/svc.sock.dying") ~= nil
      end))
      local err, res = lib.request(c, "hello", {}, nil, { deadline_ms = 8000 })
      assert(not err, vim.inspect(err))
      ok(res.pid ~= old, "the old service left; the answer is from a new one")
      eq("service", c:state().mode)
    end)
  end)
end)

describe("svc lifetime", function()
  it("a window connects, the last close sends bye", function()
    lib.run(function(env)
      local a = lib.client(env, { idle_ms = IDLE })
      local b = lib.client(env, { idle_ms = IDLE })
      eq(false, a:state().connected)
      a:window_opened()
      a:window_opened() -- two windows
      ok(
        lib.wait(5000, function()
          return a:state().connected
        end),
        "opening a window connects"
      )
      local pid = lib.hello(b)
      local _, st = lib.request(b, "stats", {})
      eq(2, st.clients)
      a:window_closed()
      eq(true, a:state().connected, "one window is still open")
      a:window_closed()
      eq(false, a:state().connected, "the last close says bye")
      local _, st2 = lib.request(b, "stats", {})
      eq(1, st2.clients, "the service sees one client left")
      eq(pid, st2.pid)
    end)
  end)

  it("a command with no window connects, then says bye after its linger", function()
    lib.run(function(env)
      local c = lib.client(env, { linger_ms = 150 })
      lib.hello(c)
      eq(true, c:state().connected)
      ok(
        lib.wait(2000, function()
          return not c:state().connected
        end),
        "bye after the last reply"
      )
    end)
  end)

  it("a window closing while a request is in flight: bye when the reply came", function()
    lib.run(function(env)
      local c = lib.client(env, { linger_ms = 50 })
      c:window_opened()
      lib.hello(c)
      local got
      c.backend.request("stats", {}, nil, nil, function()
        got = true
      end)
      c:window_closed()
      ok(lib.wait(3000, function()
        return got
      end))
      ok(lib.wait(2000, function()
        return not c:state().connected
      end))
    end)
  end)
end)
