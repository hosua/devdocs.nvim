--- A doc's index on the OpenTUI core (`<leader>do`, `I` in the viewer, ⏎ on a manager row): the
--- glossary as a foldable `ui.list` with the entry's text in a preview pane. ⏎ opens the entry in
--- the viewer. Without the core the viewer's own index mode answers (ui/viewer.lua).
local core = require "devdocs.ui.core"
local glossary = require "devdocs.ui.glossary"
local index = require "devdocs.index"
local model = require "devdocs.ui.index_model"
local find_model = require "devdocs.ui.find_model"
local paths = require "devdocs.paths"
local store = require "devdocs.store"

local M = {}

local reader = { section = index.section, page = index.page }

--- The list spec of a doc. `on_back`, when given, adds ⌫ back.
--- @param slug string
--- @param opts { path: string|nil, name: string|nil, on_back: fun()|nil }|nil
--- @return table spec
function M.spec(slug, opts)
  opts = opts or {}
  local tree = glossary.build(slug, store.meta_full(slug), store.entries(slug))
  local where, start
  if opts.path or opts.word then
    local gi, ei
    if opts.path then
      gi, ei = glossary.find(tree, opts.path, opts.name)
    else
      gi, ei = glossary.find_name(tree, opts.word)
    end
    if gi then
      where = { gi = gi, ei = ei }
      start = model.row_id(gi, ei)
    end
  end
  local sections = tree.total > 0 and model.sections(tree, where) or model.empty_sections()
  if not start and sections[1] and not sections[1].collapsed then
    start = sections[1].rows[1].id
  end
  local function open(data, view_mode)
    vim.schedule(function()
      require("devdocs.ui.viewer").open {
        slug = data.slug,
        path = data.entry.path,
        entry = data.entry,
        mode = "section",
        view_mode = view_mode,
      }
    end)
  end
  local spec = {
    id = "devdocs.index",
    title = model.title(tree),
    sections = sections,
    columns = 1,
    search = core.search_mode(core.ui()),
    select_desc = "open",
    keys = model.keys(opts.on_back ~= nil),
    start = start,
    on_close = function()
      vim.schedule(store.release)
    end,
    on_select = function(row, ctx)
      if not row.data then
        return
      end
      ctx.handle:close "select"
      open(row.data)
    end,
    on_action = function(action, ctx)
      local data = ctx.row and ctx.row.data
      if action == "back" then
        ctx.handle:close()
        if opts.on_back then
          vim.schedule(opts.on_back)
        end
      elseif action == "search" then
        ctx.handle:close()
        vim.schedule(function()
          require("devdocs").search("@" .. slug .. " ")
        end)
      elseif not data then
        return
      elseif action == "examples" then
        ctx.handle:close "select"
        vim.schedule(function()
          require("devdocs.ui.viewer").open {
            slug = data.slug,
            path = data.entry.path,
            entry = data.entry,
            mode = "examples",
          }
        end)
      elseif action == "browser" then
        pcall(vim.ui.open, paths.browser_url(data.slug, data.entry.path))
      elseif action == "yank" then
        local url = paths.browser_url(data.slug, data.entry.path)
        vim.fn.setreg("+", url)
        vim.fn.setreg('"', url)
        vim.notify("devdocs: yanked " .. url)
      end
    end,
  }
  if tree.total > 0 then
    spec.preview = {
      position = "right",
      size = 0.5,
      on_preview = function(row, cb)
        if not row.data then
          cb(nil, "nothing to preview")
          return
        end
        local lines, message =
          find_model.preview({ slug = row.data.slug, page = row.data.entry.path, entry = row.data.entry }, reader)
        if lines then
          cb(lines)
        else
          cb(nil, message)
        end
      end,
    }
  end
  return spec
end

--- Open the index of an installed doc. Returns false when the core is not available.
--- @param slug string
--- @param opts { path: string|nil, name: string|nil, on_back: fun()|nil }|nil
--- @return boolean opened
function M.open(slug, opts)
  local ui = core.ui()
  if not ui then
    return false
  end
  ui.list(M.spec(slug, opts))
  return true
end

return M
