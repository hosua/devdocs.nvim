--- Frames of the viewer app (opentui/viewer.tsx) on the local fixture doc: the index on the left,
--- the page on the right, example and output side by side or hidden, links, history, focus.
--- The binary runs the app standalone, so the pages are handed over in the args.
local support = require "support"
support.use_core()
local frames = require "frames_lib"
if not frames.core() then
  return support.skip("viewer frames", "opentui-nvim is not built (make build in opentui.nvim)")
end
local config = require "devdocs.config"
local store = require "devdocs.store"
local viewer = require "devdocs.ui.app_viewer"

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")
local SLUG = "opentui~local"

config.resolve {
  data_dir = tmpdir(),
  notify = false,
  sources = { { name = "opentui", path = root .. "/tests/fixtures/localdocs/api" } },
}
store.invalidate()

--- The args the window mounts with, plus every page of the doc for the standalone run.
local function args(path)
  local a = assert(viewer.args { slug = SLUG, path = path })
  a.pages = {}
  for _, e in ipairs(store.entries(SLUG)) do
    a.pages[e.path] = viewer.page(SLUG, e.path)
  end
  return a
end

--- `core` replaces what the app is told about the core (`{}` is a core without MdView active and renderBlock).
local function check(path, steps, size, core)
  local a = args(path)
  if core then
    a.core = core
  end
  frames.check_app(viewer.ENTRY, a, steps, size)
end

describe("viewer frames", function()
  it("rule 07: the legend lists every key that does something, and only those", function()
    -- a page with a hidden output and a link: every key of the page is live; wide, so nothing drops
    check("ui.notice", { { wait = "idle" }, { key = "tab" }, { frame = "viewer-legend" } }, "205x20")
    local frame = vim.fn.readfile(frames.golden .. "/viewer-legend.txt")
    local legend = frame[#frame]
    for _, item in ipairs {
      "j k move",
      "⇥/⇧⇥ link",
      "⏎ follow",
      "] next",
      "[ prev",
      "I index",
      "y yank code",
      "e buffer",
      "o output",
      "q/Esc quit",
    } do
      ok(legend:find(item, 1, true), ("legend lacks %q: %s"):format(item, legend))
    end
    -- the aliases (BS for H, C-w for I) and the silenced keys are bound but not listed
    ok(not legend:find("C-w", 1, true) and not legend:find("backspace", 1, true), legend)
  end)

  -- The first G of a freshly mounted page can land short (97%, not 100%): the virtualised MdView has not
  -- measured the bottom yet, and one run in three drew that frame, on the base too. A second G once the
  -- window is idle always reaches the end (30 of 30 runs, with and without the core's MdView features).
  it("a wide window: the index left, the page right, a pair that fits side by side", function()
    check("levels", {
      { wait = "idle" },
      { key = "G" },
      { wait = "idle" },
      { key = "G" },
      { wait = "idle" },
      { frame = "viewer-wide" },
    }, "126x26")
  end)

  it("a pair that does not fit hides its output; o shows it stacked, o again hides it", function()
    check("ui.notice", {
      { wait = "idle" },
      { frame = "viewer-hidden" },
      { key = "o" },
      { wait = "idle" },
      { frame = "viewer-stacked" },
    }, "110x24")
  end)

  it("Tab picks a link, ⏎ follows it, H goes back and L forward", function()
    check("ui.notice", {
      { wait = "idle" },
      { key = "tab" },
      { frame = "viewer-link" },
      { key = "return" },
      { wait = "idle" },
      { frame = "viewer-followed" },
      { key = "H" },
      { wait = "idle" },
      { frame = "viewer-back" },
      { key = "L" },
      { wait = "idle" },
      { frame = "viewer-forward" },
    }, "110x24")
  end)

  it("] and [ walk the entries of the doc", function()
    check("ui.notice", {
      { wait = "idle" },
      { key = "[" },
      { wait = "idle" },
      { frame = "viewer-prev" },
      { key = "]" },
      { key = "]" },
      { wait = "idle" },
      { frame = "viewer-next" },
    }, "110x24")
  end)

  it(
    "I gives the keyboard to the index: j moves there, ⏎ opens a group then an entry, the page has the keys again",
    function()
      check("keys", {
        { wait = "idle" },
        { key = "I" },
        { key = "j" },
        { key = "j" },
        { frame = "viewer-index" },
        { key = "return" },
        { key = "j" },
        { frame = "viewer-index-open" },
        { key = "return" },
        { wait = "idle" },
        { frame = "viewer-index-page" },
        { key = "j" },
        { frame = "viewer-index-scrolled" },
      }, "110x24")
    end
  )

  it("at 80 columns the legend still offers the index", function()
    check("ui.notice", { { wait = "idle" }, { frame = "viewer-80" } }, "80x20")
    local frame = vim.fn.readfile(frames.golden .. "/viewer-80.txt")
    ok(frame[#frame]:find("I index", 1, true), frame[#frame])
  end)

  it("a narrow window shows one pane; I swaps to the index and ⏎ returns to the page", function()
    check("levels", {
      { wait = "idle" },
      { frame = "viewer-narrow" },
      { key = "I" },
      { frame = "viewer-narrow-index" },
      { key = "return" },
      { wait = "idle" },
      { frame = "viewer-narrow-opened" },
    }, "70x20")
  end)

  it("a link to a page that is not there leaves the page and says so", function()
    check("levels", {
      { wait = "idle" },
      { key = "tab" },
      { key = "return" },
      { wait = "idle" },
      { frame = "viewer-missing" },
    }, "110x24")
  end)

  it("an older core (no MdView active, no renderBlock) draws the same frames", function()
    check("levels", {
      { wait = "idle" },
      { key = "G" },
      { wait = "idle" },
      { key = "G" },
      { wait = "idle" },
      { frame = "viewer-wide" },
    }, "126x26", {})
    check("keys", {
      { wait = "idle" },
      { key = "I" },
      { key = "j" },
      { key = "j" },
      { frame = "viewer-index" },
      { key = "return" },
      { key = "j" },
      { frame = "viewer-index-open" },
      { key = "return" },
      { wait = "idle" },
      { frame = "viewer-index-page" },
      { key = "j" },
      { frame = "viewer-index-scrolled" },
    }, "110x24", {})
  end)

  it("the index has the keyboard: the page binds nothing, so j in the index never scrolls the page", function()
    check("levels", {
      { wait = "idle" },
      { key = "I" },
      { key = "G" },
      { key = "j" },
      { frame = "viewer-index-silent" },
    }, "110x24")
    check("levels", {
      { wait = "idle" },
      { key = "I" },
      { key = "G" },
      { key = "j" },
      { frame = "viewer-index-silent" },
    }, "110x24", {})
  end)

  it(
    "a DevDocs page is in the reader: a cursor, links as their text, search, x examples, back to the same place",
    function()
      local text = {}
      for i = 1, 30 do
        text[i] = ("Line %d of the text."):format(i)
      end
      local function page(path, md, extra)
        return vim.tbl_extend(
          "force",
          { slug = "web", path = path, title = "Web › " .. path, web = true, md = md },
          extra or {}
        )
      end
      local first = page(
        "one",
        "# One\n\nSee [the other page](devdocs://web/two) or **bold** and `code`.\n\n| a | b |\n|---|---|\n| [cell](devdocs://web/two) | x |\n\n"
          .. table.concat(text, "\n\n")
      )
      local a = {
        doc = {
          slug = "web",
          name = "Web",
          source = { tsv = "one\tone\tPages\ntwo\ttwo\tPages", types = { "Pages" }, open = "one" },
        },
        page = first,
        pages = {
          one = first,
          two = page("two", "# Two\n\nThe other page."),
          ["devdocs://web/two"] = page("two", "# Two\n\nThe other page."),
        },
        core = { active = true, render_block = true },
      }
      frames.check_app(viewer.ENTRY, a, {
        { wait = "idle" },
        { key = "tab" },
        { frame = "viewer-reader" },
        { key = "return" },
        { wait = "idle" },
        { frame = "viewer-reader-followed" },
        { key = "H" },
        { wait = "idle" },
        { frame = "viewer-reader-back" },
        { key = "/" },
        { key = "3" },
        { key = "0" },
        { wait = "idle" },
        { frame = "viewer-reader-search" },
      }, "110x24")
      local function golden(name)
        return table.concat(vim.fn.readfile(frames.golden .. "/" .. name .. ".txt"), "\n")
      end
      local shown = golden "viewer-reader"
      ok(shown:find("See the other page or bold and code.", 1, true), shown)
      ok(shown:find("→ devdocs://web/two", 1, true), "the status row says where the link goes")
      ok(golden("viewer-reader-followed"):find("The other page.", 1, true))
      ok(golden("viewer-reader-back"):find("→ devdocs://web/two", 1, true), "back on the link it left from")
      ok(golden("viewer-reader-search"):find("Line 30 of", 1, true))
    end
  )
end)
