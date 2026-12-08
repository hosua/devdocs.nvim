-- Child of svc_install_spec: one Neovim with devdocs configured as a client of the shared service.
--   SVC_ROLE=asker    installs SVC_SLUGS through installer.install_many, waits for the answer, writes it
--   SVC_ROLE=watcher  opens a "window" (connects, subscribes), listens, asks for nothing
-- Output files in SVC_OUT: hooks.txt (on_install slugs), notify.txt (toasts), own.txt (installer.on events,
-- the installs this Neovim asked for), raw.txt (backend.on_event: every event the service pushed), result.json,
-- ready (connected and listening). The role ends when SVC_OUT/stop exists (or after the answer, for askers).
local root = vim.env.SVC_ROOT
vim.opt.runtimepath:prepend(root)
for _, d in ipairs { vim.env.PLENARY_DIR, vim.env.POPUP_DIR } do
  if d and d ~= "" then
    vim.opt.runtimepath:append(d)
  end
end
package.path = root .. "/tests/?.lua;" .. package.path
local cdnlib = dofile(root .. "/tests/fixtures/cdn.lua")
local out = vim.env.SVC_OUT

local function append(name, line)
  local f = assert(io.open(out .. "/" .. name, "a"))
  f:write(line, "\n")
  f:close()
end

vim.notify = function(msg)
  append("notify.txt", msg)
end

local install = cdnlib.config(vim.env.SVC_CDN)
if vim.env.SVC_TAR and vim.env.SVC_TAR ~= "" then
  install.tar = vim.env.SVC_TAR
end
require("devdocs.config").resolve {
  data_dir = vim.env.SVC_DATA,
  notify = true,
  install = install,
  import = { import_only = true },
  list = { release_dates = false },
  service = { idle_ms = tonumber(vim.env.SVC_IDLE or "1000") },
  hooks = {
    on_install = function(slug)
      append("hooks.txt", slug)
    end,
  },
}
local backend = require "devdocs.backend"
local installer = require "devdocs.installer"
local svc = require "devdocs.svc"
local c = svc.install()
installer.on(function(event, job)
  append("own.txt", ("%s:%s"):format(event, job.slug))
end)
backend.on_event(function(ev)
  append("raw.txt", ("%s:%s:%s"):format(ev.topic, ev.event, ev.job.slug))
end)

local role = vim.env.SVC_ROLE
if role == "watcher" then
  svc.window_opened()
  vim.wait(10000, function()
    return c:state().connected
  end, 20)
  -- the subscription is sent right behind the connect: ask something so it is certainly processed
  local got
  backend.call("hello", {}, function()
    got = true
  end)
  vim.wait(10000, function()
    return got
  end, 20)
  append("ready", "1")
else
  local slugs = vim.split(vim.env.SVC_SLUGS, ",", { plain = true })
  local by_slug = {}
  for _, d in ipairs(cdnlib.DOCS) do
    by_slug[d.slug] = { name = d.name, slug = d.slug, mtime = d.mtime, db_size = d.db_size, release = d.release }
  end
  local result
  installer.install_many(slugs, { docs = by_slug }, function(summary)
    result = summary
  end)
  append("ready", "requested")
  vim.wait(60000, function()
    return result ~= nil
  end, 20)
  local f = assert(io.open(out .. "/result.json", "w"))
  f:write(vim.json.encode(result or { timeout = true }))
  f:close()
  -- let the events and the hook that follow the answer arrive
  vim.wait(600, function()
    return false
  end, 20)
end
vim.wait(60000, function()
  return vim.uv.fs_stat(out .. "/stop") ~= nil or role ~= "watcher"
end, 20)
vim.cmd "qa!"
