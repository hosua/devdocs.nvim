--- Search on the OpenTUI core (`<leader>df`, `:DevDocs search`): ask for a query, then show the hits
--- as a `ui.list` grouped by doc with the entry's text in a preview pane. Entry names are the
--- default (fuzzy-ranked, like devdocs.io's box); `t` switches to full text (ripgrep over the pages).
--- `@slug ` at the start of a query narrows it to one doc. Choosing a row opens the viewer.
--- Without the core, ui/search.lua (telescope) or init.search's quickfix list answers instead.
local core = require "devdocs.ui.core"
local detect = require "devdocs.detect"
local index = require "devdocs.index"
local model = require "devdocs.ui.find_model"
local paths = require "devdocs.paths"
local picker = require "devdocs.ui.picker"
local search = require "devdocs.search"
local store = require "devdocs.store"
local viewer = require "devdocs.ui.viewer"

local M = {}

local ID = "devdocs.find"

local function notify(msg, level)
  vim.notify("devdocs: " .. msg, level or vim.log.levels.INFO)
end

--- "@css grid" -> the slugs "css" names (a prefix matches every version), "grid".
--- @param prompt string
--- @param order string[] the buffer's docs first
--- @return string[] slugs, string text
function M.scope(prompt, order)
  local slug_filter, text = search.parse_query(prompt)
  if slug_filter then
    return vim.tbl_filter(function(s)
      return s == slug_filter or vim.startswith(s, slug_filter)
    end, store.installed()),
      text
  end
  return order, text
end

local reader = {
  section = index.section,
  page = index.page,
}

--- Open a hit in the viewer.
--- @param data table a row's data
--- @param view_mode string|nil
local function open_hit(data, view_mode)
  local v = {
    slug = data.slug,
    path = data.page,
    entry = data.entry or index.entry_for_path(data.slug, data.page),
    mode = data.entry and "section" or "page",
    line = data.line,
    view_mode = view_mode,
  }
  -- the list has closed and given the cursor back; open on the next tick so the viewer's float
  -- is not opened while that focus change is still being made
  vim.schedule(function()
    viewer.open(v)
  end)
end

--- @param ctx table `ctx` of an on_select / on_action call
--- @return table|nil data
local function data_of(ctx)
  local row = ctx.row
  return row and row.data or nil
end

--- The list spec for a result set. Pure given its arguments (the callbacks are closures over
--- `state`), so a spec can check it against the core's validator.
--- @param state { query: string, mode: "entries"|"grep", bufnr: integer, hits: table[], why: string|nil }
--- @return table spec
function M.spec(state)
  local sections
  if #state.hits == 0 then
    sections = model.empty_sections(state.query, state.mode, state.why)
  else
    sections = model.sections(state.hits, state.mode, picker.doc_label)
  end
  local function again(next_query, next_mode)
    vim.schedule(function()
      M.show(next_query, next_mode, state.bufnr)
    end)
  end
  local function act_on(action, ctx)
    local data = data_of(ctx)
    if action == "query" then
      ctx.handle:close()
      vim.schedule(function()
        M.open(state.query, { mode = state.mode, bufnr = state.bufnr, force_prompt = true })
      end)
    elseif action == "mode" then
      ctx.handle:close()
      again(state.query, state.mode == "entries" and "grep" or "entries")
    elseif not data then
      return
    elseif action == "browser" then
      pcall(vim.ui.open, paths.browser_url(data.slug, data.page))
    elseif action == "yank" then
      local url = paths.browser_url(data.slug, data.page)
      vim.fn.setreg("+", url)
      vim.fn.setreg('"', url)
      notify("yanked " .. url)
    elseif action == "split" or action == "vsplit" or action == "tab" then
      ctx.handle:close "select"
      open_hit(data, action)
    end
  end
  local spec = {
    id = ID,
    title = model.title(state.query, state.mode),
    sections = sections,
    columns = 1,
    search = core.search_mode(core.ui()),
    esc = "close",
    select_desc = "open",
    on_close = function()
      vim.schedule(store.release)
    end,
    keys = model.keys(state.mode),
    preview = {
      position = "right",
      size = 0.5,
      on_preview = function(row, cb)
        if not row.data then
          cb(nil, "nothing to preview")
          return
        end
        local lines, message = model.preview(row.data, reader)
        if lines then
          cb(lines)
        else
          cb(nil, message)
        end
      end,
    },
    on_select = function(row, ctx)
      if not row.data then
        return
      end
      ctx.handle:close "select"
      open_hit(row.data)
    end,
    on_action = act_on,
  }
  if #state.hits == 0 then
    -- nothing to preview: the pane would only say "Nothing selected"
    spec.preview = nil
  else
    -- the cursor starts on the best hit, so ⏎ opens it and the pane already shows it
    spec.start = sections[1].rows[1].id
  end
  return spec
end

--- Show the hits of `query`.
--- @param query string "text" or "@doc text"
--- @param mode "entries"|"grep"|nil default entries
--- @param bufnr integer|nil the buffer whose docs rank first
function M.show(query, mode, bufnr)
  local ui = core.ui()
  if not ui then
    return
  end
  mode = mode or "entries"
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local order = detect.search_order(bufnr)
  local slugs, text = M.scope(query, order)
  local state = { query = query, mode = mode, bufnr = bufnr, hits = {} }
  if text == "" then
    return M.open(query, { mode = mode, bufnr = bufnr, force_prompt = true })
  end
  if #slugs == 0 then
    state.why = "No installed doc matches that @name. :DevDocs list shows what is installed."
    ui.list(M.spec(state))
    return
  end
  if mode == "entries" then
    state.hits = search.entries(text, slugs, { limit = model.ENTRY_LIMIT })
    ui.list(M.spec(state))
    return
  end
  local toast = ui.toast({ ("Searching the text of %d doc%s…"):format(#slugs, #slugs == 1 and "" or "s") }, {
    level = "info",
    timeout_ms = 60000,
  })
  search.grep(text, slugs, nil, function(hits, err)
    if toast and toast.close then
      pcall(toast.close)
    end
    state.hits = hits or {}
    state.why = err
    ui.list(M.spec(state))
  end)
end

--- `<leader>df`: ask for the query (unless one is given), then show the hits.
--- @param prompt string|nil initial text ("map", "@css grid", "@python ")
--- @param opts { mode: "entries"|"grep"|nil, bufnr: integer|nil, force_prompt: boolean|nil }|nil
function M.open(prompt, opts)
  opts = opts or {}
  local ui = core.ui()
  if not ui then
    return
  end
  local bufnr = opts.bufnr or vim.api.nvim_get_current_buf()
  if #detect.search_order(bufnr) == 0 then
    notify("no docs installed yet (:DevDocs install, :DevDocs list)", vim.log.levels.WARN)
    return
  end
  local _, text = search.parse_query(prompt or "")
  if text ~= "" and not opts.force_prompt then
    M.show(prompt, opts.mode, bufnr)
    return
  end
  ui.input {
    id = "devdocs.find.query",
    title = "DevDocs search",
    prompt = "Find (@doc narrows)",
    default = prompt or "",
    on_submit = function(answer)
      if answer and vim.trim(answer) ~= "" then
        M.show(vim.trim(answer), opts.mode, bufnr)
      end
    end,
  }
end

return M
