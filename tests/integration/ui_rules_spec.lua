--- Drift against design/docs/07-ui-guidelines.md: every spec the core windows are given follows the
--- house rules (one key table feeds legend and binding, icons not angle-bracket names, danger for
--- what loses data, tokens not colours, empty states, esc only on transient pickers), and no screen
--- draws a window of its own. A change to a screen that breaks a rule fails here.
local support = require "support"
support.use_core()
if not pcall(require, "opentui.spec") then
  return support.skip("ui rules", "opentui.nvim is not on the runtimepath")
end

local fixtures = support.install_fixtures()
local keys = require "opentui.keys"
local find = require "devdocs.ui.find"
local index = require "devdocs.ui.index"
local manager = require "devdocs.ui.manager"
local search = require "devdocs.search"
local installer = require "devdocs.installer"

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")

--- Every window spec the screens produce, with the kind of window it is.
local function specs()
  local out = {}
  local hits = search.entries("greet", { "alpha", "beta~2" }, {})
  out.find =
    { kind = "list", transient = true, spec = find.spec { query = "greet", mode = "entries", bufnr = 0, hits = hits } }
  out.find_none =
    { kind = "list", transient = true, spec = find.spec { query = "zz", mode = "entries", bufnr = 0, hits = {} } }
  out.find_grep = {
    kind = "list",
    transient = true,
    spec = find.spec {
      query = "banner",
      mode = "grep",
      bufnr = 0,
      hits = { { slug = "beta~2", page = "index", line = 6, col = 1, text = "Beta greeting banner.", priority = 1 } },
    },
  }
  out.index = { kind = "list", transient = false, spec = index.spec("alpha", { on_back = function() end }) }
  local real = require("opentui.ui").table
  local manager_spec
  require("opentui.ui").table = function(s)
    manager_spec = s
    return setmetatable({}, {
      __index = function()
        return function() end
      end,
    })
  end
  manager.open()
  manager.teardown()
  require("opentui.ui").table = real
  out.manager = { kind = "table", transient = false, spec = manager_spec }
  return out
end

local ALL = specs()

describe("ui rules (07)", function()
  it("every spec is valid for the core, which rejects unknown fields and reserved keys", function()
    for name, s in pairs(ALL) do
      local norm = s.kind == "list" and require("opentui.spec").normalize(s.spec)
        or require("opentui.pane").normalize(s.kind, s.spec)
      ok(norm, name)
    end
  end)

  it(
    "legend entries come from the key table: every key has a description and an action, none is bound twice",
    function()
      for name, s in pairs(ALL) do
        local seen = {}
        for _, k in ipairs(s.spec.keys or {}) do
          ok(type(k.desc) == "string" and k.desc ~= "", name .. ": " .. k.key .. " has no description")
          ok(type(k.action) == "string" and k.action ~= "", name .. ": " .. k.key .. " has no action")
          ok(not seen[k.key], name .. ": " .. k.key .. " is bound twice")
          seen[k.key] = true
          ok(not k.desc:find("<", 1, true), name .. ": the description names a key as <...>: " .. k.desc)
          ok(not k.desc:find "^%u+$", name .. ": a description is words, not a key name: " .. k.desc)
        end
      end
    end
  )

  it("keys the legend draws as icons stay in notation the core maps to icons", function()
    for name, s in pairs(ALL) do
      for _, k in ipairs(s.spec.keys or {}) do
        local icon = keys.icon(k.key)
        ok(not icon:find "^<[A-Za-z]+>$" or icon:find "^<C%-", name .. ": " .. k.key .. " is drawn as " .. icon)
      end
    end
  end)

  it("anything that deletes is a danger key", function()
    for name, s in pairs(ALL) do
      for _, k in ipairs(s.spec.keys or {}) do
        if k.desc:lower():find "remove" or k.desc:lower():find "delete" or k.desc:lower():find "discard" then
          eq(true, k.danger, name .. ": " .. k.key .. " (" .. k.desc .. ") loses data and is not marked danger")
        end
      end
    end
  end)

  it("Esc closes a transient picker (the search); a main window answers to q only", function()
    for name, s in pairs(ALL) do
      eq(s.transient and "close" or nil, s.spec.esc, name)
    end
  end)

  it("titles are plain words: no counts (the core adds them), no padding", function()
    for name, s in pairs(ALL) do
      ok(s.spec.title and s.spec.title ~= "", name .. ": no title")
      ok(not s.spec.title:find "^%s" and not s.spec.title:find "%s$", name .. ": padded title")
      for _, sec in ipairs(s.spec.sections or {}) do
        ok(not sec.title:find "%(%d+%)%s*$", name .. ": a section title carries its own count: " .. sec.title)
      end
    end
  end)

  it("colour is a token, never a hex value or a highlight group", function()
    for name, s in pairs(ALL) do
      local text = vim.inspect(s.spec)
      ok(not text:find "#%x%x%x%x%x%x", name .. ": hex colour in the spec")
      ok(not text:find "Devdocs" and not text:find "DevDocs[A-Z]", name .. ": a highlight group in the spec")
    end
  end)

  it("every window has an empty state in words", function()
    local none = ALL.find_none.spec
    eq("No results", none.sections[1].title)
    ok(ALL.manager.spec.empty and ALL.manager.spec.empty ~= "")
    local saved = require("devdocs.store").entries
    require("devdocs.store").entries = function()
      return {}
    end
    local empty = index.spec "alpha"
    require("devdocs.store").entries = saved
    eq("No entries", empty.sections[1].title)
  end)

  it("a loading manager says so (rows = loading)", function()
    local manifest, store = require "devdocs.manifest", require "devdocs.store"
    local cached, installed = manifest.cached, store.installed
    manifest.cached = function()
      return nil
    end
    store.installed = function()
      return {}
    end
    local got
    local real = require("opentui.ui").table
    require("opentui.ui").table = function(s)
      got = s
      return setmetatable({}, {
        __index = function()
          return function() end
        end,
      })
    end
    manager.open()
    manager.teardown()
    require("opentui.ui").table = real
    manifest.cached, store.installed = cached, installed
    eq("loading", got.rows)
  end)

  it("the new screens draw nothing themselves: no popup.nvim, no window API, no highlight code", function()
    for _, file in ipairs { "find", "find_model", "manager", "manager_model", "index", "index_model", "core" } do
      local text = table.concat(vim.fn.readfile(root .. "/lua/devdocs/ui/" .. file .. ".lua"), "\n")
      ok(not text:find 'require%s*%(?%s*"popup', file .. " requires popup.nvim")
      ok(
        not text:find "nvim_open_win" and not text:find "nvim_set_hl" and not text:find "nvim_buf_set_extmark",
        file .. " draws"
      )
    end
    ok(fixtures and installer)
  end)
end)
