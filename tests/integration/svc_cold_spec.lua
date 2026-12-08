-- 4. Starting Neovim, opening buffers and editing with devdocs configured creates zero service processes,
-- zero sockets and not even the runtime directory.
local support = require "support"
local lib = require "svc_lib"

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")

describe("svc startup is cold", function()
  it("a configured Neovim with buffers and edits starts no service and makes no socket", function()
    local fx = support.install_fixtures()
    local env = lib.env()
    lib.run(function()
      local env_vars = {
        PATH = vim.env.PATH,
        HOME = vim.env.HOME,
        XDG_RUNTIME_DIR = env.base,
        XDG_DATA_HOME = env.base .. "/xdg-data",
        XDG_STATE_HOME = env.base .. "/xdg-state",
        XDG_CONFIG_HOME = env.base .. "/xdg-config",
        XDG_CACHE_HOME = env.base .. "/xdg-cache",
        SVC_ROOT = root,
        SVC_DATA = fx.data,
        SVC_CDN = fx.cdn,
        PLENARY_DIR = vim.env.PLENARY_DIR,
        POPUP_DIR = vim.env.POPUP_DIR,
        DD_RUN = env.base .. "/marker", -- lets the teardown find this child too
      }
      local res = vim
        .system(
          {
            vim.v.progpath,
            "--headless",
            "-u",
            "NONE",
            "-i",
            "NONE",
            "-l",
            root .. "/tests/integration/svc_cold_child.lua",
          },
          { env = env_vars, clear_env = true, text = true, timeout = 60000 }
        )
        :wait()
      eq(0, res.code, res.stderr)
      ok((res.stdout or ""):find "child done", res.stdout)
      eq({}, lib.services(env), "no service process")
      local found = vim.fn.glob(env.base .. "/devdocs-*", false, true)
      eq({}, found, "no runtime directory, so no socket and no lock either")
    end, env)
  end)
end)
