-- Run every tests/**/*_spec.lua:
--
--   nvim --headless -u NONE -l tests/run.lua [dir]      (`-l` must be last)
--
-- `-u NONE` still leaves ~/.config/nvim on the runtimepath, and the rtp
-- loader beats package.path, so a copy of this plugin installed elsewhere
-- would be tested instead of this checkout. Prepend the repo and then PROVE
-- which file was loaded.
local this = debug.getinfo(1, "S").source:gsub("^@", "")
local root = vim.fn.fnamemodify(this, ":p:h:h")
vim.opt.runtimepath:prepend(root)
-- popup.nvim and plenary.nvim are the plugin's dependencies: a sibling
-- checkout or a lazy.nvim install, whichever exists (override: $DEVDOCS_DEPS,
-- a directory holding both).
for _, dep in ipairs { "popup.nvim", "plenary.nvim" } do
  local candidates = {
    dep == "popup.nvim" and os.getenv "POPUP_DIR" or "",
    (os.getenv "DEVDOCS_DEPS" or "") .. "/" .. dep,
    root .. "/../" .. dep,
    vim.fn.expand "~/.local/share/nvim/lazy/" .. dep,
  }
  for _, dir in ipairs(candidates) do
    if vim.uv.fs_stat(dir) then
      vim.opt.runtimepath:append(vim.fn.fnamemodify(dir, ":p"))
      break
    end
  end
end
-- opentui.nvim is optional: the specs of the core windows skip without it ($OPENTUI_DIR, the
-- same directory as the others, a sibling checkout or the dev submodules).
-- (DEVDOCS_NO_CORE=1 hides it, to run the suite the way a box without opentui.nvim sees it.)
for _, dir in
  ipairs(os.getenv "DEVDOCS_NO_CORE" == "1" and {} or {
    os.getenv "OPENTUI_DIR" or "",
    (os.getenv "DEVDOCS_DEPS" or "") .. "/opentui.nvim",
    root .. "/../opentui.nvim",
    vim.fn.expand "~/dev/hosua/nvim/submodules/opentui.nvim",
  })
do
  if vim.uv.fs_stat(dir .. "/lua/opentui/ui.lua") then
    vim.opt.runtimepath:append(vim.fn.fnamemodify(dir, ":p"))
    -- its fake host and schema checker (tests/fake_host.lua, tests/schema.lua)
    package.path = dir .. "/tests/?.lua;" .. package.path
    break
  end
end
package.path = root .. "/tests/?.lua;" .. package.path

local src = debug.getinfo(require("devdocs").setup, "S").source:gsub("^@", "")
if vim.fn.fnamemodify(src, ":p"):sub(1, #root) ~= root then
  io.stderr:write(("FATAL: testing %s, not this checkout (%s)\n"):format(src, root))
  os.exit(2)
end

-- Specs of the original windows (telescope, popup.nvim, the viewer's own index) must not meet the
-- core's windows just because opentui.nvim is on the path: the core is off until a spec of the
-- core's windows turns it on (`require("support").use_core()`).
require("devdocs.ui.core").set(false)

local H = require "harness"
_G.describe, _G.it, _G.eq, _G.ok, _G.tmpdir = H.describe, H.it, H.eq, H.ok, H.tmpdir

-- Assigning to a name before its `local` declaration silently creates a
-- global and leaves the local untouched. Nothing else catches that, so
-- snapshot the globals and fail the run if the plugin added any.
local known_globals = {}
for k in pairs(_G) do
  known_globals[k] = true
end
-- Neovim 0.11.0's own treesitter runtime leaks `_` (languagetree.lua
-- _get_injections: `start_line, _, end_line = ...` with no `local`).
known_globals._ = true

local dir = root .. "/tests/" .. (arg[1] or "spec")
local specs = vim.fn.globpath(dir, "**/*_spec.lua", false, true)
table.sort(specs)
-- SPEC=<substring>[,<substring>...]: run only the spec files whose path contains one of them
local only = os.getenv "SPEC"
if only and only ~= "" then
  specs = vim.tbl_filter(function(f)
    for _, part in ipairs(vim.split(only, ",", { plain = true })) do
      if f:find(part, 1, true) then
        return true
      end
    end
    return false
  end, specs)
end
for _, spec in ipairs(specs) do
  local ok, err = pcall(dofile, spec)
  if not ok then
    H.failed = H.failed + 1
    table.insert(H.failures, spec .. " failed to load\n    " .. tostring(err))
  end
end
H.cleanup()

for k in pairs(_G) do
  if not known_globals[k] then
    H.failed = H.failed + 1
    table.insert(
      H.failures,
      ("leaked global %q: assigned before its `local` declaration, or a missing `local`"):format(k)
    )
  end
end

for _, f in ipairs(H.failures) do
  io.stdout:write("FAIL  " .. f .. "\n")
end
io.stdout:write(("%d passed, %d failed (%d spec files)\n"):format(H.passed, H.failed, #specs))
os.exit(H.failed == 0 and 0 or 1)
