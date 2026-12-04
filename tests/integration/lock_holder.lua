--- A second Neovim for the manager specs: takes the install lock of one slug in a data dir, says so
--- with a file, and keeps it until it is killed.
local data, slug, plenary = unpack(arg)
vim.opt.rtp:prepend(vim.fn.getcwd())
vim.opt.rtp:append(plenary)
require("devdocs.config").resolve { data_dir = data, notify = false }
local handle = assert(require("devdocs.lock").try("install." .. slug))
assert(vim.fn.writefile({}, data .. "/holder-ready") == 0)
assert(vim.wait(60000, function()
  return handle == nil
end))
