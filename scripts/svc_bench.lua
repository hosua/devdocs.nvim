--- Numbers of the shared service (design section 3/5/8): connect latency, ping during a long job, the
--- SIGSTOP deadline, the race to one service, idle exit. Throwaway runtime and data dirs, every process it
--- starts is killed by pid.
---   nvim --headless -u NONE -i NONE -l scripts/svc_bench.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.runtimepath:prepend(root)
for _, d in ipairs { vim.env.PLENARY_DIR, vim.env.POPUP_DIR } do
  if d and d ~= "" then
    vim.opt.runtimepath:append(d)
  end
end
package.path = root .. "/tests/?.lua;" .. package.path
local uv = vim.uv
_G.tmpdir = require("harness").tmpdir
local support = require "support"
local lib = require "svc_lib"
local config = require "devdocs.config"

local function P(...)
  io.stdout:write(table.concat(vim.tbl_map(tostring, { ... }), " "), "\n")
end
local function pct(t, p)
  table.sort(t)
  return t[math.max(1, math.ceil(#t * p))]
end
local function ms_since(t0)
  return (uv.hrtime() - t0) / 1e6
end

local fx = support.install_fixtures()
local env = lib.env()
env.data = fx.data

local ok_, err = xpcall(function()
  P "== connect latency (new client -> first answer)"
  local cold, warm = {}, {}
  for _ = 1, 5 do
    local e = lib.env()
    e.data = fx.data
    local c = lib.client(e)
    local _, _, ms = lib.request(c, "hello", {})
    cold[#cold + 1] = ms
    for _ = 1, 4 do
      local w = lib.client(e)
      local _, _, wms = lib.request(w, "hello", {})
      warm[#warm + 1] = wms
    end
    lib.teardown(e)
  end
  P(
    ("  cold (spawn + connect + hello): min %.1f median %.1f max %.1f ms (n=%d)"):format(
      math.min(unpack(cold)),
      pct(vim.deepcopy(cold), 0.5),
      math.max(unpack(cold)),
      #cold
    )
  )
  P(
    ("  warm (connect + hello):         min %.2f median %.2f max %.2f ms (n=%d)"):format(
      math.min(unpack(warm)),
      pct(vim.deepcopy(warm), 0.5),
      math.max(unpack(warm)),
      #warm
    )
  )

  P "== ping latency of client B while client A's 2 s job runs in the service"
  local a, b = lib.client(env), lib.client(env)
  lib.hello(a)
  lib.hello(b)
  local cfg = config.wire()
  cfg.search = vim.tbl_extend("force", cfg.search, { rg = lib.slow_rg(2) })
  local done, job_ms
  local t0 = uv.hrtime()
  a.backend.request("grep", { query = "greet", slugs = { "alpha" } }, cfg, nil, function()
    done, job_ms = true, ms_since(t0)
  end)
  local lat = {}
  local function ping()
    if done then
      return
    end
    local t = uv.hrtime()
    b.backend.request("hello", {}, nil, nil, function()
      lat[#lat + 1] = ms_since(t)
      vim.defer_fn(ping, 5)
    end)
  end
  ping()
  lib.wait(10000, function()
    return done
  end)
  P(
    ("  job %.0f ms | ping n=%d p50 %.2f p99 %.2f max %.2f ms"):format(
      job_ms,
      #lat,
      pct(vim.deepcopy(lat), 0.5),
      pct(vim.deepcopy(lat), 0.99),
      math.max(unpack(lat))
    )
  )
  lib.teardown(env)

  P "== SIGSTOPped service, 400 ms deadlines"
  local e2 = lib.env()
  e2.data = fx.data
  local c2 = lib.client(e2)
  local pid = lib.hello(c2)
  uv.kill(pid, "sigstop")
  local ticks = 0
  local timer = uv.new_timer()
  timer:start(
    20,
    20,
    vim.schedule_wrap(function()
      ticks = ticks + 1
    end)
  )
  local t1 = uv.hrtime()
  local _, _, m1 = lib.request(c2, "docs_installed", {}, nil, { deadline_ms = 400 })
  local _, _, m2 = lib.request(c2, "docs_installed", {}, nil, { deadline_ms = 400 })
  local total = ms_since(t1)
  timer:stop()
  timer:close()
  P(
    ("  UI timer ticked %d times in %.0f ms (every 20 ms); request 1 timeout at %.1f ms, request 2 at %.1f ms; broken=%s"):format(
      ticks,
      total,
      m1,
      m2,
      tostring(c2:state().broken)
    )
  )
  lib.teardown(e2)

  P "== race: 8 clients start from nothing"
  local e3 = lib.env()
  e3.data = fx.data
  local cs, got = {}, 0
  for i = 1, 8 do
    cs[i] = lib.client(e3)
  end
  local t2 = uv.hrtime()
  local pids = {}
  for i = 1, 8 do
    cs[i].backend.request("hello", {}, nil, nil, function(_, res)
      got = got + 1
      pids[res.pid] = true
    end)
  end
  lib.wait(10000, function()
    return got == 8
  end)
  local spawns = 0
  for _, c in ipairs(cs) do
    spawns = spawns + c.spawns
  end
  P(
    ("  8 answered in %.0f ms by %d service(s); %d spawn(s) by clients; %d service process(es)"):format(
      ms_since(t2),
      vim.tbl_count(pids),
      spawns,
      #lib.services(e3)
    )
  )
  lib.teardown(e3)

  P "== idle exit (idle_ms 1000)"
  local e4 = lib.env()
  e4.data = fx.data
  local c4 = lib.client(e4, { idle_ms = 1000 })
  c4:window_opened()
  local p4 = lib.hello(c4)
  c4:window_closed()
  local t3 = uv.hrtime()
  lib.wait(8000, function()
    return not lib.alive(p4)
  end)
  P(("  service gone %.2f s after bye (idle_ms 1.0 s; tick = idle_ms/5)"):format(ms_since(t3) / 1000))
  lib.teardown(e4)
end, debug.traceback)
pcall(lib.teardown, env)
require("harness").cleanup()
if not ok_ then
  io.stderr:write(tostring(err), "\n")
  os.exit(1)
end
os.exit(0)
