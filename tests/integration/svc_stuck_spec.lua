-- 7. A service that stops answering (SIGSTOP): the UI loop never blocks, requests fail with `timeout` at their
-- deadline, the channel is marked broken, and a service that stays stuck makes this Neovim use the in-process
-- backend (one WARN). A dead service is respawned (svc_crash).
local lib = require "svc_lib"

local uv = vim.uv

describe("svc stuck service", function()
  it("SIGSTOP: ticks keep firing, two timeouts at the deadline, broken, then in-process answers", function()
    lib.run(function(env)
      local c = lib.client(env)
      local pid = lib.hello(c)
      local warned = {}
      local orig = vim.notify
      vim.notify = function(msg)
        warned[#warned + 1] = msg
      end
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
      local t0 = uv.hrtime()
      local e1, _, ms1 = lib.request(c, "docs_installed", {}, nil, { deadline_ms = 400 })
      local e2, _, ms2 = lib.request(c, "docs_installed", {}, nil, { deadline_ms = 400 })
      local elapsed = (uv.hrtime() - t0) / 1e6
      timer:stop()
      timer:close()
      eq("timeout", e1 and e1.code)
      eq("timeout", e2 and e2.code)
      ok(ms1 > 350 and ms1 < 550, "first at its deadline: " .. ms1)
      ok(ms2 > 350 and ms2 < 550, "second at its deadline: " .. ms2)
      ok(ticks >= elapsed / 20 * 0.7, ("the UI timer kept ticking: %d ticks in %d ms"):format(ticks, elapsed))
      eq(true, c:state().broken, "two timeouts in a row: broken")
      eq(false, c:state().connected, "the channel was closed")
      -- the next requests find the service still stuck; the second time the client gives up on it
      local answered
      for _ = 1, 6 do
        local err, res = lib.request(c, "docs_installed", {}, nil, { deadline_ms = 300 })
        if not err then
          answered = res
          break
        end
      end
      ok(answered ~= nil, "in-process answered in the end")
      eq("local", c:state().mode)
      ok(c:state().reason:find("does not answer", 1, true), c:state().reason)
      local _, st = lib.request(c, "stats", {})
      eq("local", st.mode)
      vim.wait(50, function()
        return false
      end, 10)
      vim.notify = orig
      eq(1, #warned, "one WARN: " .. vim.inspect(warned))
      uv.kill(pid, "sigcont")
    end)
  end)
end)
