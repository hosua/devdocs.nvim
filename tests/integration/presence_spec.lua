-- Presence: flock files, crash-safe (the kernel drops the lock when the process dies).
local presence = require "devdocs.presence"

local holder = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/presence_holder.lua"

local function spawn(dir)
  local ready = false
  local obj = vim.system({ vim.v.progpath, "--headless", "-u", "NONE", "-l", holder, dir }, {
    text = true,
    stdout = function(_, data)
      if data and data:find "present" then
        ready = true
      end
    end,
  })
  assert(
    vim.wait(10000, function()
      return ready
    end, 10),
    "holder did not start"
  )
  return obj
end

describe("presence", function()
  local dir = tmpdir() .. "/open"

  it("sees another live client, and not itself", function()
    local mine = assert(presence.enter(dir))
    eq(0, presence.others(dir))
    local child = spawn(dir)
    eq(1, presence.others(dir))
    child:kill "sigkill"
    child:wait()
    eq(0, presence.others(dir), "a SIGKILLed client is gone: the kernel dropped its lock")
    local left = vim.fn.glob(dir .. "/*", false, true)
    eq({ dir .. "/" .. vim.uv.os_getpid() }, left, "its file was swept")
    presence.leave(mine)
    eq({}, vim.fn.glob(dir .. "/*", false, true))
  end)

  it("leave removes the announcement", function()
    local h = assert(presence.enter(dir))
    local child = spawn(dir)
    child:kill "sigterm"
    child:wait()
    presence.leave(h)
    eq(0, presence.others(dir))
  end)
end)
