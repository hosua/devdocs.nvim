-- Entry script of the service process (nvim --headless -u NONE -i NONE -S boot.lua). The environment is
-- curated by the client: DD_ROOT (plugin), DD_RTP (dependency dirs, ':'-separated), DD_RUN, DD_DATA,
-- DD_BUILD, DD_IDLE_MS, DD_DYING_MS.
local root = vim.env.DD_ROOT
vim.g.devdocs_svc = true -- the spawn line quits when this script did not run (missing or broken file)
vim.opt.runtimepath:prepend(root)
for dir in (vim.env.DD_RTP or ""):gmatch "[^:]+" do
  vim.opt.runtimepath:append(dir)
end
local ok, err = pcall(function()
  require("devdocs.svc.host").boot_from_env()
end)
if not ok then
  io.stderr:write("devdocs service failed to start: " .. tostring(err) .. "\n")
  vim.schedule(function()
    vim.cmd "cquit 1"
  end)
end
