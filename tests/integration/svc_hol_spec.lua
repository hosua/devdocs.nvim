-- 6. No head-of-line blocking: while one client has the service running a 1.5 s job (a grep whose rg is a
-- slow stand-in), another client's pings are answered at once.
local support = require "support"
local lib = require "svc_lib"
local config = require "devdocs.config"

local uv = vim.uv

describe("svc has no head-of-line blocking", function()
  it("a 1.5 s job in client A: client B's pings stay under 50 ms (p99) and 100 ms (max)", function()
    local fx = support.install_fixtures()
    local env = lib.env()
    env.data = fx.data
    lib.run(function()
      local a, b = lib.client(env), lib.client(env)
      lib.hello(a)
      lib.hello(b)
      local cfg = config.wire()
      cfg.search = vim.tbl_extend("force", cfg.search, { rg = lib.slow_rg(1.5) })
      local job_done, job_ms
      local t0 = uv.hrtime()
      a.backend.request("grep", { query = "greet", slugs = { "alpha" }, opts = { threads = 1 } }, cfg, nil, function()
        job_done, job_ms = true, (uv.hrtime() - t0) / 1e6
      end)
      local lat = {}
      local function ping()
        if job_done then
          return
        end
        local t = uv.hrtime()
        b.backend.request("hello", {}, nil, nil, function(err)
          assert(not err)
          lat[#lat + 1] = (uv.hrtime() - t) / 1e6
          vim.defer_fn(ping, 5)
        end)
      end
      ping()
      ok(
        lib.wait(10000, function()
          return job_done
        end),
        "the job finished"
      )
      ok(job_ms >= 1400, "the job really took its time: " .. job_ms)
      ok(#lat >= 30, "pinged throughout: " .. #lat)
      table.sort(lat)
      local p99 = lat[math.max(1, math.ceil(#lat * 0.99))]
      ok(p99 < 50, ("ping p99 %.1f ms (max %.1f)"):format(p99, lat[#lat]))
      ok(lat[#lat] < 100, ("the slowest ping %.1f ms: something held the service's loop"):format(lat[#lat]))
      local _, st = lib.request(b, "stats", {})
      eq(0, st.slow, "no handler held the service's loop for 20 ms")
    end, env)
  end)
end)
