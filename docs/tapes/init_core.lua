-- Editor for the local-source viewer tape: this checkout, popup.nvim and opentui.nvim (from
-- $POPUP_DIR, $OPENTUI_DIR and $PLENARY_DIR (when the core needs it)), one local doc folder from $DEVDOCS_LOCAL, nothing else.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:gsub("^@", ""), ":p:h:h:h")
vim.opt.runtimepath:prepend(root)
vim.opt.runtimepath:append(assert(os.getenv "POPUP_DIR", "POPUP_DIR is not set"))
vim.opt.runtimepath:append(assert(os.getenv "OPENTUI_DIR", "OPENTUI_DIR is not set"))
if os.getenv "PLENARY_DIR" then
  vim.opt.runtimepath:append(os.getenv "PLENARY_DIR")
end
vim.o.termguicolors = true
vim.o.winborder = "rounded"
require("devdocs").setup {
  data_dir = assert(os.getenv "DEVDOCS_DATA", "DEVDOCS_DATA is not set"),
  install_as_needed = false,
  import = { import_only = true },
  sources = { { name = "opentui", path = assert(os.getenv "DEVDOCS_LOCAL", "DEVDOCS_LOCAL is not set") } },
}
