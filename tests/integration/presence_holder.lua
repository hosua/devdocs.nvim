-- Child process of presence_spec: enters presence in the directory given as arg 1, then waits.
--   nvim --headless -u NONE -l tests/integration/presence_holder.lua <dir>
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:gsub("^@", ""), ":p:h:h:h")
vim.opt.runtimepath:prepend(root)
local presence = require "devdocs.presence"
local h = assert(presence.enter(arg[1]))
io.stdout:write "present\n"
io.stdout:flush()
vim.wait(60000, function()
  return false
end)
presence.leave(h)
