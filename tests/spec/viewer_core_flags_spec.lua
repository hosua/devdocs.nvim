--- What the viewer app is told about the core it runs on, so it uses the core's own features where
--- they exist and the older workarounds where they do not.
local app_viewer = require "devdocs.ui.app_viewer"

describe("app_viewer.core_flags", function()
  it("a core with MdView active and renderBlock: both on", function()
    eq(
      { active = true, render_block = true },
      app_viewer.core_flags { mdview_active = true, mdview_render_block = true }
    )
  end)

  it("an older core: both off, so the app silences the page with its key table and draws pairs as text", function()
    eq({ active = false, render_block = false }, app_viewer.core_flags { app_mdview = true })
    eq({ active = false, render_block = false }, app_viewer.core_flags(nil))
  end)

  it("each flag stands alone", function()
    eq({ active = true, render_block = false }, app_viewer.core_flags { mdview_active = true })
    eq({ active = false, render_block = true }, app_viewer.core_flags { mdview_render_block = true })
  end)
end)
