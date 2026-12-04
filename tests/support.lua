--- Shared by the specs of the OpenTUI windows: the two fixture docs installed through the real
--- installer from a file:// CDN into a throwaway data dir (never the owner's), and the core's fake
--- host (a scripted peer for the binary) when opentui.nvim is on the runtimepath.
local M = {}

--- Point devdocs at a throwaway data dir and the fixture CDN; install `alpha` and `beta~2`
--- (tests/fixtures/cdn.lua) unless `opts.install` is false. Blocks until both are on disk.
--- @param opts { install: boolean|nil }|nil
--- @return { data: string, cdn: string, manifest: table[] }
function M.install_fixtures(opts)
  opts = opts or {}
  local config = require "devdocs.config"
  local store = require "devdocs.store"
  local installer = require "devdocs.installer"
  local cdnlib = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fixtures/cdn.lua")
  local real = vim.fn.expand "~/.local/share/nvim"
  local data = tmpdir()
  assert(not vim.startswith(data, real), "refusing to touch the real data dir")
  local cdn = tmpdir()
  local manifest = cdnlib.build(cdn)
  config.resolve {
    data_dir = data,
    notify = false,
    install = cdnlib.config(cdn),
    import = { import_only = true },
    list = { release_dates = false },
  }
  store.invalidate()
  require("devdocs.detect").reset_cache()
  if opts.install == false then
    return { data = data, cdn = cdn, manifest = manifest }
  end
  local pending = #manifest
  for _, doc in ipairs(manifest) do
    installer.install(doc.slug, { doc = doc }, function(ok_, err)
      assert(ok_, err)
      pending = pending - 1
    end)
  end
  assert(
    vim.wait(30000, function()
      return pending == 0
    end, 20),
    "fixture docs were not installed"
  )
  return { data = data, cdn = cdn, manifest = manifest }
end

--- The core's `fake_host` module, or nil (and why) when opentui.nvim is not on the runtimepath.
--- @return table|nil fake, string|nil why
function M.fake_host()
  local ok_, fake = pcall(require, "fake_host")
  if ok_ then
    return fake
  end
  return nil, "opentui.nvim tests are not on the path (set OPENTUI_DIR)"
end

--- Let `devdocs.ui.core` find opentui.nvim (run.lua turns it off for every spec file).
function M.use_core()
  require("devdocs.ui.core").set(nil)
end

--- The last preview pane content the window was sent (a patch of path "preview"), or nil.
--- @param rec table fake_host rig
--- @return table|nil
function M.preview(rec)
  for i = #rec.sent, 1, -1 do
    local env = rec.sent[i].env
    if env.name == "patch" then
      for j = #env.payload.ops, 1, -1 do
        if env.payload.ops[j].path == "preview" then
          return env.payload.ops[j].value
        end
      end
    end
  end
end

--- Say a spec file is skipped, once.
function M.skip(what, why)
  io.stdout:write(("skip %s: %s\n"):format(what, why))
end

--- hello + ready for the window the fake host just launched.
--- @param rec table fake_host rig
--- @return string session id
function M.ready(rec)
  local id = rec.opts.env.OPENTUI_NVIM_SESSION
  eq({ ok = true }, rec.peer(id, "hello", { protocol = 1, binary_version = "0.1.0", kind = "host", chan = 5 }))
  eq({ ok = true }, rec.peer(id, "event", { action = "ready" }))
  return id
end

return M
