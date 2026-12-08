--- The build identity of the plugin files: a hash over (relative name, size, mtime) of every
--- `lua/devdocs/**/*.lua`, from one directory walk. It is part of the service's socket path, so a client
--- of another build starts its own service beside the old one: no shared state between builds.
local uv = vim.uv

local M = {}

--- The wire protocol version of client <-> service (separate from core.PROTO, which is the shape of the
--- methods). Bumped when the transport (`req`, `_reply`, `_event`) changes.
M.PROTO = 1

--- The plugin root: the directory holding `lua/devdocs/svc/build.lua`.
--- @return string
function M.root()
  local src = debug.getinfo(1, "S").source:gsub("^@", "")
  return vim.fn.fnamemodify(src, ":p:h:h:h:h")
end

--- @param dir string
--- @param rel string
--- @param out string[]
local function walk(dir, rel, out)
  local h = uv.fs_scandir(dir)
  if not h then
    return
  end
  while true do
    local name, typ = uv.fs_scandir_next(h)
    if not name then
      break
    end
    local path = dir .. "/" .. name
    if typ == "directory" then
      walk(path, rel .. name .. "/", out)
    elseif name:match "%.lua$" then
      local st = uv.fs_stat(path)
      if st then
        out[#out + 1] = ("%s%s:%d:%d.%d"):format(rel, name, st.size, st.mtime.sec, st.mtime.nsec)
      end
    end
  end
end

--- @param root string|nil plugin root (default: this file's)
--- @return string build 16 hex characters
function M.compute(root)
  local out = {}
  root = root or M.root()
  walk(root .. "/lua/devdocs", "", out)
  table.sort(out)
  return vim.fn.sha256(table.concat(out, "\n")):sub(1, 16)
end

return M
