--- The OpenTUI core (opentui.nvim) as devdocs uses it: one place that says whether it is there
--- and good enough, so every screen picks the core window or its original popup.nvim / telescope
--- window the same way. `require("opentui.ui")` is only ever called here.
local config = require "devdocs.config"

local M = {}

--- Fields devdocs' specs use. A build of opentui.nvim without one of them would raise "unknown
--- field" at open time, so it counts as not installed.
M.REQUIRED = {
  "list",
  "table",
  "input",
  "confirm",
  "preview_pane",
  "search",
  "multi",
  "esc",
  "select_desc",
  "explicit_width",
  "groups",
}

local override -- tests: a table (the fake ui), or false (no core)
local warned = false

--- Replace the core for a spec: a table with the `opentui.ui` shape, false for "not installed", nil
--- to look it up again.
--- @param ui table|false|nil
function M.set(ui)
  override = ui
  warned = false
end

--- @return string[] missing flags of `ui.features`
local function lacks(ui)
  local features = ui.features or {}
  local out = {}
  for _, name in ipairs(M.REQUIRED) do
    if not features[name] then
      out[#out + 1] = name
    end
  end
  return out
end

--- The `opentui.ui` module when the screens should use it, else nil and why.
--- @return table|nil ui, string|nil why
function M.ui()
  local backend = config.get().ui.backend
  if backend == "legacy" then
    return nil, "ui.backend is legacy"
  end
  local ui, why = override, nil
  if override == nil then
    local ok, mod = pcall(require, "opentui.ui")
    if ok then
      ui = mod
    else
      why = "opentui.nvim is not installed"
    end
  elseif override == false then
    ui, why = nil, "opentui.nvim is not installed"
  end
  if ui then
    local missing = lacks(ui)
    if #missing > 0 then
      ui, why = nil, "opentui.nvim is too old (no " .. table.concat(missing, ", ") .. ")"
    end
  end
  if not ui and backend == "core" and not warned then
    warned = true
    vim.notify(("devdocs: ui.backend = core, but %s; using the original windows"):format(why), vim.log.levels.WARN)
  end
  return ui, why
end

--- Does this copy of the core have an optional field (`ui.features.<name>`)?
--- @param ui table|nil
--- @param name string
--- @return boolean
function M.has(ui, name)
  return ui ~= nil and (ui.features or {})[name] == true
end

--- The `search` field of a list or table: the live filter (`/` narrows the rows as you type) when
--- the core has it, else the jump search (`/`, `n`, `N`).
--- A table (the manager) takes the filter only on a core that says so with `table_search_filter`:
--- `ui.table` of the current core accepts a boolean `search` only, although `search_filter` is set.
--- @param ui table|nil
--- @param kind "list"|"table"|nil default "list"
--- @return "filter"|true
function M.search_mode(ui, kind)
  local flag = kind == "table" and "table_search_filter" or "search_filter"
  return M.has(ui, flag) and "filter" or true
end

--- @return boolean
function M.available()
  return (M.ui()) ~= nil
end

return M
