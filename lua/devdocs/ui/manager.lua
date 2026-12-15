--- The docs manager (`<leader>dl`, `:DevDocs list`) on the OpenTUI core: a `ui.table` of every doc
--- with version, size, release and state, marks with ␣, and keys that act on the marked docs or the
--- one under the cursor. Installs run through devdocs.installer (so the cross-instance locks of
--- feature/atomic-state still decide who installs what) and their progress shows in the rows and on
--- the `h:busy` line. Without the core, ui/list.lua answers.
local core = require "devdocs.ui.core"
local detect = require "devdocs.detect"
local installer = require "devdocs.installer"
local manifest = require "devdocs.manifest"
local model = require "devdocs.ui.manager_model"
local paths = require "devdocs.paths"
local releases = require "devdocs.releases"
local selection = require "devdocs.ui.selection"
local store = require "devdocs.store"

local M = {}

local ID = "devdocs.manager"

--- The open window: { handle, bufnr, data, listener, timer }
local current

--- Redraw at most this often while installers report progress.
M.REFRESH_MS = 150

local function ui_toast(lines, level)
  local ui = core.ui()
  if ui then
    ui.toast(lines, { level = level or "info" })
  else
    vim.notify("devdocs: " .. table.concat(lines, "\n"), vim.log.levels.INFO)
  end
end

local function installed_metas()
  local out = {}
  for _, slug in ipairs(store.installed()) do
    out[slug] = store.meta(slug)
  end
  return out
end

local function jobs_by_slug()
  local out = {}
  for _, j in ipairs(installer.status()) do
    out[j.slug] = j
  end
  return out
end

local function disabled_slugs()
  local out = {}
  for slug, on in pairs(store.state().enabled) do
    if on == false then
      out[slug] = true
    end
  end
  return out
end

--- The docs this project is missing, as a set of slugs.
local function suggested(bufnr, docs)
  local out = {}
  if #docs == 0 or not vim.api.nvim_buf_is_valid(bufnr) then
    return out
  end
  for _, d in ipairs(detect.missing_docs(bufnr, docs)) do
    out[d.slug] = true
  end
  return out
end

--- Options of the rows: version rows (children) when the core's table folds them.
local function row_opts()
  return { tree = core.has(core.ui(), "table_tree") }
end

--- The marks the window holds now.
local function marks_now()
  local h = current and current.handle
  if not h then
    return {}
  end
  if type(h.marks) == "function" then
    local ok, m = pcall(h.marks, h)
    if ok and type(m) == "table" then
      return m
    end
  end
  return (h.norm and h.norm.marked) or {}
end

local function carry_marks(rows, marked)
  for _, r in ipairs(rows) do
    if marked[r.id] then
      r.marked = true
    end
    if r.children then
      carry_marks(r.children, marked)
    end
  end
end

--- Rows from the current data, with the marks the window holds carried over.
local function rows_now()
  local rows = model.rows(current.data, row_opts())
  local marked = {}
  for _, id in ipairs(marks_now()) do
    marked[id] = true
  end
  carry_marks(rows, marked)
  return rows
end

--- The slugs a key acts on (a parent row stands for its versions).
local function targets(ctx)
  return model.targets(ctx, current.data, row_opts())
end

--- Re-read what is installed and running and push it to the window.
local function refresh()
  if not current or not current.handle:is_open() then
    return
  end
  local d = current.data
  d.installed, d.jobs, d.disabled = installed_metas(), jobs_by_slug(), disabled_slugs()
  current.handle:set_rows(rows_now())
  local busy = model.busy_text(d.jobs)
  if busy then
    current.handle:busy(busy)
  else
    current.handle:idle()
  end
end

--- Redraw from the data now (specs change the data and call this).
M.refresh = refresh

--- Coalesce the installer's progress events into a redraw every REFRESH_MS.
local function refresh_soon()
  if not current or current.timer then
    return
  end
  current.timer = vim.defer_fn(function()
    if current then
      current.timer = nil
      refresh()
    end
  end, M.REFRESH_MS)
end

local function load_release_dates()
  if not current then
    return
  end
  local docs, seen = {}, {}
  for _, d in ipairs(current.data.docs) do
    seen[d.slug] = true
    docs[#docs + 1] = releases.installed_doc(d, current.data.installed[d.slug])
  end
  for slug, meta in pairs(current.data.installed) do
    if not seen[slug] and type(meta) == "table" then
      docs[#docs + 1] = releases.installed_doc(nil, meta, slug)
    end
  end
  releases.dates_for(docs, function(map)
    if current then
      current.data.release_dates = vim.tbl_extend("force", current.data.release_dates, map)
      refresh()
    end
  end)
end

--- Fetch the docs list when the cache is stale (or `force`), then redraw.
local function load_manifest(force)
  manifest.get(function(docs, err)
    if not current then
      return
    end
    if err then
      ui_toast({ err }, docs and "warn" or "error")
    end
    current.loading = false
    current.data.docs = docs or current.data.docs
    current.data.suggested = suggested(current.bufnr, current.data.docs)
    refresh()
    load_release_dates()
  end, { force = force })
end

-- ---------------------------------------------------------------- effects

local function by_slug()
  return manifest.by_slug(current.data.docs)
end

--- Report installs: failures name the doc and why (a lock held by another Neovim reads
--- "already installing <slug> (locked by another Neovim (pid N))").
local function report(summary)
  local bad = vim.tbl_keys(summary.errors)
  table.sort(bad)
  if #bad > 0 then
    local lines = {}
    for _, s in ipairs(bad) do
      lines[#lines + 1] = ("%s: %s"):format(s, summary.errors[s])
    end
    ui_toast(lines, "warn")
  elseif summary.ok > 0 then
    ui_toast({ ("installed %d doc%s"):format(summary.ok, summary.ok == 1 and "" or "s") }, "ok")
  end
  refresh()
end

local function install(slugs, force)
  if #slugs == 0 then
    return
  end
  installer.install_many(slugs, { force = force, docs = by_slug() }, report)
  refresh()
end

local function act_install(ctx)
  local parts = model.split(targets(ctx), current.data)
  if #parts.busy > 0 then
    ui_toast({ ("already installing: %s"):format(table.concat(parts.busy, ", ")) }, "info")
  end
  if #parts.missing == 0 then
    if #parts.installed > 0 and #parts.busy == 0 then
      ui_toast({ "already installed; u reinstalls it" }, "info")
    end
    return
  end
  install(parts.missing, false)
end

local function act_update(ctx)
  local parts = model.split(targets(ctx), current.data)
  if #parts.installed == 0 then
    ui_toast({ "nothing installed to update; i installs it" }, "info")
    return
  end
  install(parts.installed, true)
end

local function act_update_all()
  local slugs = installer.outdated(current.data.docs)
  if #slugs == 0 then
    ui_toast({ "every installed doc is current" }, "ok")
    return
  end
  install(slugs, true)
end

--- d: one confirmation that lists every doc, the disk it frees and where, then the deletes.
local function act_remove(ctx)
  local parts = model.split(targets(ctx), current.data)
  if #parts.busy > 0 then
    ui_toast({ ("not removed while installing: %s"):format(table.concat(parts.busy, ", ")) }, "warn")
  end
  local slugs, locals = {}, {}
  for _, slug in ipairs(parts.installed) do
    table.insert(store.is_local(slug) and locals or slugs, slug)
  end
  if #locals > 0 then
    ui_toast({ ("%s: remove it from `sources` in your config"):format(table.concat(locals, ", ")) }, "info")
  end
  if #slugs == 0 then
    if #locals == 0 then
      ui_toast({ "nothing installed to remove" }, "info")
    end
    return
  end
  local text = selection.confirm_message(slugs, installer.disk_usage(slugs), paths.docs_dir())
  local ui = core.ui()
  ui.confirm {
    title = "Remove docs",
    danger = true,
    lines = vim.split(text, "\n", { plain = true }),
    choices = { { key = "y", label = "remove" }, { key = "n", label = "keep", default = true } },
    on_choice = function(key)
      if key ~= "y" or not current then
        return
      end
      local n, errors = installer.uninstall_many(slugs)
      if #errors > 0 then
        ui_toast({ ("removed %d, failed %d: %s"):format(n, #errors, table.concat(errors, "; ")) }, "warn")
      else
        ui_toast({ ("removed %d doc%s"):format(n, n == 1 and "" or "s") }, "ok")
      end
      current.handle:update { marks = {} }
      refresh()
    end,
  }
end

--- A: install every doc that is not installed yet, after one question naming how many and how much.
local function act_install_all()
  local plan = model.install_all_plan(current.data)
  if #plan.slugs == 0 then
    ui_toast({ "every listed doc is installed or installing" }, "ok")
    return
  end
  core.ui().confirm {
    title = "Install all docs",
    danger = true,
    lines = vim.split(model.install_all_text(plan), "\n", { plain = true }),
    choices = { { key = "y", label = "install all" }, { key = "n", label = "cancel", default = true } },
    on_choice = function(key)
      if key == "y" and current then
        install(plan.slugs, false)
      end
    end,
  }
end

--- a: install the docs this project is missing.
local function act_project()
  local missing = detect.missing_docs(current.bufnr, current.data.docs)
  if #missing == 0 then
    ui_toast({ "the docs this project needs are installed" }, "ok")
    return
  end
  local slugs = vim.tbl_map(function(d)
    return d.slug
  end, missing)
  ui_toast({ ("installing %s"):format(table.concat(slugs, ", ")) }, "info")
  install(slugs, false)
end

--- r: forget what was detected for this project, detect again, fetch the list again.
local function act_refresh()
  require("devdocs").resync()
  load_manifest(true)
end

local function act_toggle(ctx)
  local parts = model.split(targets(ctx), current.data)
  if #parts.installed == 0 then
    ui_toast({ "only installed docs can be enabled or disabled" }, "info")
    return
  end
  store.update_state(function(st)
    for _, slug in ipairs(parts.installed) do
      st.enabled[slug] = st.enabled[slug] == false
    end
    return st
  end)
  refresh()
end

local function open_index(slug)
  if not store.is_installed(slug) then
    ui_toast({ ("%s is not installed; i installs it"):format(slug) }, "info")
    return false
  end
  M.close()
  vim.schedule(function()
    require("devdocs.ui.viewer").open_index(slug, { on_back = M.open })
  end)
  return true
end

local function on_action(action, ctx)
  if not current then
    return
  end
  local row = ctx.row
  if action == "install" then
    act_install(ctx)
  elseif action == "update" then
    act_update(ctx)
  elseif action == "update_all" then
    act_update_all()
  elseif action == "remove" then
    act_remove(ctx)
  elseif action == "install_all" then
    act_install_all()
  elseif action == "project" then
    act_project()
  elseif action == "refresh" then
    act_refresh()
  elseif action == "toggle" then
    act_toggle(ctx)
  elseif action == "browser" and row then
    local slug = row.id
    if row.data and row.data.slugs then
      slug = row.data.slugs[1]
    end
    pcall(vim.ui.open, paths.browser_url(slug, nil))
  end
end

--- The table spec for the current data.
--- @return table
function M.spec()
  local keys = model.keys()
  return {
    id = ID,
    title = "DevDocs",
    columns = model.COLUMNS,
    rows = current.loading and "loading" or rows_now(),
    multi = true,
    search = core.search_mode(core.ui(), "table"),
    select_desc = "open",
    empty = "No docs listed. r fetches the list.",
    keys = keys,
    on_select = function(row)
      if not row then
        return
      end
      if row.data and row.data.group then
        -- a parent opens its newest installed version
        for _, slug in ipairs(row.data.slugs) do
          if current.data.installed[slug] then
            return open_index(slug)
          end
        end
        return
      end
      open_index(row.id)
    end,
    on_action = on_action,
    on_close = function()
      M.teardown()
    end,
  }
end

function M.teardown()
  if current then
    installer.off(current.listener)
    if current.timer then
      pcall(function()
        current.timer:stop()
        current.timer:close()
      end)
    end
    current = nil
  end
end

--- Close the window (also what an index opened from a row does first).
function M.close()
  if current then
    local h = current.handle
    M.teardown()
    h:close()
  end
end

--- @return table|nil data of the open window (specs read it)
function M.data()
  return current and current.data or nil
end

--- Open the manager. Returns false when the core is not available (the caller opens ui/list.lua).
--- @param opts { bufnr: integer|nil }|nil
--- @return boolean opened
function M.open(opts)
  opts = opts or {}
  local ui = core.ui()
  if not ui then
    return false
  end
  if current and current.handle:is_open() then
    current.handle:focus()
    return true
  end
  M.teardown()
  local docs = manifest.cached() or {}
  local bufnr = opts.bufnr or vim.api.nvim_get_current_buf()
  current = {
    bufnr = bufnr,
    loading = #docs == 0 and #store.installed() == 0,
    data = {
      docs = docs,
      installed = installed_metas(),
      jobs = jobs_by_slug(),
      disabled = disabled_slugs(),
      suggested = suggested(bufnr, docs),
      release_dates = {},
    },
  }
  current.listener = function()
    vim.schedule(refresh_soon)
  end
  installer.on(current.listener)
  current.handle = ui.table(M.spec())
  refresh()
  load_release_dates()
  if #docs == 0 or not manifest.is_fresh() then
    load_manifest(false)
  end
  return true
end

--- The manager on the core, or the original list window without it.
function M.open_any(opts)
  if not M.open(opts) then
    require("devdocs.ui.list").open()
  end
end

return M
