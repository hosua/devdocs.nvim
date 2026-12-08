-- Child of svc_cold_spec: a plain Neovim with devdocs configured, opening and editing buffers for ~3 s.
local root = vim.env.SVC_ROOT
vim.opt.runtimepath:prepend(root)
for _, d in ipairs { vim.env.PLENARY_DIR, vim.env.POPUP_DIR } do
  if d and d ~= "" then
    vim.opt.runtimepath:append(d)
  end
end
package.path = root .. "/tests/?.lua;" .. package.path
local cdnlib = dofile(root .. "/tests/fixtures/cdn.lua")
require("devdocs").setup {
  data_dir = vim.env.SVC_DATA,
  notify = false,
  install = cdnlib.config(vim.env.SVC_CDN),
  import = { docs = { "alpha", "beta~2" } },
  install_as_needed = true,
  list = { release_dates = false },
}
for i = 1, 3 do
  local buf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_set_current_buf(buf)
  vim.bo[buf].filetype = "lua"
  vim.api.nvim_exec_autocmds("FileType", { buffer = buf })
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "local x = " .. i, "print(x)" })
end
vim.wait(3000, function()
  return false
end, 20)
io.stdout:write "child done\n"
vim.cmd "qa!"
