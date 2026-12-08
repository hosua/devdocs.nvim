--- The checked runtime directory of the shared devdocs service.
---
--- Layout: `<base>/devdocs-<uid>/<hash8>-<build8>/{svc.sock, svc.lock, start.lock, svc.pid, svc.log}`
---   * base: `$XDG_RUNTIME_DIR`, then `/run/user/<uid>`, then `/tmp` (where `devdocs-<uid>` is created 0700);
---   * hash8: sha256 of the realpath of the data dir (a symlinked data dir agrees with its target; on NFS the
---     hostname is mixed in: one service per host);
---   * build8: the build of the plugin files (a new build starts a NEW service beside the old one).
--- Every directory on the way must be a real directory (not a symlink), owned by us, mode exactly 0700:
--- that chain is the security boundary (another user can never reach the socket). Never `stdpath("run")`.
local uv = vim.uv

local M = {}

--- Longest socket path a unix socket takes on Linux is 107 bytes; leave room.
M.MAX_SOCKET_PATH = 100

--- @return integer
function M.uid()
  return uv.getuid()
end

--- Is `dir` a real directory, owned by us, mode 0700?
--- @param dir string
--- @return boolean ok, string|nil why
function M.check(dir)
  local st = uv.fs_lstat(dir)
  if not st then
    return false, "missing"
  end
  if st.type ~= "directory" then
    return false, ("not a directory (%s)"):format(st.type)
  end
  if st.uid ~= M.uid() then
    return false, ("owned by uid %d"):format(st.uid)
  end
  local perm = bit.band(st.mode, 511)
  if perm ~= 448 then
    return false, ("mode %o, want 700"):format(perm)
  end
  return true
end

--- mkdir 0700 when missing (and `create`), then check.
local function ensure(dir, create)
  if create and not uv.fs_lstat(dir) then
    uv.fs_mkdir(dir, 448)
  end
  return M.check(dir)
end

--- The service root: first candidate that passes `check`.
--- @param opts { env?: table, run_user?: boolean, tmp?: string }|nil env: where XDG_RUNTIME_DIR is read
---   (default vim.env); run_user = false skips `/run/user/<uid>`; tmp: the base of the last resort
---   (default `/tmp`). The last two are for tests: they keep a spec away from the real runtime directory.
--- @param create boolean|nil false: only look (status), create nothing (default true)
--- @return string|nil dir, string|nil why (every candidate's reason)
function M.root(opts, create)
  opts = opts or {}
  create = create ~= false
  local env = opts.env or vim.env
  local uid = M.uid()
  local cands = {}
  if env.XDG_RUNTIME_DIR and env.XDG_RUNTIME_DIR ~= "" then
    cands[#cands + 1] = { base = env.XDG_RUNTIME_DIR, sub = "devdocs-" .. uid }
  end
  if opts.run_user ~= false then
    cands[#cands + 1] = { base = "/run/user/" .. uid, sub = "devdocs-" .. uid }
  end
  cands[#cands + 1] = { base = (opts.tmp or "/tmp") .. "/devdocs-" .. uid, create = true }
  local why = {}
  for _, c in ipairs(cands) do
    local ok, r
    if c.create then
      ok, r = ensure(c.base, create)
    else
      ok, r = M.check(c.base)
    end
    local dir = c.base
    if ok and c.sub then
      dir = c.base .. "/" .. c.sub
      ok, r = ensure(dir, create)
    end
    if ok then
      return dir
    end
    why[#why + 1] = ("%s: %s"):format(c.sub and (c.base .. "/" .. c.sub) or c.base, tostring(r))
  end
  return nil, table.concat(why, "; ")
end

--- The hash of a data dir: its realpath (plus the hostname on a network file system).
--- @param data_dir string
--- @return string hash8
function M.data_hash(data_dir)
  local real = uv.fs_realpath(data_dir) or vim.fs.normalize(data_dir)
  local st = uv.fs_statfs and uv.fs_statfs(real)
  -- statfs type 0x6969 = NFS: another host may share the data dir, a service per host
  if st and st.type == 0x6969 then
    real = real .. "@" .. (uv.os_gethostname() or "")
  end
  return vim.fn.sha256(real):sub(1, 8)
end

--- The directory of the service for (data dir, build), created 0700. Without `create` it is only computed.
--- @param root string from M.root()
--- @param data_dir string
--- @param build string
--- @param create boolean|nil
--- @return string|nil dir, string|nil why
function M.service_dir(root, data_dir, build, create)
  local dir = ("%s/%s-%s"):format(root, M.data_hash(data_dir), build:sub(1, 8))
  if #dir + #"/svc.sock.dying" > M.MAX_SOCKET_PATH then
    return nil, ("socket path too long (%d bytes)"):format(#dir + #"/svc.sock")
  end
  if create then
    local ok, why = ensure(dir, true)
    if not ok then
      return nil, ("%s: %s"):format(dir, why)
    end
  end
  return dir
end

return M
