--- Search results as `ui.list` specs: pure, so what the list shows is tested on tables. Hits become
--- sections (one per doc, best hit first), rows and the keys of the window; ui/find.lua is the part
--- that opens it and acts on what is chosen.
local M = {}

--- Entry names shown at most.
M.ENTRY_LIMIT = 100
--- Lines of an entry or page the preview pane gets.
M.PREVIEW_LINES = 400
--- Lines of a page kept above a full-text hit in the preview.
M.CONTEXT_ABOVE = 2

--- The window's keys. `mode` is the one showing now; `t` offers the other. Legend priority: the
--- ones people press most last to drop.
--- @param mode "entries"|"grep"
--- @return table[]
function M.keys(mode)
  return {
    { key = "f", desc = "new query", action = "query", priority = 2 },
    { key = "t", desc = mode == "entries" and "text search" or "entry names", action = "mode", priority = 3 },
    { key = "o", desc = "browser", action = "browser", priority = 4 },
    { key = "y", desc = "yank url", action = "yank", priority = 5 },
    { key = "s", desc = "split", action = "split", priority = 6 },
    { key = "v", desc = "vsplit", action = "vsplit", priority = 6 },
    { key = "T", desc = "tab", action = "tab", priority = 6 },
  }
end

--- The window title.
--- @param query string
--- @param mode "entries"|"grep"
--- @return string
function M.title(query, mode)
  return ("DevDocs %s: %s"):format(mode == "entries" and "search" or "text", query)
end

local function section_title(label, n)
  return ("%s (%d)"):format(label, n)
end

--- Sections of an ordered hit list: one section per doc, in the order each doc first appears, rows in
--- the order of the hits. Row ids are unique even when two names share a path.
--- @param hits table[] entry hits `{ slug, entry }` or grep hits `{ slug, page, line, text }`
--- @param mode "entries"|"grep"
--- @param doc_label fun(slug: string): string
--- @return table[] sections
function M.sections(hits, mode, doc_label)
  local by_slug, order, used = {}, {}, {}
  for _, hit in ipairs(hits) do
    local sec = by_slug[hit.slug]
    if not sec then
      sec = { id = hit.slug, title = "", rows = {}, label = doc_label(hit.slug) }
      by_slug[hit.slug] = sec
      order[#order + 1] = sec
    end
    local row
    if mode == "entries" then
      row = {
        id = ("%s:%s"):format(hit.slug, hit.entry.path),
        label = hit.entry.name,
        hint = hit.entry.type ~= "" and hit.entry.type or nil,
        data = { slug = hit.slug, page = hit.entry.path, entry = hit.entry },
      }
    else
      row = {
        id = ("%s:%s:%d"):format(hit.slug, hit.page, hit.line),
        label = ("%s:%d"):format(hit.page, hit.line),
        hint = hit.text,
        data = { slug = hit.slug, page = hit.page, line = hit.line },
      }
    end
    used[row.id] = (used[row.id] or 0) + 1
    if used[row.id] > 1 then
      row.id = ("%s#%d"):format(row.id, used[row.id])
    end
    sec.rows[#sec.rows + 1] = row
  end
  local out = {}
  for i, sec in ipairs(order) do
    out[i] = { id = sec.id, title = section_title(sec.label, #sec.rows), rows = sec.rows }
  end
  return out
end

--- The list a search with no hits shows: one quiet line that says what to try, not a blank window.
--- @param query string
--- @param mode "entries"|"grep"
--- @param why string|nil an error (rg missing, nothing installed) instead of "no matches"
--- @return table[] sections
function M.empty_sections(query, mode, why)
  local text
  if why then
    text = why
  elseif mode == "entries" then
    text = ("No entry matches “%s”. t searches the text of every page."):format(query)
  else
    text = ("No page contains “%s”. t searches entry names."):format(query)
  end
  return {
    {
      id = "none",
      title = why and "Search failed" or "No results",
      rows = { { id = "none", label = text, hl = why and "danger" or "desc", disabled = true } },
    },
  }
end

--- The lines the preview pane shows for a row.
--- @param data { slug: string, page: string, entry: table|nil, line: integer|nil }
--- @param read { section: fun(slug: string, path: string): string[]|nil, integer|nil, string|nil, page: fun(slug: string, path: string): string[]|nil, string|nil }
--- @return string[]|nil lines, string|nil message
function M.preview(data, read)
  local lines, err, start
  if data.entry then
    lines, start, err = read.section(data.slug, data.entry.path)
    if lines == nil then
      lines, err = read.page(data.slug, data.page)
    end
  else
    lines, err = read.page(data.slug, data.page)
    if lines and data.line then
      lines = vim.list_slice(lines, math.max(1, data.line - M.CONTEXT_ABOVE))
    end
  end
  if not lines then
    return nil, err or "the page is not on disk"
  end
  if #lines > M.PREVIEW_LINES then
    lines = vim.list_slice(lines, 1, M.PREVIEW_LINES)
  end
  return lines
end

return M
