-- The client side of installs (svc/install.lua) against a fake backend: who gets the toast and the hook,
-- and the rules the engine keeps (no hook and no toast in installer.lua, an exclusive slug lock, a retrying
-- job is busy). Pure: no process, no network.
local backend = require "devdocs.backend"
local config = require "devdocs.config"
local installer = require "devdocs.installer"
local client = require "devdocs.svc.install"
local lock = require "devdocs.lock"

local function read(path)
  local f = assert(io.open(path, "rb"))
  local s = f:read "*a"
  f:close()
  return s
end

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")

--- A fake "service" backend: remembers the install requests, lets the spec push events.
local function fake()
  local f = { name = "service", reqs = {}, listeners = {} }
  function f.request(method, args, cfg, _, cb)
    f.reqs[#f.reqs + 1] = { method = method, args = args, cfg = cfg, cb = cb }
    return #f.reqs
  end
  function f.cancel() end
  function f.on_event(fn)
    f.listeners[#f.listeners + 1] = fn
    return function()
      for i, l in ipairs(f.listeners) do
        if l == fn then
          table.remove(f.listeners, i)
          return
        end
      end
    end
  end
  function f.emit(event, job)
    for _, l in ipairs(vim.list_slice(f.listeners)) do
      l { topic = "install", event = event, job = job }
    end
  end
  return f
end

local function flush()
  vim.wait(50, function()
    return false
  end, 5)
end

describe("install client: hooks and toasts belong to the client that asked", function()
  local hooks, toasts, real_notify, f
  local function start()
    hooks, toasts, f = {}, {}, fake()
    real_notify = vim.notify
    vim.notify = function(msg)
      toasts[#toasts + 1] = msg
    end
    config.resolve {
      data_dir = vim.fn.tempname(),
      notify = true,
      hooks = {
        on_install = function(slug)
          hooks[#hooks + 1] = slug
        end,
      },
    }
    client._reset()
    backend.use(f)
  end
  local function stop()
    vim.notify = real_notify
    backend.use(nil)
    client._reset()
  end

  it("an asked slug: one toast and one hook; the same events for a slug nobody here asked for: nothing", function()
    start()
    local seen = {}
    client.on(function(event, job)
      seen[#seen + 1] = event .. ":" .. job.slug
    end)
    local result
    client.install("alpha", {}, function(ok_, err)
      result = { ok_, err }
    end)
    f.emit("start", { slug = "beta", stage = "queued" })
    f.emit("done", { slug = "beta", stage = "done", result = { pages = 1, skipped = 0 } })
    f.emit("start", { slug = "alpha", stage = "queued" })
    f.emit("done", { slug = "alpha", stage = "done", result = { pages = 12, skipped = 2 } })
    f.reqs[1].cb(nil, { jobs = { { slug = "alpha", ok = true } }, ok = 1, failed = 0 })
    flush()
    stop()
    eq({ true }, { result[1] })
    eq({ "alpha" }, hooks)
    eq({ "devdocs: installed alpha (12 pages, 2 skipped)" }, toasts)
    eq({ "start:alpha", "done:alpha" }, seen, "listeners hear the asked slug only")
    eq("install", f.reqs[1].method)
    eq({ "alpha" }, f.reqs[1].args.slugs)
  end)

  it("after the answer the ask is over: a later event of that slug (another client's job) runs nothing", function()
    start()
    client.install("alpha", {}, function() end)
    f.emit("done", { slug = "alpha", stage = "done" })
    f.reqs[1].cb(nil, { jobs = { { slug = "alpha", ok = true } } })
    flush()
    f.emit("done", { slug = "alpha", stage = "done" })
    flush()
    stop()
    eq({ "alpha" }, hooks)
    eq(1, #toasts)
  end)

  it("an install that was already there: the hook runs, no toast", function()
    start()
    client.install("alpha", {}, function() end)
    f.emit("done", { slug = "alpha", stage = "done", err = "already installed" })
    f.reqs[1].cb(nil, { jobs = { { slug = "alpha", ok = true, err = "already installed" } } })
    flush()
    stop()
    eq({ "alpha" }, hooks)
    eq({}, toasts)
  end)

  it("a failed install: no hook, no toast, the error goes to the callback", function()
    start()
    local result
    client.install("alpha", {}, function(ok_, err)
      result = { ok_, err }
    end)
    f.emit("error", { slug = "alpha", stage = "error", err = "download failed: x" })
    f.reqs[1].cb(nil, { jobs = { { slug = "alpha", ok = false, err = "download failed: x" } } })
    flush()
    stop()
    eq({ false, "download failed: x" }, result)
    eq({}, hooks)
    eq({}, toasts)
  end)

  it("the install options of a request are sent with it, over this Neovim's own", function()
    start()
    client.install("alpha", { install = { source = "json", doc_url = "file:///m/{slug}/{file}" } }, function() end)
    local sent = f.reqs[1].cfg.install
    eq("json", sent.source)
    eq("file:///m/{slug}/{file}", sent.doc_url)
    eq(config.get().install.tarball_url, sent.tarball_url)
    ok(config.get().install.source ~= "json", "the config of this Neovim is untouched")
    stop()
  end)
end)

describe("install engine rules", function()
  it("installer.lua keeps no hook and no toast: those run on the client", function()
    local text = read(root .. "/lua/devdocs/installer.lua")
    ok(not text:find("on_install", 1, true), "the on_install hook must not run in the engine")
    ok(not text:find("vim.notify", 1, true), "the engine shows no toast")
  end)

  it("an exclusive lock is not re-entrant, a plain one is", function()
    config.resolve { data_dir = vim.fn.tempname() }
    local a = lock.try("install.x", { exclusive = true })
    ok(a)
    local b, why = lock.try("install.x", { exclusive = true })
    eq(nil, b)
    ok(why:find "locked by this Neovim", why)
    local c = lock.try "install.x"
    ok(c, "the state lock style stays re-entrant")
    lock.release(c)
    lock.release(a)
    local d = lock.try("install.x", { exclusive = true })
    ok(d, "free again")
    lock.release(d)
  end)

  it("a job waiting out a retry backoff makes the installer busy", function()
    local saved_jobs, saved_queue, saved_active = installer.jobs, installer.queue, installer.active
    installer.jobs, installer.queue, installer.active = { x = { slug = "x", stage = "queued" } }, {}, 0
    local busy = installer.is_busy()
    installer.jobs.x.stage = "done"
    local after = installer.is_busy()
    installer.jobs, installer.queue, installer.active = saved_jobs, saved_queue, saved_active
    eq(true, busy)
    eq(false, after)
  end)
end)
