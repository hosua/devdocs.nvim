local glossary = require "devdocs.ui.glossary"
local model = require "devdocs.ui.index_model"

local function entries(type_, names)
  local out = {}
  for i, n in ipairs(names) do
    out[i] = { name = n, path = "p#" .. n, type = type_ }
  end
  return out
end

local function tree(groups, version)
  local all = {}
  for type_, names in pairs(groups) do
    vim.list_extend(all, entries(type_, names))
  end
  table.sort(all, function(a, b)
    return a.name < b.name
  end)
  return glossary.build("lua~5.4", { name = "Lua", release = version or "5.4.7" }, all)
end

describe("index_model", function()
  it("titles the window with the doc, its version and the entry count", function()
    eq("DevDocs: Lua 5.4.7 · 3 entries", model.title(tree { API = { "a", "b" }, Class = { "z" } }))
    eq("DevDocs: Lua · 1 entry", model.title(tree({ API = { "a" } }, "")))
  end)

  it("one section per type, an entry per row, ids that stay unique for two names of one page", function()
    local t = tree { API = { "a", "b" }, Class = { "z" } }
    local sections = model.sections(t)
    eq(
      { "API", "Class" },
      vim.tbl_map(function(s)
        return s.title
      end, sections)
    )
    eq(
      { "1:1", "1:2" },
      vim.tbl_map(function(r)
        return r.id
      end, sections[1].rows)
    )
    eq("a", sections[1].rows[1].label)
    eq("lua~5.4", sections[1].rows[1].data.slug)
    eq("p#a", sections[1].rows[1].data.entry.path)
  end)

  it("a small doc opens its sections; a big one folds all but the entry's type", function()
    local names = {}
    for i = 1, model.OPEN_LIMIT + 10 do
      names[i] = ("n%04d"):format(i)
    end
    local big = tree { API = names, Class = { "C" } }
    local folded = model.sections(big)
    eq({ true, true }, { folded[1].collapsed, folded[2].collapsed })
    local shown = model.sections(big, { gi = 2, ei = 1 })
    eq({ true, false }, { shown[1].collapsed, shown[2].collapsed })
    eq(
      { false, false },
      vim.tbl_map(function(s)
        return s.collapsed
      end, model.sections(tree { API = { "a" }, Class = { "C" } }))
    )
  end)

  it("leaves out a type that has no entry", function()
    local t = glossary.build("x", { types = { { name = "Empty" }, { name = "API" } } }, entries("API", { "a" }))
    eq(
      { "API" },
      vim.tbl_map(function(s)
        return s.title
      end, model.sections(t))
    )
  end)

  it("says so when a doc has no entries", function()
    eq("No entries", model.empty_sections()[1].title)
    eq(true, model.empty_sections()[1].rows[1].disabled)
  end)

  it("keys: ⌫ back only when there is somewhere to go back to; none is the core's", function()
    local plain, back = model.keys(false), model.keys(true)
    eq(#plain + 1, #back)
    eq("back", back[1].action)
    local has_core, keys = pcall(require, "opentui.keys")
    if has_core then
      for _, k in ipairs(back) do
        ok(not keys.is_reserved_in(k.key, { kind = "list", preview = true }), k.key .. " is a core key")
      end
    end
  end)
end)
