-- Fallback: the in-process backend answers when the service cannot be used, with one WARN, no leftover
-- process and no retry storm. "Always the service" otherwise.
local lib = require "svc_lib"
local config = require "devdocs.config"

local uid = vim.uv.getuid()

--- run `fn` with vim.notify captured; returns the messages
local function capture(fn)
  local msgs, orig = {}, vim.notify
  vim.notify = function(msg)
    msgs[#msgs + 1] = msg
  end
  local ok_, err = xpcall(fn, debug.traceback)
  vim.wait(30, function()
    return false
  end, 10)
  vim.notify = orig
  if not ok_ then
    error(err, 0)
  end
  return msgs
end

describe("svc fallback to in-process", function()
  it("service.mode = never: in-process, nothing started, no directory", function()
    lib.run(function(env)
      config.resolve { data_dir = env.data, notify = false, service = { mode = "never" } }
      local c = lib.client(env)
      local err, res = lib.request(c, "stats", {})
      assert(not err, vim.inspect(err))
      eq("local", res.mode)
      eq("local", c:state().mode)
      eq(0, c.spawns)
      eq({}, lib.procs(env))
      eq({}, vim.fn.glob(env.base .. "/devdocs-*", false, true))
      config.resolve { data_dir = env.data, notify = false }
    end)
  end)

  it("no safe runtime directory (pre-created 0755 /tmp dir): one WARN, in-process, nothing spawned", function()
    lib.run(function(env)
      config.resolve { data_dir = env.data, notify = false }
      local tmp = env.base .. "/tmp"
      vim.fn.mkdir(tmp .. "/devdocs-" .. uid, "p", "0755")
      vim.uv.fs_chmod(tmp, 448)
      vim.uv.fs_chmod(tmp .. "/devdocs-" .. uid, 493)
      local c = lib.client(env, { rundir = { env = {}, run_user = false, tmp = tmp } })
      local msgs = capture(function()
        for _ = 1, 3 do
          local err, res = lib.request(c, "stats", {})
          assert(not err, vim.inspect(err))
          eq("local", res.mode)
        end
      end)
      eq(1, #msgs, vim.inspect(msgs))
      ok(msgs[1]:find("mode 755", 1, true), msgs[1])
      eq(0, c.spawns)
      eq({}, lib.procs(env))
    end)
  end)

  it("a symlinked /tmp/devdocs-<uid> is refused the same way", function()
    lib.run(function(env)
      local tmp = env.base .. "/tmp"
      vim.fn.mkdir(tmp, "p", "0700")
      local target = env.base .. "/elsewhere"
      vim.fn.mkdir(target, "p", "0700")
      vim.uv.fs_symlink(target, tmp .. "/devdocs-" .. uid)
      local c = lib.client(env, { rundir = { env = {}, run_user = false, tmp = tmp } })
      local msgs = capture(function()
        local err, res = lib.request(c, "stats", {})
        assert(not err, vim.inspect(err))
        eq("local", res.mode)
      end)
      eq(1, #msgs)
      ok(msgs[1]:find("link", 1, true), msgs[1])
      eq({}, vim.fn.glob(target .. "/*", false, true), "nothing was created behind the symlink")
    end)
  end)

  it("a service that cannot start (no boot script): in-process after the connect limit, no process left", function()
    lib.run(function(env)
      local root = env.base .. "/broken-plugin"
      vim.fn.mkdir(root .. "/lua/devdocs", "p")
      local c = lib.client(env, { root = root, connect_ms = 700 })
      local msgs = capture(function()
        local err, res, ms = lib.request(c, "stats", {})
        assert(not err, vim.inspect(err))
        eq("local", res.mode)
        ok(ms < 1900, "answered within the default deadline: " .. ms)
      end)
      eq(1, #msgs)
      ok(msgs[1]:find("did not come up", 1, true), msgs[1])
      ok(
        lib.wait(3000, function()
          return #lib.procs(env) == 0
        end),
        "the failed spawns exited: " .. vim.inspect(lib.procs(env))
      )
    end)
  end)

  it("after a failed connect the next requests go in-process at once (no retry storm), then it tries again", function()
    lib.run(function(env)
      local root = env.base .. "/broken-plugin"
      vim.fn.mkdir(root .. "/lua/devdocs", "p")
      local c = lib.client(env, { root = root, connect_ms = 500 })
      capture(function()
        lib.request(c, "stats", {})
        local spawns = c.spawns
        local _, _, ms = lib.request(c, "stats", {})
        ok(ms < 100, "answered at once: " .. ms)
        eq(spawns, c.spawns)
      end)
    end)
  end)

  it("a service that speaks another protocol is refused: in-process for the session", function()
    lib.run(function(env)
      local core = require "devdocs.core"
      local a = lib.client(env)
      lib.hello(a) -- the service is up (proto 1)
      local keep = core.PROTO
      core.PROTO = 99 -- this client now claims another one
      local b = lib.client(env)
      local msgs = capture(function()
        local err, res = lib.request(b, "stats", {})
        assert(not err, vim.inspect(err))
        eq("local", res.mode)
      end)
      core.PROTO = keep
      eq("local", b:state().mode)
      ok(b:state().reason:find("protocol", 1, true), b:state().reason)
      eq(1, #msgs)
      eq(1, #lib.services(env), "the service itself is untouched")
    end)
  end)
end)
