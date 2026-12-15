--- A separate client of the same store. The parent coordinates via files.
local data, task, plenary, extra = unpack(arg)
vim.opt.rtp:prepend(vim.fn.getcwd())
vim.opt.rtp:append(plenary)
require("devdocs.config").resolve { data_dir = data, notify = false }

local function signal(name)
  assert(vim.fn.writefile({}, data .. "/" .. name) == 0)
end

if task == "try" then
  -- exit 0 when the lock `extra` ("name" or "mkdir:name") was free, 3 when busy
  local lock = require "devdocs.lock"
  local mode, name = extra:match "^(%a+):(.+)$"
  lock.force_mkdir(mode == "mkdir")
  local handle = lock.try(name or extra)
  os.exit(handle and 0 or 3)
elseif task == "first" or task == "second" then
  signal(task .. "-started")
  assert(require("devdocs.store").update_state(function(state)
    if task == "first" then
      signal "first-read"
      assert(vim.wait(5000, function()
        return vim.uv.fs_stat(data .. "/second-started") ~= nil
      end))
      -- An unlocked second writer can now finish before we publish our copy.
      vim.wait(250, function()
        return vim.uv.fs_stat(data .. "/second-done") ~= nil
      end)
    end
    state.enabled[task] = false
    return state
  end))
  signal(task .. "-done")
else
  require("devdocs.fetch").download = function()
    signal(task .. "-download")
  end
  local result
  require("devdocs.installer").install("css", {}, function(ok, err)
    result = { ok, err }
  end)
  if task == "taker" then
    assert(
      vim.wait(1000, function()
        return vim.uv.fs_stat(data .. "/taker-download") ~= nil
      end),
      "a dead process still holds the install lock"
    )
  elseif task == "holder" then
    assert(vim.wait(10000, function()
      return false
    end))
  else
    assert(
      vim.wait(1000, function()
        return result ~= nil
      end),
      "contender started a duplicate download"
    )
    assert(not result[1] and result[2]:find("already installing", 1, true), vim.inspect(result))
  end
end
