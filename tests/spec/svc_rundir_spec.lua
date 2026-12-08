-- The runtime directory of the shared service: where it may live, and what it refuses (design 3.1).
-- Every case uses throwaway directories and `run_user = false` + `tmp`, so the real runtime directory
-- (`/run/user/<uid>`, `/tmp/devdocs-<uid>`) is never created or looked at.
local rundir = require "devdocs.svc.rundir"
local build = require "devdocs.svc.build"

local uv = vim.uv
local uid = uv.getuid()

local function dir700()
  local d = tmpdir()
  uv.fs_chmod(d, 448)
  return d
end

local function opts(env, tmp)
  return { env = env, run_user = false, tmp = tmp or (dir700() .. "/tmp") }
end

describe("svc rundir", function()
  it("uses $XDG_RUNTIME_DIR/devdocs-<uid>, created 0700", function()
    local xdg = dir700()
    local root = assert(rundir.root(opts { XDG_RUNTIME_DIR = xdg }))
    eq(("%s/devdocs-%d"):format(xdg, uid), root)
    eq(448, bit.band(uv.fs_lstat(root).mode, 511))
  end)

  it("falls back to /tmp/devdocs-<uid> (0700) when XDG_RUNTIME_DIR is unset", function()
    local tmp = dir700()
    local root = assert(rundir.root(opts({}, tmp)))
    eq(("%s/devdocs-%d"):format(tmp, uid), root)
    eq(448, bit.band(uv.fs_lstat(root).mode, 511))
  end)

  it("refuses an XDG dir that is not 0700 and says why", function()
    local xdg = tmpdir()
    uv.fs_chmod(xdg, 493) -- 0755
    local tmp = dir700()
    local root, why = rundir.root(opts({ XDG_RUNTIME_DIR = xdg }, tmp))
    eq(("%s/devdocs-%d"):format(tmp, uid), root, "the next candidate is used")
    eq(nil, uv.fs_lstat(("%s/devdocs-%d"):format(xdg, uid)), "nothing was created in the open directory")
    ok(why == nil, "a later candidate passed, so there is no failure to report")
    local ok1, reason = rundir.check(xdg)
    eq(false, ok1)
    ok(reason:find("mode 755", 1, true), reason)
  end)

  it("refuses a directory owned by someone else", function()
    if uid == 0 then
      return
    end
    local ok1, why = rundir.check "/tmp" -- root's, sticky, 1777
    eq(false, ok1)
    ok(why:find("owned by uid", 1, true), why)
  end)

  it("refuses a symlink, a file and a missing path", function()
    local d = dir700()
    uv.fs_symlink(d, d .. "/link")
    local ok1, why = rundir.check(d .. "/link")
    eq(false, ok1)
    ok(why:find("link", 1, true), why)
    vim.fn.writefile({ "x" }, d .. "/file")
    eq(false, (rundir.check(d .. "/file")))
    eq(false, (rundir.check(d .. "/nope")))
  end)

  it("a pre-created too-open or symlinked /tmp/devdocs-<uid> is refused: no candidate, every reason listed", function()
    local tmp = dir700()
    local open = ("%s/devdocs-%d"):format(tmp, uid)
    vim.fn.mkdir(open, "p", "0755")
    uv.fs_chmod(open, 493)
    local root, why = rundir.root(opts({}, tmp))
    eq(nil, root)
    ok(why:find("mode 755", 1, true), why)
    vim.fn.delete(open, "rf")
    local other = dir700()
    uv.fs_symlink(other, open)
    root, why = rundir.root(opts({}, tmp))
    eq(nil, root)
    ok(why:find("not a directory (link)", 1, true), why)
  end)

  it("create = false only looks: nothing is made", function()
    local tmp = dir700() .. "/tmp"
    local root = rundir.root({ env = {}, run_user = false, tmp = tmp }, false)
    eq(nil, root)
    eq(nil, uv.fs_lstat(tmp))
  end)

  it(
    "the service dir is <data hash>-<build>, stable for a symlinked data dir, and short enough for a socket",
    function()
      local root = assert(rundir.root(opts { XDG_RUNTIME_DIR = dir700() }))
      local data = tmpdir()
      local link = tmpdir() .. "/dl"
      uv.fs_symlink(data, link)
      local a = assert(rundir.service_dir(root, data, "0123456789abcdef", true))
      local b = assert(rundir.service_dir(root, link, "0123456789abcdef", true))
      eq(a, b, "realpath: the symlinked data dir agrees with its target")
      ok(a:find "-01234567$", a)
      eq(448, bit.band(uv.fs_lstat(a).mode, 511))
      ok(#a + #"/svc.sock" < rundir.MAX_SOCKET_PATH)
      local c = assert(rundir.service_dir(root, data, "fedcba9876543210", true))
      ok(a ~= c, "another build is another service directory")
      local d = assert(rundir.service_dir(root, tmpdir(), "0123456789abcdef", true))
      ok(a ~= d, "another data dir is another service directory")
    end
  )

  it("a socket path that is too long is refused, not truncated", function()
    local long = dir700() .. "/" .. ("x"):rep(80)
    vim.fn.mkdir(long, "p", "0700")
    local dir, why = rundir.service_dir(long, tmpdir(), "0123456789abcdef", true)
    eq(nil, dir)
    ok(why:find("too long", 1, true), why)
  end)
end)

describe("svc build identity", function()
  local function copy_lua()
    local root = tmpdir()
    vim.fn.mkdir(root .. "/lua", "p")
    vim.system({ "cp", "-r", build.root() .. "/lua/devdocs", root .. "/lua/devdocs" }):wait()
    return root
  end

  it("is the same for identical files and changes with one file (store.lua only)", function()
    local root = copy_lua()
    local a = build.compute(root)
    eq(16, #a)
    eq(a, build.compute(root))
    local f = io.open(root .. "/lua/devdocs/store.lua", "a")
    f:write "\n-- changed\n"
    f:close()
    ok(build.compute(root) ~= a, "one changed file is a new build")
  end)

  it("changes when a file is added or removed", function()
    local root = copy_lua()
    local a = build.compute(root)
    vim.fn.writefile({ "return {}" }, root .. "/lua/devdocs/newmod.lua")
    local b = build.compute(root)
    ok(a ~= b)
    os.remove(root .. "/lua/devdocs/newmod.lua")
    eq(a, build.compute(root))
  end)
end)
