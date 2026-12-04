local model = require "devdocs.ui.find_model"

local function entry_hit(slug, name, path, type_)
  return { slug = slug, entry = { name = name, path = path, type = type_ or "" } }
end

local labels = { css = "CSS", ["python~3.12"] = "Python 3.12" }
local function label(slug)
  return labels[slug] or slug
end

describe("find_model", function()
  it("groups entry hits by doc in the order each doc first appears", function()
    local sections = model.sections({
      entry_hit("python~3.12", "map()", "lib#map", "Function"),
      entry_hit("css", "grid", "p/grid"),
      entry_hit("python~3.12", "mapping", "lib#mapping"),
    }, "entries", label)
    eq({ "python~3.12", "css" }, { sections[1].id, sections[2].id })
    eq("Python 3.12 (2)", sections[1].title)
    eq("CSS (1)", sections[2].title)
    eq(
      { "map()", "mapping" },
      vim.tbl_map(function(r)
        return r.label
      end, sections[1].rows)
    )
    eq("Function", sections[1].rows[1].hint)
    eq(nil, sections[1].rows[2].hint)
    eq(
      { slug = "python~3.12", page = "lib#map", entry = { name = "map()", path = "lib#map", type = "Function" } },
      sections[1].rows[1].data
    )
  end)

  it("gives two names of one path distinct row ids", function()
    local rows =
      model.sections({ entry_hit("css", "a", "p#x"), entry_hit("css", "b", "p#x") }, "entries", label)[1].rows
    ok(rows[1].id ~= rows[2].id, "duplicate ids")
  end)

  it("shows a text hit as page:line with the matched line", function()
    local sections = model.sections(
      { { slug = "css", page = "p/grid", line = 12, col = 3, text = "grid gap", priority = 1 } },
      "grep",
      label
    )
    local row = sections[1].rows[1]
    eq("p/grid:12", row.label)
    eq("grid gap", row.hint)
    eq({ slug = "css", page = "p/grid", line = 12 }, row.data)
  end)

  it("says what to try when nothing matched, as one disabled quiet row", function()
    local sections = model.empty_sections("zzz", "entries")
    eq("No results", sections[1].title)
    eq(true, sections[1].rows[1].disabled)
    eq("desc", sections[1].rows[1].hl)
    ok(sections[1].rows[1].label:find("zzz", 1, true))
    ok(sections[1].rows[1].label:find("t searches", 1, true), "names the other mode")
    eq("danger", model.empty_sections("zzz", "grep", "rg is not installed")[1].rows[1].hl)
  end)

  it("keys: every key has a description, an action and a legend priority, none is the core's", function()
    local has_core, keys = pcall(require, "opentui.keys")
    for _, mode in ipairs { "entries", "grep" } do
      local seen = {}
      for _, k in ipairs(model.keys(mode)) do
        ok(k.desc ~= "" and k.action ~= "" and k.priority >= 2)
        ok(not seen[k.key], "key bound twice: " .. k.key)
        seen[k.key] = true
        if has_core then
          ok(not keys.is_reserved_in(k.key, { kind = "list", preview = true }), k.key .. " is a core key")
        end
      end
    end
    eq("text search", model.keys("entries")[2].desc)
    eq("entry names", model.keys("grep")[2].desc)
  end)

  it("preview: an entry shows its section, a text hit the page from just above the line", function()
    local read = {
      section = function(_, path)
        return { "# " .. path, "body" }, 1
      end,
      page = function(_, path)
        local lines = {}
        for i = 1, 30 do
          lines[i] = path .. i
        end
        return lines
      end,
    }
    eq({ "# x#a", "body" }, model.preview({ slug = "s", page = "x#a", entry = { path = "x#a" } }, read))
    local lines = model.preview({ slug = "s", page = "p", line = 10 }, read)
    eq("p8", lines[1])
    local none, message = model.preview({ slug = "s", page = "p" }, {
      section = function() end,
      page = function()
        return nil, "gone"
      end,
    })
    eq({ nil, "gone" }, { none, message })
    local long = model.preview({ slug = "s", page = "p" }, {
      page = function()
        return vim.fn.range(1, 1000)
      end,
    })
    eq(model.PREVIEW_LINES, #long)
  end)
end)
