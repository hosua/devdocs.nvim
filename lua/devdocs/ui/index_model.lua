--- A doc's index (the glossary) as a foldable `ui.list`: one section per entry type, the entries as
--- rows. Pure: the tree comes from glossary.build, so what the list shows is tested on tables.
local M = {}

--- Entries a section may hold before the list stops opening it by itself.
M.OPEN_LIMIT = 200

--- The window title: "DevDocs: Python 3.12 · 1,204 entries".
--- @param tree DevDocsGlossary
--- @return string
function M.title(tree)
  local name = tree.name .. ((tree.version or "") ~= "" and (" " .. tree.version) or "")
  return ("DevDocs: %s · %d %s"):format(name, tree.total, tree.total == 1 and "entry" or "entries")
end

--- Row id of an entry: its place in the tree, so two names of one page stay two rows.
--- @param gi integer group index
--- @param ei integer entry index
--- @return string
function M.row_id(gi, ei)
  return ("%d:%d"):format(gi, ei)
end

--- Sections of the tree. A doc with one type (or few entries) opens flat; otherwise every type is
--- folded except the one holding `where` (the entry the viewer is on).
--- @param tree DevDocsGlossary
--- @param where { gi: integer, ei: integer }|nil
--- @return table[] sections
function M.sections(tree, where)
  local out = {}
  for gi, g in ipairs(tree.groups) do
    local rows = {}
    for ei, e in ipairs(g.entries) do
      rows[ei] = {
        id = M.row_id(gi, ei),
        label = e.name,
        data = { slug = tree.slug, entry = e },
      }
    end
    local open = tree.flat or tree.total <= M.OPEN_LIMIT or (where ~= nil and where.gi == gi)
    -- a type meta.json lists but no entry has is not worth a header
    if #rows > 0 then
      out[#out + 1] = { id = "t" .. gi, title = g.name, collapsed = not open, rows = rows }
    end
  end
  return out
end

--- Shown when a doc has no entries at all.
--- @return table[] sections
function M.empty_sections()
  return {
    {
      id = "none",
      title = "No entries",
      rows = {
        {
          id = "none",
          label = "This doc has no index. Reinstall it with u in the manager.",
          hl = "desc",
          disabled = true,
        },
      },
    },
  }
end

--- @param has_back boolean the index was opened from another window (⌫ goes back to it)
--- @return table[]
function M.keys(has_back)
  local keys = {
    { key = "e", desc = "examples", action = "examples", priority = 3 },
    { key = "s", desc = "search doc", action = "search", priority = 4 },
    { key = "o", desc = "browser", action = "browser", priority = 5 },
    { key = "y", desc = "yank url", action = "yank", priority = 6 },
  }
  if has_back then
    table.insert(keys, 1, { key = "<BS>", desc = "back", action = "back", priority = 2 })
  end
  return keys
end

return M
