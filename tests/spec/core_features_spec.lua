--- How the screens pick the optional fields of the core: live filter and version rows when this
--- copy of opentui.nvim has them, the older behaviour when it does not.
local core = require "devdocs.ui.core"

describe("core feature picks", function()
  it("search is the live filter when the core has search_filter, else jump", function()
    eq("filter", core.search_mode { features = { search_filter = true } })
    eq(true, core.search_mode { features = { search = true } })
    eq(true, core.search_mode { features = {} })
    eq(true, core.search_mode(nil))
  end)

  it("a table filters only on a core with table_search_filter (search_filter is the list's flag)", function()
    eq(true, core.search_mode({ features = { search_filter = true } }, "table"))
    eq("filter", core.search_mode({ features = { table_search_filter = true } }, "table"))
    eq(true, core.search_mode({ features = { table_search_filter = true } }, "list"))
  end)

  it("version rows need table_tree", function()
    eq(true, core.has({ features = { table_tree = true } }, "table_tree"))
    eq(false, core.has({ features = {} }, "table_tree"))
    eq(false, core.has(nil, "table_tree"))
  end)

  it("a core without the optional fields still counts as installed", function()
    local fake = { features = {} }
    for _, name in ipairs(core.REQUIRED) do
      fake.features[name] = true
    end
    core.set(fake)
    eq(fake, (core.ui()))
    core.set(nil)
  end)
end)
