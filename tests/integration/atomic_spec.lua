--- These specs also run directly with plenary.busted.
local store = require "devdocs.store"
local root = vim.fn.stdpath "data" .. "/devdocs-atomic-test"
assert(not vim.startswith(root, vim.fn.expand "~/.local/share/nvim"), "run with throwaway XDG_DATA_HOME")

local function writer(data, task, extra)
  local path = assert(vim.api.nvim_get_runtime_file("lua/plenary/path.lua", false)[1])
  return vim.system({
    vim.v.progpath,
    "--headless",
    "-u",
    "NONE",
    "-i",
    "NONE",
    "-l",
    "tests/integration/writer.lua",
    data,
    task,
    vim.fn.fnamemodify(path, ":h:h:h"),
    extra,
  }, { text = true })
end

local function ready(file)
  assert(
    vim.wait(5000, function()
      return vim.uv.fs_stat(file) ~= nil
    end),
    "timed out waiting for " .. file
  )
end

describe("shared store", function()
  it("keeps the old JSON and removes the partial temp file after a write error", function()
    local file = root .. "/partial/state.json"
    assert(store.write_file(file, '{"old":true}'))
    local write = vim.uv.fs_write
    vim.uv.fs_write = function(fd, bytes, offset)
      assert(write(fd, bytes:sub(1, 3), offset))
      return nil, "injected write failure"
    end
    local success, ok, err = pcall(store.write_file, file, '{"new":true}')
    vim.uv.fs_write = write
    assert(success and not ok and err:find("injected", 1, true))
    assert(store.read_file(file) == '{"old":true}')
    assert(#vim.fn.readdir(vim.fs.dirname(file)) == 1)
  end)

  it("preserves both changes when two editors update different state keys", function()
    local data = root .. "/writers"
    vim.fn.mkdir(data, "p")
    local first = writer(data, "first")
    ready(data .. "/first-read")
    local second = writer(data, "second")
    for _, proc in ipairs { first, second } do
      local res = proc:wait(8000)
      assert(res.code == 0, res.stderr)
    end
    local st = assert(store.read_json(data .. "/state.json"))
    assert(st.enabled.first == false and st.enabled.second == false, vim.inspect(st))
  end)

  it("refuses a second download while another editor is fetching", function()
    local data = root .. "/installs"
    vim.fn.mkdir(data, "p")
    local holder = writer(data, "holder")
    ready(data .. "/holder-download")
    local res = writer(data, "contender"):wait(4000)
    holder:kill(9)
    holder:wait()
    assert(res.code == 0, res.stderr)
    assert(not vim.uv.fs_stat(data .. "/contender-download"))
  end)

  it("frees the install lock when the holder dies, so the next install downloads", function()
    local data = root .. "/crash"
    vim.fn.mkdir(data, "p")
    local holder = writer(data, "holder")
    ready(data .. "/holder-download")
    holder:kill(9)
    holder:wait()
    local res = writer(data, "taker"):wait(4000)
    assert(res.code == 0, res.stderr)
  end)
end)

describe("cross-instance locks", function()
  local lock = require "devdocs.lock"
  local function probe(data, name)
    return writer(data, "try", name):wait(4000).code
  end

  for _, mode in ipairs { "flock", "mkdir" } do
    it(("%s: excludes another process until released"):format(mode), function()
      local data = root .. "/lock-" .. mode
      vim.fn.mkdir(data, "p")
      require("devdocs.config").resolve { data_dir = data, notify = false }
      lock.force_mkdir(mode == "mkdir")
      local name = mode == "mkdir" and "mkdir:job" or "job"
      local handle = assert(lock.try "job")
      assert(lock.try "job", "re-entrant in the holding process")
      lock.release(handle)
      assert(probe(data, name) == 3, "second process got a held lock")
      lock.release(handle)
      assert(probe(data, name) == 0, "lock not released")
      lock.force_mkdir(false)
    end)
  end

  it("mkdir: takes over a lock whose owner is gone", function()
    local data = root .. "/lock-stale"
    local dead = vim.system({ "true" }):wait()
    local pid = vim.system({ "sh", "-c", "echo $$" }, { text = true }):wait().stdout:match "%d+"
    assert(dead.code == 0 and pid)
    vim.fn.mkdir(data .. "/locks/job.d", "p")
    vim.fn.writefile({ pid }, data .. "/locks/job.d/pid")
    assert(probe(data, "mkdir:job") == 0, "stale lock was not recovered")
  end)
end)
