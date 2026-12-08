-- 8 and 11. Installs through the shared service: one writer per slug across every client (and the in-process
-- fallback), an install that outlives its client, kill -9 releasing the lock, events to every subscriber and
-- the hook and toast on the clients that asked, a resubscribe after a reconnect, per-request install options,
-- startup paths that never connect, and a grep that can be cancelled. Every install uses file:// fixtures,
-- a throwaway data dir and a throwaway runtime dir; the real ones are never touched.
local support = require "support"
local lib = require "svc_lib"
local config = require "devdocs.config"
local backend = require "devdocs.backend"
local installer = require "devdocs.installer"
local install_client = require "devdocs.svc.install"
local lock = require "devdocs.lock"
local store = require "devdocs.store"

local uv = vim.uv
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")
local cdnlib = dofile(root .. "/tests/fixtures/cdn.lua")

local function script(path, body)
  vim.fn.writefile(vim.split("#!/bin/sh\n" .. body, "\n", { plain = true }), path)
  uv.fs_chmod(path, 493)
  return path
end

--- A `tar` that waits (up to 60 s) for <dir>/go before it runs: the install stays in its extract stage
--- until the spec says so, with no sleeps in the spec.
local function gate()
  local dir = tmpdir()
  local g = { dir = dir }
  g.tar = script(
    dir .. "/tar",
    ('touch "%s/started.$$"\nn=0\nwhile [ ! -e "%s/go" ] && [ $n -lt 1200 ]; do sleep 0.05; n=$((n+1)); done\nexec tar "$@"\n'):format(
      dir,
      dir
    )
  )
  function g.started()
    return #vim.fn.glob(dir .. "/started.*", false, true) > 0
  end
  function g.go()
    vim.fn.writefile({ "go" }, dir .. "/go")
  end
  return g
end

--- Everything a spec needs: fixtures (nothing installed), a runtime dir, this Neovim's config pointing at them.
local function setup(extra_install, extra)
  local fx = support.install_fixtures { install = false }
  local env = lib.env()
  env.data = fx.data
  local install = vim.tbl_extend("force", cdnlib.config(fx.cdn), extra_install or {})
  config.resolve(vim.tbl_extend("force", {
    data_dir = fx.data,
    notify = false,
    install = install,
    import = { import_only = true },
    list = { release_dates = false },
  }, extra or {}))
  store.invalidate()
  return fx, env
end

--- Run `fn` and always leave the backend and the client module as they were.
local function run(env, fn)
  lib.run(function()
    local ok_, err = xpcall(fn, debug.traceback)
    backend.use(nil)
    install_client._reset()
    if not ok_ then
      error(err, 0)
    end
  end, env)
end

local function install_req(c, slugs, opts, cfg)
  local got
  c.backend.request(
    "install",
    { slugs = slugs, opts = opts },
    cfg or config.wire(),
    { deadline_ms = 60000 },
    function(err, res)
      got = { err = err, res = res }
    end
  )
  return function()
    return got
  end
end

local function read_json(path)
  local f = io.open(path, "rb")
  if not f then
    return nil
  end
  local s = f:read "*a"
  f:close()
  local ok_, v = pcall(vim.json.decode, s)
  return ok_ and v or nil
end

local function installed(data, slug)
  local meta = read_json(data .. "/docs/" .. slug .. "/meta.json")
  return meta ~= nil and meta.slug == slug
end

describe("svc install: one writer, outliving the client", function()
  it("a client that quits mid-install does not stop it: the service finishes, then idles out", function()
    local g = gate()
    local fx, env = setup { tar = g.tar }
    run(env, function()
      local c = lib.client(env, { idle_ms = 1000 })
      local pid = lib.hello(c)
      local answer = install_req(c, { "alpha" })
      ok(
        lib.wait(10000, function()
          return g.started()
        end),
        "the install reached its extract stage"
      )
      c:close() -- the client quits mid-install
      -- idle_ms (1 s) plus its poll and the dying window (0.2 s) is well inside this: a service that ignored the job would be gone by now
      vim.wait(3200, function()
        return not lib.alive(pid)
      end, 20)
      ok(lib.alive(pid), "the service is still running the install")
      eq(false, installed(fx.data, "alpha"))
      g.go()
      ok(
        lib.wait(15000, function()
          return installed(fx.data, "alpha")
        end),
        "the install finished without its client"
      )
      store.invalidate()
      eq(true, store.state().enabled.alpha, "enabled in state.json")
      eq({}, vim.fn.glob(fx.data .. "/tmp/*", false, true), "staging dir cleaned")
      ok(
        lib.wait(8000, function()
          return not lib.alive(pid)
        end),
        "and then it idles out"
      )
      eq({}, lib.procs(env))
      eq("cancelled", answer().err.code, "the quit client's own request was dropped, not the job")
    end)
  end)

  it("a job waiting out a retry backoff keeps the service alive: nothing runs, but it is not done", function()
    local fx0 = tmpdir()
    local flag = fx0 .. "/failed-once"
    -- the first curl fails like a refused connection (exit 7, a retried error), the next ones are curl
    local curl = script(
      fx0 .. "/curl",
      ('if [ ! -e "%s" ]; then touch "%s"; echo refused >&2; exit 7; fi\nexec curl "$@"\n'):format(flag, flag)
    )
    local fx, env = setup { curl = curl }
    run(env, function()
      local c = lib.client(env, { idle_ms = 1000 })
      local pid = lib.hello(c)
      install_req(c, { "alpha" })
      ok(
        lib.wait(10000, function()
          return uv.fs_stat(flag) ~= nil
        end),
        "the first download failed"
      )
      c:close()
      -- backoff(1) = 2 s with no child and no active job: idle_ms (1 s) passes inside it
      ok(
        lib.wait(20000, function()
          return installed(fx.data, "alpha")
        end),
        "the retry ran: the service stayed alive through the backoff"
      )
      ok(lib.wait(8000, function()
        return not lib.alive(pid)
      end))
    end)
  end)

  it("joins by slug, answers busy to another service's request, and keeps an in-process attempt out", function()
    local g = gate()
    local fx, env = setup { tar = g.tar }
    run(env, function()
      local c1 = lib.client(env)
      local c2 = lib.client(env)
      local one = install_req(c1, { "alpha" })
      ok(lib.wait(10000, function()
        return g.started()
      end))
      local two = install_req(c2, { "alpha" })
      lib.hello(c2) -- answered after the install request above was handled (same channel, one thread)
      -- startup path of a Neovim that has no service: same slug, same data dir
      local cb_ok, cb_err
      installer.install(
        "alpha",
        { in_process = true, install = { tar = "tar" }, doc = cdnlib.DOCS[1] },
        function(ok_, err)
          cb_ok, cb_err = ok_, err
        end
      )
      ok(lib.wait(10000, function()
        return cb_ok ~= nil
      end))
      eq(false, cb_ok)
      ok(tostring(cb_err):find "^already installing alpha", cb_err)
      -- a service of another build on the same data dir: busy, not a second download
      local other = lib.client(env, { build = "other-build" })
      local err3 = lib.request(other, "install", { slugs = { "alpha" } }, config.wire(), { deadline_ms = 20000 })
      eq("busy", err3 and err3.code, vim.inspect(err3))
      eq(2, #lib.services(env), "two services, one writer")
      ok(#vim.fn.glob(fx.data .. "/tmp/alpha.*", false, true) == 1, "the running job's staging dir is untouched")
      eq(nil, one(), "still running")
      g.go()
      ok(lib.wait(20000, function()
        return one() and two()
      end))
      eq(true, one().res.jobs[1].ok)
      eq(nil, one().res.jobs[1].joined)
      eq(true, two().res.jobs[1].ok, vim.inspect(two()))
      eq(true, two().res.jobs[1].joined, "the second request joined the running job")
      eq(true, installed(fx.data, "alpha"))
    end)
  end)

  it("kill -9 of the service releases the slug lock at once, and the next writer sweeps its staging dir", function()
    local g = gate()
    local fx, env = setup { tar = g.tar }
    run(env, function()
      local c = lib.client(env)
      local pid = lib.hello(c)
      install_req(c, { "alpha" })
      ok(lib.wait(10000, function()
        return g.started()
      end))
      local h, why = lock.try "install.alpha"
      eq(nil, h, "the service holds it while it installs")
      ok(tostring(why):find "locked by another Neovim", why)
      uv.kill(pid, "sigkill")
      ok(lib.wait(5000, function()
        return not lib.alive(pid)
      end))
      ok(#lib.procs(env) > 0, "the worker of the dead service is still around: the lock is not theirs")
      local h2 = lock.try "install.alpha"
      ok(h2, "released by the kernel with the process")
      lock.release(h2)
      ok(#vim.fn.glob(fx.data .. "/tmp/alpha.*", false, true) == 1, "kill -9 left its staging dir")
      local done_ok, done_err
      installer.install("alpha", { in_process = true, install = { tar = "tar" } }, function(ok_, err)
        done_ok, done_err = ok_, err
      end)
      ok(lib.wait(15000, function()
        return done_ok ~= nil
      end))
      eq(true, done_ok, done_err)
      eq({}, vim.fn.glob(fx.data .. "/tmp/*", false, true), "the dead worker's staging dir is swept")
    end)
  end)
end)

describe("svc install: events, hooks and toasts", function()
  local function child_env(env, fx, out, role, extra)
    return vim.tbl_extend("force", {
      PATH = vim.env.PATH,
      HOME = env.base .. "/home",
      XDG_RUNTIME_DIR = env.base,
      XDG_DATA_HOME = env.base .. "/xdg-data",
      XDG_STATE_HOME = env.base .. "/xdg-state",
      XDG_CONFIG_HOME = env.base .. "/xdg-config",
      XDG_CACHE_HOME = env.base .. "/xdg-cache",
      SVC_ROOT = root,
      SVC_DATA = fx.data,
      SVC_CDN = fx.cdn,
      SVC_OUT = out,
      SVC_ROLE = role,
      PLENARY_DIR = vim.env.PLENARY_DIR,
      POPUP_DIR = vim.env.POPUP_DIR,
      DD_RUN = env.base .. "/marker", -- lets the teardown find the child too
    }, extra or {})
  end

  local function spawn(env, fx, out, role, extra)
    vim.fn.mkdir(out, "p")
    local cmd = {
      vim.v.progpath,
      "--headless",
      "-u",
      "NONE",
      "-i",
      "NONE",
      "-l",
      root .. "/tests/integration/svc_install_child.lua",
    }
    local done
    local obj = vim.system(
      cmd,
      { env = child_env(env, fx, out, role, extra), clear_env = true, text = true, timeout = 90000 },
      function(res)
        done = res
      end
    )
    return {
      obj = obj,
      out = out,
      finished = function()
        return done
      end,
    }
  end

  local function lines(path)
    local f = io.open(path, "rb")
    if not f then
      return {}
    end
    local out = {}
    for l in f:lines() do
      out[#out + 1] = l
    end
    f:close()
    return out
  end

  it(
    "events reach every subscriber; the toast and on_install run once on each client that asked, on no other",
    function()
      local g = gate()
      local hooked = {}
      local fx, env = setup({}, {
        notify = true,
        hooks = {
          on_install = function(slug)
            hooked[#hooked + 1] = slug
          end,
        },
      })
      local toasts = {}
      local real_notify = vim.notify
      vim.notify = function(msg)
        toasts[#toasts + 1] = msg
      end
      local ran, rerr = pcall(run, env, function()
        local base = tmpdir()
        local watcher = spawn(env, fx, base .. "/watcher", "watcher")
        ok(
          lib.wait(30000, function()
            return #lines(base .. "/watcher/ready") > 0
          end),
          "the watcher is connected and subscribed"
        )
        local asker = spawn(env, fx, base .. "/asker", "asker", { SVC_SLUGS = "alpha", SVC_TAR = g.tar })
        ok(
          lib.wait(30000, function()
            return g.started()
          end),
          "the asker's install is running in the service"
        )
        -- this Neovim (a third client) asks for the same slug: it joins
        local c = lib.client(env)
        backend.use(c.backend)
        install_client.reattach()
        local result
        installer.install("alpha", { doc = cdnlib.DOCS[1] }, function(ok_, err)
          result = { ok_, err }
        end)
        lib.hello(c) -- the install request was handled (and joined) before this answer
        g.go()
        ok(
          lib.wait(30000, function()
            return result ~= nil and asker.finished() ~= nil
          end),
          "both answers"
        )
        eq(true, result[1], tostring(result[2]))
        vim.wait(500, function()
          return false
        end, 20)
        vim.fn.writefile({ "x" }, base .. "/watcher/stop")
        ok(lib.wait(20000, function()
          return watcher.finished() ~= nil
        end))
        -- the client that asked first
        eq({ "alpha" }, lines(base .. "/asker/hooks.txt"), "asker: on_install once")
        local asker_toasts = lines(base .. "/asker/notify.txt")
        eq(1, #asker_toasts, vim.inspect(asker_toasts))
        ok(asker_toasts[1]:find "^devdocs: installed alpha %(%d+ pages", asker_toasts[1])
        local own = lines(base .. "/asker/own.txt")
        ok(vim.tbl_contains(own, "start:alpha") and vim.tbl_contains(own, "done:alpha"), vim.inspect(own))
        -- this Neovim joined the job
        eq({ "alpha" }, hooked, "joined client: on_install once")
        eq(1, #toasts, vim.inspect(toasts))
        -- the watcher asked for nothing: it hears the events, runs nothing
        eq({}, lines(base .. "/watcher/hooks.txt"))
        eq({}, lines(base .. "/watcher/notify.txt"))
        eq({}, lines(base .. "/watcher/own.txt"))
        local raw = lines(base .. "/watcher/raw.txt")
        ok(vim.tbl_contains(raw, "install:start:alpha"), vim.inspect(raw))
        ok(vim.tbl_contains(raw, "install:done:alpha"), vim.inspect(raw))
      end)
      vim.notify = real_notify
      assert(ran, rerr)
    end
  )

  it("subscriptions are sent again after a bye and after the service was killed and respawned", function()
    local fx, env = setup()
    run(env, function()
      local c = lib.client(env)
      local seen = {}
      c.backend.on_event(function(ev)
        seen[#seen + 1] = ev.event .. ":" .. ev.job.slug
      end)
      local function wait_done(slug, from)
        return lib.wait(20000, function()
          for i = from + 1, #seen do
            if seen[i] == "done:" .. slug then
              return true
            end
          end
        end)
      end
      local d = lib.client(env)
      local old = lib.hello(c)
      lib.hello(d)
      local function ask(slug, force)
        local from = #seen
        local err = lib.request(d, "install", { slugs = { slug }, opts = { force = force } }, config.wire(), {
          deadline_ms = 30000,
        })
        assert(not err, vim.inspect(err))
        return from
      end
      local from = ask "alpha"
      ok(wait_done("alpha", from), "first connection: " .. vim.inspect(seen))
      -- the service dies; both clients reconnect to a new one
      uv.kill(old, "sigkill")
      ok(lib.wait(5000, function()
        return not lib.alive(old)
      end))
      local err, res = lib.request(c, "hello", {}, nil, { deadline_ms = 20000 })
      assert(not err, vim.inspect(err))
      ok(res.pid ~= old, "a new service")
      from = ask "beta~2"
      ok(wait_done("beta~2", from), "after a respawn: " .. vim.inspect(seen))
      -- bye (a window closed), then the next request connects again
      c:bye()
      eq(true, c.subscribed == nil)
      assert(not lib.request(c, "hello", {}, nil, { deadline_ms = 20000 }))
      from = ask("alpha", true)
      ok(wait_done("alpha", from), "after a bye: " .. vim.inspect(seen))
    end)
  end)
end)

describe("svc install: options travel with the request", function()
  it("install.* of one request (the mirror) reaches the job and changes nothing else", function()
    local fx, env = setup { tarball_url = "file:///nowhere/{slug}.tar.gz", doc_url = "file:///nowhere/{slug}/{file}" }
    run(env, function()
      local c = lib.client(env)
      lib.hello(c)
      backend.use(c.backend)
      local before = vim.deepcopy(config.get().install)
      local with, without
      installer.install("alpha", { install = cdnlib.config(fx.cdn) }, function(ok_, err)
        with = { ok_, err }
      end)
      installer.install("beta~2", {}, function(ok_, err)
        without = { ok_, err }
      end)
      ok(lib.wait(30000, function()
        return with and without
      end))
      eq(true, with[1], tostring(with[2]))
      eq(false, without[1], "no overlay: this client's own (broken) source")
      ok(tostring(without[2]):find "download failed", tostring(without[2]))
      eq(before, config.get().install, "this Neovim's config is as it was")
      eq(true, installed(fx.data, "alpha"))
      eq(false, installed(fx.data, "beta~2"))
    end)
  end)

  it("mirror.install_from installs from the mirror tree and leaves the config alone", function()
    local fx, env = setup { tarball_url = "file:///nowhere/{slug}.tar.gz", doc_url = "file:///nowhere/{slug}/{file}" }
    local mirror_dir = tmpdir()
    cdnlib.build(mirror_dir .. "/public/docs")
    run(env, function()
      local real_notify = vim.notify
      vim.notify = function() end
      local before = vim.deepcopy(config.get().install)
      local called, cerr = pcall(require("devdocs.mirror").install_from, mirror_dir)
      if not called then
        vim.notify = real_notify
        error(cerr, 0)
      end
      local good = lib.wait(30000, function()
        return installed(fx.data, "alpha") and installed(fx.data, "beta~2")
      end)
      vim.notify = real_notify
      ok(good, "both docs came from the mirror")
      eq(before, config.get().install, "install_from changed no config")
    end)
  end)

  it("startup paths install in-process: no connect, no service", function()
    local fx, env = setup()
    run(env, function()
      local c = lib.client(env)
      backend.use(c.backend)
      install_client.reattach()
      local res
      installer.install_many({ "alpha" }, { in_process = true }, function(summary)
        res = summary
      end)
      ok(lib.wait(20000, function()
        return res
      end))
      eq(1, res.ok, vim.inspect(res))
      eq(false, c:state().connected, "never connected")
      eq({}, lib.services(env), "no service was started")
      eq(true, installed(fx.data, "alpha"))
    end)
  end)
end)

describe("svc grep", function()
  it("a cancelled grep kills its rg in the service and answers cancelled", function()
    local _, env = setup()
    run(env, function()
      local done
      installer.install("alpha", { in_process = true, doc = cdnlib.DOCS[1] }, function(ok_)
        done = ok_
      end)
      ok(lib.wait(20000, function()
        return done ~= nil
      end))
      local c = lib.client(env)
      local pid = lib.hello(c)
      local cfg = config.wire()
      cfg.search = vim.tbl_extend("force", cfg.search, { rg = lib.slow_rg(30) })
      local got
      local id = c.backend.request(
        "grep",
        { query = "greet", slugs = { "alpha" } },
        cfg,
        { deadline_ms = 60000 },
        function(err)
          got = err
        end
      )
      ok(
        lib.wait(10000, function()
          return #lib.children_of(pid) >= 1
        end),
        "rg is running in the service"
      )
      eq(true, c.backend.cancel(id))
      ok(lib.wait(5000, function()
        return got ~= nil
      end))
      eq("cancelled", got.code)
      ok(
        lib.wait(5000, function()
          return #lib.children_of(pid) == 0
        end),
        "the rg process was killed by the service: " .. vim.inspect(lib.children_of(pid))
      )
    end)
  end)
end)
