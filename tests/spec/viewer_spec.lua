local config = require "devdocs.config"
local paths = require "devdocs.paths"
local store = require "devdocs.store"
local viewer = require "devdocs.ui.viewer"

describe("viewer (pure parts)", function()
  local root = tmpdir()
  config.resolve { data_dir = root }
  store.invalidate()
  local slug = "lua~5.4"
  store.write_json(paths.meta_file(slug), { slug = slug, name = "Lua", doc_version = "5.4" }, "meta")
  store.write_file(
    paths.entries_file(slug),
    store.encode_entries { { name = "assert()", path = "index#pdf-assert", type = "Standard Libraries" } }
  )
  store.write_json(paths.anchors_file(slug), { pages = { index = { ["pdf-assert"] = 5 } } }, "anchors")
  store.write_file(paths.page_file(slug, "index"), table.concat({
    "# Lua manual",
    "",
    "Intro",
    "",
    "### assert (v [, message])",
    "",
    "Raises an error if v is false.",
    "",
    "```lua",
    "assert(io.open(f))",
    "```",
    "",
    "### error (message)",
    "",
    "Raises an error.",
  }, "\n") .. "\n")
  store.invalidate()
  local entry = { name = "assert()", path = "index#pdf-assert", type = "Standard Libraries" }

  it("renders a section with a breadcrumb title", function()
    local lines, title = viewer.render { slug = slug, path = entry.path, entry = entry, mode = "section" }
    -- paginated: assert has 4 body lines, so the next section joins it
    eq("Lua 5.4 › Standard Libraries › assert() (2/2)", title)
    eq("### assert (v [, message])", lines[1])
    eq("Raises an error.", lines[#lines])
  end)

  it("renders the whole page", function()
    local lines, title = viewer.render { slug = slug, path = "index", entry = nil, mode = "page" }
    eq("Lua 5.4", title)
    eq("# Lua manual", lines[1])
    eq(15, #lines)
  end)

  it("renders only the examples, with captions", function()
    local lines, title = viewer.render { slug = slug, path = entry.path, entry = entry, mode = "examples" }
    eq("Lua 5.4 › Standard Libraries › assert() › examples", title)
    eq({ "**Raises an error if v is false.**", "```lua", "assert(io.open(f))", "```" }, lines)
  end)

  it("says when a section has no examples", function()
    local e = { name = "error()", path = "index#pdf-error", type = "x" }
    store.write_json(
      paths.anchors_file(slug),
      { pages = { index = { ["pdf-assert"] = 5, ["pdf-error"] = 13 } } },
      "anchors"
    )
    store.invalidate(slug)
    local lines, title = viewer.render { slug = slug, path = e.path, entry = e, mode = "examples" }
    -- the section has none, so the whole page's examples are shown instead
    ok(title:find("whole page", 1, true), title)
    eq("```lua", lines[2])
    store.write_file(paths.page_file(slug, "plain"), "# plain\n\nno code here\n")
    local none, t2 = viewer.render { slug = slug, path = "plain", entry = nil, mode = "examples" }
    ok(none[2]:find("No examples", 1, true), none[2])
    ok(t2:find("examples", 1, true))
  end)

  it("reports a missing page instead of crashing", function()
    local lines, _, err = viewer.render { slug = slug, path = "nope", entry = nil, mode = "page" }
    ok(err ~= nil)
    ok(lines[2]:find("not on disk", 1, true))
  end)

  it("shows link text only and remembers the targets", function()
    local display, links = viewer.display {
      "see [`open()`](devdocs://python/library/functions#open) and [x](https://a.b/c).",
      "plain https://x.y/z, more",
      "![img](i.png) none",
      "```",
      "[not](a-link)",
      "```",
      "after [y](z)",
    }
    eq(
      { "see `open()` and x.", "plain https://x.y/z, more", "img none", "```", "[not](a-link)", "```", "after y" },
      display
    )
    eq(
      { { s = 5, e = 12, url = "devdocs://python/library/functions#open" }, { s = 18, e = 18, url = "https://a.b/c" } },
      links[1]
    )
    eq({ { s = 7, e = 19, url = "https://x.y/z" } }, links[2])
    eq(nil, links[3])
    eq(nil, links[5])
    eq({ { s = 7, e = 7, url = "z" } }, links[7])
  end)

  it("finds the link under the cursor, else the first on the line", function()
    local _, links = viewer.display { "see [`open()`](devdocs://x/y) and [x](https://a.b/c)." }
    eq("devdocs://x/y", viewer.link_at(links[1], 6))
    eq("https://a.b/c", viewer.link_at(links[1], 17))
    eq("devdocs://x/y", viewer.link_at(links[1], 0))
    eq(nil, viewer.link_at(nil, 3))
  end)

  it("parses devdocs urls and rejects bad slugs", function()
    eq({ "css", "properties/grid#syntax" }, { viewer.parse_devdocs_url "devdocs://css/properties/grid#syntax" })
    eq(nil, (viewer.parse_devdocs_url "devdocs://../x/y"))
    eq(nil, (viewer.parse_devdocs_url "https://devdocs.io/css"))
  end)

  it("names in the footer the view p switches to", function()
    local function action_of(footer, key)
      for _, h in ipairs(footer) do
        if h[1] == key then
          return h[2]
        end
      end
    end
    eq("pages", action_of(viewer.footer "section", "p"))
    eq("paginated", action_of(viewer.footer "page", "p"))
    eq("pages", action_of(viewer.footer "examples", "p"))
    eq("pages", action_of(viewer.FOOTER, "p"))
    eq(#viewer.FOOTER, #viewer.footer "page")
    for i, h in ipairs(viewer.FOOTER) do
      if h[1] ~= "p" then
        eq(h, viewer.footer("page")[i])
      end
    end
  end)
end)

describe("viewer p (whole page at the current section)", function()
  local root = tmpdir()
  -- a short float, so the page is taller than the window and scrolling shows
  config.resolve { data_dir = root, view = { height = 6 } }
  store.invalidate()
  local slug = "lua~5.4"
  store.write_json(paths.meta_file(slug), { slug = slug, name = "Lua", doc_version = "5.4" }, "meta")
  store.write_file(paths.entries_file(slug), store.encode_entries {})
  local page = { "# Lua manual", "" }
  for i = 3, 19 do
    page[i] = ("intro %d"):format(i)
  end
  vim.list_extend(page, {
    "### assert (v [, message])", -- 20
    "",
    "Raises an error if v is false.",
    "",
    "```lua",
    "assert(io.open(f))",
    "```",
    "",
    "### error (message)", -- 28
    "",
  })
  for i = 30, 50 do
    page[i] = ("outro %d"):format(i)
  end
  store.write_file(paths.page_file(slug, "index"), table.concat(page, "\n") .. "\n")
  store.write_json(
    paths.anchors_file(slug),
    { pages = { index = { ["pdf-assert"] = 20, ["pdf-error"] = 28 } } },
    "anchors"
  )
  store.invalidate()
  local entry = { name = "assert()", path = "index#pdf-assert", type = "Standard Libraries" }

  local function topline()
    return vim.fn.getwininfo(vim.api.nvim_get_current_win())[1].topline
  end
  local function title()
    local t = vim.api.nvim_win_get_config(0).title
    return type(t) == "table" and t[1][1] or t
  end

  it("knows the page line a view's section starts at", function()
    eq(20, viewer.page_line { slug = slug, path = entry.path, entry = entry, mode = "section" })
    eq(28, viewer.page_line { slug = slug, path = "index#pdf-error", entry = nil, mode = "examples" })
    eq(1, viewer.page_line { slug = slug, path = "index", entry = nil, mode = "section" })
    eq(1, viewer.page_line { slug = slug, path = "index#nope", entry = nil, mode = "section" })
    eq(1, viewer.page_line { slug = slug, path = "missing#x", entry = nil, mode = "section" })
  end)

  it("opens the whole page with the section heading at the top", function()
    viewer.open { slug = slug, path = entry.path, entry = entry, mode = "section" }
    eq("### assert (v [, message])", vim.api.nvim_get_current_line())
    viewer.set_mode "page"
    eq("page", viewer.current_view().mode)
    eq(50, vim.api.nvim_buf_line_count(0))
    eq(20, vim.api.nvim_win_get_cursor(0)[1])
    eq("### assert (v [, message])", vim.api.nvim_get_current_line())
    eq(20, topline())
    ok(title():find("assert()", 1, true), title())
    -- the footer is text, or { text, hl } chunks when keys are highlighted
    local footer = vim.api.nvim_win_get_config(0).footer
    local text = type(footer) == "table" and table.concat(vim.tbl_map(function(c)
      return c[1]
    end, footer)) or footer
    ok(text:find("⏎ follow", 1, true), vim.inspect(footer))
  end)

  it("goes back to the section view from the page", function()
    viewer.back()
    eq("section", viewer.current_view().mode)
    eq("### assert (v [, message])", vim.api.nvim_buf_get_lines(0, 0, 1, false)[1])
    eq(1, vim.api.nvim_win_get_cursor(0)[1])
    viewer.close()
  end)

  it("opens the page at the section from the examples view too", function()
    viewer.open { slug = slug, path = entry.path, entry = entry, mode = "examples" }
    viewer.set_mode "page"
    eq(20, vim.api.nvim_win_get_cursor(0)[1])
    eq(20, topline())
    -- examples of the section again: the page line no longer applies
    viewer.set_mode "examples"
    eq(1, vim.api.nvim_win_get_cursor(0)[1])
    eq(nil, viewer.current_view().line)
    viewer.close()
  end)

  it("p puts the heading at the top after <BS> restored a scroll position (e -> p, ? -> p)", function()
    viewer.open { slug = slug, path = entry.path, entry = entry, mode = "section" }
    viewer.set_mode "page"
    viewer.back() -- the section view comes back with the topline it was left at
    viewer.set_mode "examples"
    viewer.set_mode "page"
    eq(20, vim.api.nvim_win_get_cursor(0)[1])
    eq(20, topline())
    viewer.back()
    viewer.help()
    viewer.set_mode "page"
    eq(20, vim.api.nvim_win_get_cursor(0)[1])
    eq(20, topline())
    viewer.close()
  end)

  it("opens the page at the section from the help screen", function()
    viewer.open { slug = slug, path = entry.path, entry = entry, mode = "section" }
    viewer.help()
    viewer.set_mode "page"
    eq(20, vim.api.nvim_win_get_cursor(0)[1])
    eq(20, topline())
    viewer.back() -- help already put the section on the history
    eq("section", viewer.current_view().mode)
    viewer.close()
  end)

  it("pins the heading to the top whatever the user's 'scrolloff'", function()
    local saved = vim.go.scrolloff
    local before_win = vim.api.nvim_get_current_win()
    local ok_run, err = pcall(function()
      for _, so in ipairs { 8, 999 } do
        vim.go.scrolloff = so
        viewer.open { slug = slug, path = entry.path, entry = entry, mode = "section" }
        viewer.set_mode "page"
        eq(20, vim.api.nvim_win_get_cursor(0)[1])
        eq(20, topline(), "scrolloff=" .. so)
        -- window-local: the user's global value and other windows are untouched
        eq(so, vim.go.scrolloff)
        eq(so, vim.api.nvim_get_option_value("scrolloff", { win = before_win }))
        viewer.close()
      end
    end)
    vim.go.scrolloff = saved
    assert(ok_run, err)
  end)

  it("puts e on the history like p, so <BS> walks back through both", function()
    viewer.open { slug = slug, path = entry.path, entry = entry, mode = "section" }
    viewer.set_mode "examples"
    eq("examples", viewer.current_view().mode)
    viewer.set_mode "page"
    eq(20, vim.api.nvim_win_get_cursor(0)[1])
    viewer.back()
    eq("examples", viewer.current_view().mode)
    viewer.back()
    eq("section", viewer.current_view().mode)
    eq("### assert (v [, message])", vim.api.nvim_buf_get_lines(0, 0, 1, false)[1])
    viewer.close()
  end)

  it("does not grow the history when the mode does not change", function()
    viewer.open { slug = slug, path = entry.path, entry = entry, mode = "section" }
    viewer.set_mode "page"
    viewer.set_mode "page"
    viewer.back()
    eq("section", viewer.current_view().mode)
    local notify = vim.notify
    vim.notify = function() end
    viewer.back() -- nothing left
    vim.notify = notify
    eq("section", viewer.current_view().mode)
    viewer.close()
  end)

  it("keeps a search hit's line through e and back to p", function()
    viewer.open { slug = slug, path = "index", entry = nil, mode = "page", line = 35 }
    eq(35, vim.api.nvim_win_get_cursor(0)[1])
    viewer.set_mode "examples"
    viewer.set_mode "page"
    eq(35, vim.api.nvim_win_get_cursor(0)[1])
    viewer.close()
  end)

  it("restores the cursor and scroll position of a view on <BS>", function()
    viewer.open { slug = slug, path = entry.path, entry = entry, mode = "section" }
    viewer.set_mode "page"
    vim.api.nvim_win_set_cursor(0, { 41, 0 })
    local top = topline()
    viewer.set_mode "examples"
    viewer.back()
    eq("page", viewer.current_view().mode)
    eq(41, vim.api.nvim_win_get_cursor(0)[1])
    eq(top, topline())
    viewer.close()

    viewer.open { slug = slug, path = entry.path, entry = entry, mode = "section" }
    vim.api.nvim_win_set_cursor(0, { 3, 0 })
    viewer.set_mode "page"
    viewer.back()
    eq("section", viewer.current_view().mode)
    eq(3, vim.api.nvim_win_get_cursor(0)[1])
    viewer.close()
  end)

  it("falls back to the top of the page when the anchor is unknown", function()
    viewer.open { slug = slug, path = "index#nope", entry = nil, mode = "section" }
    viewer.set_mode "page"
    eq(1, vim.api.nvim_win_get_cursor(0)[1])
    eq(1, topline())
    viewer.close()
  end)

  local function footer_text()
    local footer = vim.api.nvim_win_get_config(0).footer
    return type(footer) == "table" and table.concat(vim.tbl_map(function(c)
      return c[1]
    end, footer)) or footer
  end
  --- What the p hint says in the current view. The float's own footer drops
  --- trailing hints (all but ? and q) when the window is narrow, so read the
  --- hint list the viewer builds for the mode.
  local function p_label()
    for _, h in ipairs(viewer.footer(viewer.current_view().mode)) do
      if h[1] == "p" then
        return h[2]
      end
    end
  end
  local function cur()
    return vim.api.nvim_win_get_cursor(0)[1]
  end
  local function at(line)
    vim.api.nvim_win_set_cursor(0, { line, 0 })
  end
  local function mode()
    return viewer.current_view().mode
  end

  it("p toggles between the paginated view and the whole page, keeping the place", function()
    viewer.open { slug = slug, path = entry.path, entry = entry, mode = "section" }
    eq(31, vim.api.nvim_buf_line_count(0))
    eq("pages", p_label())
    ok(footer_text():find("? help", 1, true), footer_text())
    viewer.toggle()
    eq("page", mode())
    eq(20, cur())
    eq(20, topline())
    eq("paginated", p_label())
    viewer.toggle()
    eq("section", mode())
    eq(20, viewer.current_view().page_start)
    eq(1, cur())
    eq(1, topline())
    eq(31, vim.api.nvim_buf_line_count(0))
    eq("### assert (v [, message])", vim.api.nvim_buf_get_lines(0, 0, 1, false)[1])
    eq("pages", p_label())
    viewer.close()
  end)

  it("p from the whole page lands on the page holding the cursor, scrolled the same", function()
    viewer.open { slug = slug, path = "index", entry = nil, mode = "page", line = 35 }
    local top0 = topline()
    viewer.toggle()
    eq("section", mode())
    eq(20, viewer.current_view().page_start)
    eq(16, cur())
    eq(math.max(1, top0 - 19), topline())
    viewer.close()

    viewer.open { slug = slug, path = "index", entry = nil, mode = "page" }
    at(5)
    viewer.toggle()
    eq(1, viewer.current_view().page_start)
    eq(5, cur())
    ok(title():find("(1/2)", 1, true), title())
    viewer.close()
  end)

  it("p goes on the history: <BS> walks back through the toggles", function()
    viewer.open { slug = slug, path = entry.path, entry = entry, mode = "section" }
    viewer.toggle()
    viewer.toggle()
    viewer.back()
    eq("page", mode())
    eq(20, cur())
    viewer.back()
    eq("section", mode())
    eq(1, cur())
    viewer.close()
  end)

  it("p over the help screen toggles the view underneath", function()
    viewer.open { slug = slug, path = "index", entry = nil, mode = "page", line = 35 }
    viewer.help()
    eq("help", mode())
    viewer.toggle()
    eq("section", mode())
    eq(20, viewer.current_view().page_start)
    eq(16, cur())
    viewer.close()
  end)

  it("maps p buffer-locally in the viewer", function()
    viewer.open { slug = slug, path = entry.path, entry = entry, mode = "section" }
    eq(1, vim.fn.maparg("p", "n", false, true).buffer)
    viewer.close()
  end)
end)

describe("viewer heading navigation (n N c C)", function()
  local root = tmpdir()
  config.resolve { data_dir = root, view = { height = 6 } }
  store.invalidate()
  local slug = "lua~5.4"
  store.write_json(paths.meta_file(slug), { slug = slug, name = "Lua", doc_version = "5.4" }, "meta")
  store.write_file(paths.entries_file(slug), store.encode_entries {})
  local page = { "# Manual", "" }
  for i = 3, 8 do
    page[i] = ("intro %d"):format(i)
  end
  page[9] = "# 1 – Introduction"
  for i = 10, 14 do
    page[i] = ("one %d"):format(i)
  end
  vim.list_extend(page, {
    "# 2 – Basic Concepts", -- 15
    "",
    "## 2.1 – Values", -- 17
    "values 18",
    "```lua", -- 19
    "# not a heading",
    "```",
    "### 2.1.1 – Details", -- 22
    "details 23",
    "```sh",
    "echo hi",
    "```",
    "## 2.2 – Environments", -- 27
  })
  for i = 28, 31 do
    page[i] = ("env %d"):format(i)
  end
  vim.list_extend(page, { "# 3 – The Language", "lang 33", "lang 34", "**load (chunk)**" }) -- 32..35
  for i = 36, 40 do
    page[i] = ("lang %d"):format(i)
  end
  store.write_file(paths.page_file(slug, "index"), table.concat(page, "\n") .. "\n")
  store.write_json(
    paths.anchors_file(slug),
    { pages = { index = { ["2"] = 15, ["2.1"] = 17, ["pdf-load"] = 35 } } },
    "anchors"
  )
  store.invalidate()

  local function open(path, mode, extra)
    viewer.open(vim.tbl_extend("force", { slug = slug, path = path, mode = mode }, extra or {}))
  end
  local function press(keys)
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "mx", false)
  end
  local function cur()
    return vim.api.nvim_win_get_cursor(0)[1]
  end
  local function at(line)
    vim.api.nvim_win_set_cursor(0, { line, 0 })
  end
  local function topline()
    return vim.fn.getwininfo(vim.api.nvim_get_current_win())[1].topline
  end
  --- What the p hint says in the current view (the float's own footer drops
  --- trailing hints on a narrow window).
  local function p_label()
    for _, h in ipairs(viewer.footer(viewer.current_view().mode)) do
      if h[1] == "p" then
        return h[2]
      end
    end
  end
  local function mode()
    return viewer.current_view().mode
  end
  local function capture(fn)
    local saved, msgs = vim.notify, {}
    vim.notify = function(m)
      msgs[#msgs + 1] = m
    end
    local ok_run, err = pcall(fn)
    vim.notify = saved
    assert(ok_run, err)
    return msgs
  end
  local function footer_text(footer)
    local parts = {}
    for _, h in ipairs(footer) do
      parts[#parts + 1] = h[1] .. " " .. h[2]
    end
    return table.concat(parts, "  ")
  end

  it("maps n N c C buffer-locally in the viewer", function()
    open("index", "page")
    for _, lhs in ipairs { "n", "N", "c", "C" } do
      eq(1, vim.fn.maparg(lhs, "n", false, true).buffer, lhs)
    end
    viewer.close()
  end)

  it("n / N move between headings of a page, skipping fenced # lines", function()
    open("index", "page")
    at(1)
    press "n"
    eq(9, cur())
    eq(9, topline())
    press "n"
    eq(15, cur())
    press "n"
    eq(17, cur())
    press "n"
    eq(22, cur())
    eq(22, topline())
    press "N"
    eq(17, cur())
    at(24)
    press "N"
    eq(22, cur())
    at(1)
    press "3n"
    eq(17, cur())
    eq(17, topline())
    viewer.close()
  end)

  it("c / C move between chapters", function()
    open("index", "page")
    at(17)
    press "c"
    eq(32, cur())
    eq(32, topline())
    press "C"
    eq(15, cur())
    at(18)
    press "C"
    eq(15, cur())
    at(18)
    press "2C"
    eq(9, cur())
    viewer.close()
  end)

  it("stays put and says so at the ends", function()
    open("index", "page")
    local function try(line, keys, msg)
      at(line)
      local msgs = capture(function()
        press(keys)
      end)
      eq(line, cur())
      eq({ "devdocs: " .. msg }, msgs)
    end
    try(32, "n", "no next section")
    try(1, "N", "no previous section")
    try(33, "c", "no next chapter")
    try(1, "C", "no previous chapter")
    viewer.close()
  end)

  it("puts the jump on the jumplist", function()
    open("index", "page")
    at(1)
    press "n"
    eq(9, cur())
    vim.cmd "normal! ''"
    eq(1, cur())
    viewer.close()
  end)

  it("page moves do not touch the history", function()
    open("index", "page")
    press "n"
    press "n"
    local msgs = capture(function()
      viewer.back()
    end)
    eq({ "devdocs: no previous page" }, msgs)
    eq("page", mode())
    viewer.close()
  end)

  local function title()
    local t = vim.api.nvim_win_get_config(0).title
    return type(t) == "table" and t[1][1] or t
  end
  local function first_line()
    return vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]
  end
  local function shown(first, last_line_count)
    eq("section", mode())
    eq(first, viewer.current_view().page_start)
    eq(last_line_count, vim.api.nvim_buf_line_count(0))
  end

  it("paginated view: n moves inside the page, then turns it, without touching the history", function()
    open("index#2.1", "section", { entry = { name = "2.1", path = "index#2.1", type = "Manual" } })
    eq("## 2.1 – Values", first_line())
    eq(10, vim.api.nvim_buf_line_count(0))
    ok(title():find("(4/6)", 1, true), title())
    press "n"
    eq("section", mode())
    eq(6, cur())
    press "n"
    shown(27, 8)
    eq("## 2.2 – Environments", first_line())
    eq(1, cur())
    eq(1, topline())
    ok(title():find("(5/6)", 1, true), title())
    eq("index#2.1", viewer.current_view().path)
    press "n"
    shown(27, 8)
    eq(6, cur())
    press "n"
    shown(35, 6)
    eq("**load (chunk)**", first_line())
    eq(1, cur())
    ok(title():find("(6/6)", 1, true), title())
    local msgs = capture(function()
      press "n"
    end)
    eq({ "devdocs: no next section" }, msgs)
    press "N"
    shown(27, 8)
    eq(6, cur())
    press "N"
    shown(27, 8)
    eq(1, cur())
    press "N"
    shown(17, 10)
    eq(6, cur())
    msgs = capture(function()
      viewer.back()
    end)
    eq({ "devdocs: no previous page" }, msgs)
    viewer.close()
  end)

  it("paginated view: c / C jump between chapters, turning pages", function()
    local entry = { name = "2.1", path = "index#2.1", type = "Manual" }
    open("index#2.1", "section", { entry = entry })
    press "c"
    shown(27, 8)
    eq(6, cur())
    viewer.close()

    open("index#2.1", "section", { entry = entry })
    press "C"
    shown(15, 1) -- the blank line 16 is trimmed
    eq(1, cur())
    press "C"
    shown(9, 6)
    eq(1, cur())
    press "C"
    shown(1, 8)
    eq(1, cur())
    local msgs = capture(function()
      press "C"
    end)
    eq({ "devdocs: no previous chapter" }, msgs)
    viewer.close()
  end)

  it("paginated view: a count counts stops across pages", function()
    open("index#2.1", "section", { entry = { name = "2.1", path = "index#2.1", type = "Manual" } })
    press "3n"
    shown(27, 8)
    eq(6, cur())
    viewer.close()
  end)

  it("paginated view: an anchored definition term is a page start", function()
    open("index#pdf-load", "section")
    eq("**load (chunk)**", first_line())
    local msgs = capture(function()
      press "n"
    end)
    eq({ "devdocs: no next section" }, msgs)
    eq("section", mode())
    press "N"
    shown(32, 3)
    eq("# 3 – The Language", first_line())
    eq(1, cur())
    press "n"
    shown(35, 6)
    eq(1, cur())
    viewer.close()
  end)

  it("whole page: an unanchored term is no stop", function()
    open("index", "page")
    at(32)
    local msgs = capture(function()
      press "n"
    end)
    eq({ "devdocs: no next section" }, msgs)
    eq(32, cur())
    viewer.close()
  end)

  it("e after p shows the examples of the page the view was turned to", function()
    open("index", "page")
    at(18)
    viewer.toggle()
    eq(15, viewer.current_view().page_start)
    viewer.set_mode "examples"
    eq({ "**values 18**", "```lua", "# not a heading", "```" }, vim.api.nvim_buf_get_lines(0, 0, -1, false))
    eq("pages", p_label())
    viewer.close()
  end)

  it("e twice returns to the view e came from", function()
    open("index", "page")
    at(18)
    press "e"
    eq("examples", mode())
    press "e"
    eq("page", mode())
    eq(18, cur())
    viewer.close()
    open("index#2.1", "section")
    press "e"
    press "e"
    eq("section", mode())
    viewer.close()
  end)

  it("opens an entry without a fragment, or an unknown one, as the whole page", function()
    open("index#nope", "section")
    eq("page", mode())
    eq(40, vim.api.nvim_buf_line_count(0))
    viewer.close()
    open("index", "section")
    eq("page", mode())
    eq("paginated", p_label())
    viewer.close()
  end)

  it("examples view steps between examples", function()
    open("index#2.1", "examples")
    eq(
      { "**values 18**", "```lua", "# not a heading", "```", "", "**details 23**", "```sh", "echo hi", "```" },
      vim.api.nvim_buf_get_lines(0, 0, -1, false)
    )
    at(1)
    press "n"
    eq(6, cur())
    local msgs = capture(function()
      press "n"
    end)
    eq(6, cur())
    eq({ "devdocs: no next example" }, msgs)
    press "N"
    eq(1, cur())
    press "c"
    eq(6, cur())
    eq("examples", mode())
    viewer.close()
  end)

  it("does nothing on the help screen", function()
    open("index#2.1", "section")
    viewer.help()
    local before = cur()
    local msgs = capture(function()
      press "n"
      press "C"
    end)
    eq({}, msgs)
    eq("help", mode())
    eq(before, cur())
    viewer.close()
  end)

  it("lists the keys in the footer and the help", function()
    local footer = footer_text(viewer.FOOTER)
    ok(footer:find("n/N section", 1, true), footer)
    ok(footer:find("c/C chapter", 1, true), footer)
    ok(footer:find("p pages", 1, true), footer)
    local help = table.concat((viewer.help_lines(80)), "\n")
    ok(help:find("  n / N", 1, true))
    ok(help:find("  c / C", 1, true))
    ok(help:find("/ Enter", 1, true))
  end)

  it("viewer.jump with no viewer open is a no-op", function()
    viewer.close()
    viewer.jump("section", 1, 1)
  end)
end)

describe("viewer help screen (aligned tables)", function()
  local root = tmpdir()
  config.resolve { data_dir = root, view = { height = 6 } }
  store.invalidate()
  local slug = "lua~5.4"
  store.write_json(paths.meta_file(slug), { slug = slug, name = "Lua", doc_version = "5.4" }, "meta")
  store.write_file(paths.entries_file(slug), store.encode_entries {})
  store.write_file(paths.page_file(slug, "index"), "# Manual\n\ntext\n")
  store.invalidate()

  local function span_texts(lines, spans, hl)
    local out = {}
    for _, s in ipairs(spans) do
      if s.hl == hl then
        out[#out + 1] = lines[s.row]:sub(s.col_start + 1, s.col_end)
      end
    end
    return out
  end
  local function dw(str)
    return vim.fn.strdisplaywidth(str)
  end
  --- display column where the action text starts, from the header row
  local function action_col(lines)
    for _, l in ipairs(lines) do
      local at = l:find("Action", 1, true)
      if at and vim.startswith(l, "  Key") then
        return dw(l:sub(1, at - 1))
      end
    end
  end

  it("is a titled Key / Action table", function()
    local lines, spans = viewer.help_lines(80)
    eq("DevDocs viewer keys", lines[1])
    local header
    for i, l in ipairs(lines) do
      if vim.startswith(l, "  Key") then
        header = i
      end
    end
    ok(header, "no header row")
    local got = {}
    for _, s in ipairs(spans) do
      if s.row == header then
        eq("DevDocsHelpHeader", s.hl)
        got[#got + 1] = lines[header]:sub(s.col_start + 1, s.col_end)
      end
    end
    eq({ "Key", "Action" }, got)
  end)

  it("highlights the keys and puts every action in one column", function()
    local lines, spans = viewer.help_lines(80)
    local keys = span_texts(lines, spans, "DevDocsKey")
    for _, k in ipairs { "q, Esc", "⏎ Enter, double-click", "⌫ Backspace, u", "Ctrl-f / Ctrl-b", "n / N" } do
      ok(vim.tbl_contains(keys, k), k)
    end
    local col = action_col(lines)
    ok(col, "no action column")
    for _, s in ipairs(spans) do
      if s.hl == "DevDocsKey" then
        local rest = lines[s.row]:sub(s.col_end + 1)
        local pad = #rest:match "^ *"
        eq(col, dw(lines[s.row]:sub(1, s.col_end + pad)), lines[s.row])
      end
    end
    for _, l in ipairs(lines) do
      ok(dw(l) <= 80, l)
    end
  end)

  it("names both views in the p row", function()
    local lines, spans = viewer.help_lines(80)
    local found
    for _, s in ipairs(spans) do
      if s.hl == "DevDocsKey" and lines[s.row]:sub(s.col_start + 1, s.col_end) == "p" then
        found = lines[s.row]
      end
    end
    ok(found, "no p row")
    ok(found:find("paginated", 1, true), found)
    ok(found:find("pages", 1, true), found)
  end)

  it("wraps long actions under the action column on a narrow float", function()
    local lines, spans = viewer.help_lines(60)
    local col = action_col(lines)
    local has_span = {}
    for _, s in ipairs(spans) do
      has_span[s.row] = true
    end
    local continuations = 0
    for i, l in ipairs(lines) do
      ok(dw(l) <= 60, l)
      if l ~= "" and not has_span[i] then
        continuations = continuations + 1
        eq(string.rep(" ", col), l:sub(1, col), l)
        ok(l:sub(col + 1, col + 1):match "%S", l)
      end
    end
    ok(continuations > 0, "nothing wrapped")
  end)

  it("shows the table in the float, headers bold", function()
    viewer.open { slug = slug, path = "index", mode = "page" }
    viewer.help()
    local width = vim.api.nvim_win_get_width(0)
    local expected = viewer.help_lines(width)
    eq(expected, vim.api.nvim_buf_get_lines(0, 0, -1, false))
    local seen = false
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true })) do
      if m[4].hl_group == "DevDocsHelpHeader" then
        seen = true
      end
    end
    ok(seen, "no DevDocsHelpHeader extmark")
    viewer.close()
  end)
end)

describe("viewer index (glossary view)", function()
  local root = tmpdir()
  config.resolve { data_dir = root }
  store.invalidate()

  local page = { "# Lua manual", "" }
  for i = 3, 12 do
    page[i] = ("intro %d"):format(i)
  end
  vim.list_extend(page, {
    "### assert (v [, message])", -- 13
    "",
    "Raises an error if v is false.",
    "",
    "### error (message)", -- 17
    "",
    "Raises an error.",
    "",
    "### table.insert (list, value)", -- 21
    "",
    "Inserts a value.",
  })
  for i = 24, 60 do
    page[i] = ("outro %d"):format(i)
  end
  local ENTRIES = {
    { name = "Introduction", path = "index", type = "Manual" },
    { name = "Basic Concepts", path = "index#2", type = "Manual" },
    { name = "assert()", path = "index#pdf-assert", type = "Standard Libraries" },
    { name = "error()", path = "index#pdf-error", type = "Standard Libraries" },
    { name = "table.insert()", path = "index#pdf-table.insert", type = "Standard Libraries" },
  }
  local function mkdoc(slug, name, version, types, entries)
    store.write_json(
      paths.meta_file(slug),
      { slug = slug, name = name, doc_version = version, types = types, entry_count = #entries },
      "meta"
    )
    store.write_file(paths.entries_file(slug), store.encode_entries(entries))
    store.write_file(paths.page_file(slug, "index"), table.concat(page, "\n") .. "\n")
    store.write_json(
      paths.anchors_file(slug),
      { pages = { index = { ["2"] = 5, ["pdf-assert"] = 13, ["pdf-error"] = 17, ["pdf-table.insert"] = 21 } } },
      "anchors"
    )
    store.invalidate()
    return slug
  end
  -- a fresh slug per test: the index remembers its state per doc
  local n = 0
  local function lua_doc()
    n = n + 1
    return mkdoc(
      "lua~7." .. n,
      "Lua",
      "7." .. n,
      { { slug = "manual", name = "Manual", count = 2 }, { slug = "stdlib", name = "Standard Libraries", count = 3 } },
      ENTRIES
    )
  end
  local function entry_of(slug, name)
    for _, e in ipairs(store.entries(slug)) do
      if e.name == name then
        return e
      end
    end
  end

  local function press(keys)
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "mx", false)
  end
  -- the index draws a two-cell selector gutter ("> " on the cursor row): the specs read the rows
  local function lines()
    local out = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    local v = viewer.current_view()
    if v and v.mode == "index" then
      for i, line in ipairs(out) do
        out[i] = line:sub(3)
      end
    end
    return out
  end
  local function cur()
    return vim.api.nvim_win_get_cursor(0)[1]
  end
  local function at(line)
    vim.api.nvim_win_set_cursor(0, { line, 0 })
  end
  local function mode()
    return viewer.current_view().mode
  end
  local function title()
    local t = vim.api.nvim_win_get_config(0).title
    return type(t) == "table" and t[1][1] or t
  end
  local function footer_text()
    local f = vim.api.nvim_win_get_config(0).footer
    return type(f) == "table" and table.concat(vim.tbl_map(function(c)
      return c[1]
    end, f)) or f
  end
  local function row_with(text)
    for i, l in ipairs(lines()) do
      if l:find(text, 1, true) then
        return i
      end
    end
  end
  --- buffer-local normal-mode mapping of `lhs` in the current buffer
  local function mapped(lhs)
    local m = vim.fn.maparg(lhs, "n", false, true)
    return type(m) == "table" and next(m) ~= nil and m.buffer == 1
  end
  local function capture(fn)
    local saved, msgs = vim.notify, {}
    vim.notify = function(m)
      msgs[#msgs + 1] = m
    end
    local ok_run, err = pcall(fn)
    vim.notify = saved
    assert(ok_run, err)
    return msgs
  end
  local function open_section(slug, name)
    local e = entry_of(slug, name)
    viewer.open { slug = slug, path = e.path, entry = e, mode = "section" }
  end

  it("opens the doc's index: doc row, one collapsed row per type with its count", function()
    local slug = lua_doc()
    viewer.open_index(slug)
    eq("index", mode())
    eq(slug, viewer.current_view().slug)
    local l = lines()
    eq(3, #l)
    ok(l[1]:find "^▾ Lua", l[1])
    ok(l[1]:find "7%.%d+$", l[1])
    ok(l[2]:find "^  ▸ Manual", l[2])
    ok(l[2]:find "2$", l[2])
    ok(l[3]:find "^  ▸ Standard Libraries", l[3])
    ok(l[3]:find "3$", l[3])
    ok(title():find("› index", 1, true), title())
    ok(title():find("Lua 7", 1, true), title())
    local foot = footer_text()
    ok(foot:find("⏎ open", 1, true), foot)
    ok(foot:find("? help", 1, true), foot)
    viewer.close()
  end)

  it("warns instead of opening an index for a doc that is not installed", function()
    viewer.close()
    local msgs = capture(function()
      viewer.open_index "nope~1"
    end)
    ok(#msgs >= 1, "no warning")
    ok(msgs[1]:find("not installed", 1, true), msgs[1])
    eq(nil, viewer.current_view())
  end)

  it("shows the index as plain text: no conceal, no wrap, a cursorline, no treesitter", function()
    local slug = lua_doc()
    open_section(slug, "assert()")
    local win = vim.api.nvim_get_current_win()
    local buf = vim.api.nvim_get_current_buf()
    local conceal, wrap = vim.wo[win].conceallevel, vim.wo[win].wrap
    local ts = vim.treesitter.highlighter.active[buf] ~= nil
    viewer.index()
    eq("index", mode())
    eq(0, vim.wo[win].conceallevel)
    eq(false, vim.wo[win].wrap)
    eq(true, vim.wo[win].cursorline)
    eq(nil, vim.treesitter.highlighter.active[buf])
    viewer.index() -- back to the section
    eq("section", mode())
    eq(conceal, vim.wo[win].conceallevel)
    eq(wrap, vim.wo[win].wrap)
    eq(ts, vim.treesitter.highlighter.active[buf] ~= nil)
    viewer.close()
  end)

  it("expands and folds with l / h, <Tab>, zR / zM", function()
    local slug = lua_doc()
    viewer.open_index(slug)
    at(2)
    press "l"
    eq(5, #lines())
    ok(lines()[2]:find "^  ▾ Manual", lines()[2])
    eq("      Introduction", lines()[3])
    eq(2, cur())
    press "l" -- on an open type: first entry
    eq(3, cur())
    press "h" -- on an entry: fold its type, cursor on it
    eq(3, #lines())
    eq(2, cur())
    press "h" -- closed type: the doc row
    eq(1, cur())
    press "zR"
    eq(8, #lines())
    press "zM"
    eq(3, #lines())
    at(3)
    press "<Tab>"
    eq(6, #lines())
    press "<Tab>"
    eq(3, #lines())
    viewer.close()
  end)

  it("jumps between types with } and {", function()
    local slug = lua_doc()
    viewer.open_index(slug)
    press "zR"
    at(1)
    press "}"
    eq(2, cur())
    press "}"
    eq(5, cur())
    press "}"
    eq(5, cur())
    at(7)
    press "{"
    eq(5, cur())
    press "{"
    eq(2, cur())
    viewer.close()
  end)

  it("opens an entry on <CR>, and <BS> returns to the index as it was left", function()
    local slug = lua_doc()
    viewer.open_index(slug)
    at(3)
    press "<CR>" -- on a type: expand
    eq("index", mode())
    local expanded = lines()
    at(row_with "error()")
    press "<CR>"
    eq("section", mode())
    eq("error()", viewer.current_view().entry.name)
    eq(slug, viewer.current_view().slug)
    ok(vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]:find("error", 1, true))
    viewer.back()
    eq("index", mode())
    eq(expanded, lines())
    eq(row_with "error()", cur())
    viewer.close()
  end)

  it("I from a section opens the index with the entry's type expanded and the cursor on it", function()
    local slug = lua_doc()
    open_section(slug, "assert()")
    press "I"
    eq("index", mode())
    local row = row_with "assert()"
    ok(row, "assert() not listed")
    eq(row, cur())
    ok(lines()[row]:find("●", 1, true), lines()[row])
    ok(row_with "▾ Standard Libraries", "its type is not open")
    ok(row_with "▸ Manual", "the other type should stay closed")
    eq(nil, row_with "Introduction")
    viewer.close()
  end)

  it("I from the whole page reveals the entry for that page too", function()
    local slug = lua_doc()
    local e = entry_of(slug, "error()")
    viewer.open { slug = slug, path = e.path, entry = e, mode = "page" }
    viewer.index()
    eq("index", mode())
    ok(row_with "error()", "error() not listed")
    viewer.close()
  end)

  it("I again returns to the page, and I I toggles", function()
    local slug = lua_doc()
    open_section(slug, "assert()")
    press "I"
    eq("index", mode())
    press "p"
    eq("section", mode())
    eq("assert()", viewer.current_view().entry.name)
    press "I"
    eq("index", mode())
    ok(lines()[cur()]:find("●", 1, true))
    viewer.back()
    eq("section", mode())
    viewer.close()
  end)

  it("moves a > selector and a preview of the hovered entry beside the index", function()
    local slug = lua_doc()
    viewer.open_index(slug)
    press "zR"
    ok(vim.api.nvim_get_current_line():sub(1, 1) == ">", vim.api.nvim_get_current_line())
    at(row_with "error()")
    -- headless Neovim does not fire CursorMoved for an API cursor move
    vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
    ok(vim.api.nvim_get_current_line():sub(1, 1) == ">", "the selector did not follow the cursor")
    vim.wait(300, function()
      return false
    end)
    local list = vim.api.nvim_get_current_win()
    local pv
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      if w ~= list and vim.api.nvim_win_get_config(w).relative ~= "" then
        local text = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false), "\n")
        if text:find("Raises an error", 1, true) then
          pv = w
        end
      end
    end
    ok(pv, "no preview window with the hovered entry's text")
    viewer.close()
    ok(not vim.api.nvim_win_is_valid(pv), "closing the index left its preview open")
  end)

  it("closes on <C-q> and Esc, not q; p goes back to the page", function()
    local slug = lua_doc()
    viewer.open_index(slug)
    press "q"
    eq("index", mode())
    press "<C-q>"
    eq(nil, viewer.current_view())
  end)

  it("I in an index opened directly has no page to return to", function()
    local slug = lua_doc()
    viewer.open_index(slug)
    local msgs = capture(function()
      press "p"
    end)
    eq("index", mode())
    ok(msgs[1] and msgs[1]:find("no page to return to", 1, true), vim.inspect(msgs))
    viewer.close()
  end)

  it("<BS> with no history runs on_back (the manager's way back) and closes the index", function()
    local slug = lua_doc()
    local back = 0
    viewer.open_index(slug, {
      on_back = function()
        back = back + 1
      end,
    })
    local e = entry_of(slug, "table.insert()")
    viewer.open_index(slug, {
      path = e.path,
      name = e.name,
      on_back = function()
        back = back + 100 -- not a fresh float: ignored
      end,
    })
    press "<CR>"
    eq("section", mode())
    viewer.back()
    eq("index", mode())
    viewer.back()
    vim.wait(200, function()
      return back > 0
    end)
    eq(1, back)
    eq(nil, viewer.current_view())
    -- without on_back, <BS> on an empty history only says so
    viewer.open_index(slug)
    local msgs = capture(function()
      viewer.back()
    end)
    ok(msgs[1] and msgs[1]:find("no previous page", 1, true), vim.inspect(msgs))
    viewer.close()
  end)

  it("opens the index of an entry given to open_index, with the entry marked", function()
    local slug = lua_doc()
    local e = entry_of(slug, "table.insert()")
    viewer.open_index(slug, { path = e.path, name = e.name })
    local row = row_with "table.insert()"
    eq(row, cur())
    ok(lines()[row]:find("●", 1, true))
    viewer.close()
  end)

  it("the index help lists the index keys, and <BS> returns to the index", function()
    local slug = lua_doc()
    viewer.open_index(slug)
    press "zR"
    local before = lines()
    press "?"
    eq("DevDocs index keys", lines()[1])
    ok(row_with "⌫ Backspace, u", "no BS row")
    ok(row_with "filter entries by name", "no filter row")
    press "<BS>"
    eq("index", mode())
    eq(before, lines())
    viewer.close()
  end)

  it("maps the index keys in the index, and the page keys elsewhere", function()
    local slug = lua_doc()
    open_section(slug, "assert()")
    for _, k in ipairs {
      "e",
      "p",
      "n",
      "N",
      "c",
      "C",
      "I",
      "s",
      "o",
      "y",
      "?",
      "q",
      "<BS>",
      "u",
      "<CR>",
      "<Tab>",
      "<S-Tab>",
    } do
      ok(mapped(k), "section: " .. k .. " not mapped")
    end
    for _, k in ipairs { "h", "l", "zR", "zM", "}", "{", "/", "d", "G", "gg", "j", "k" } do
      ok(not mapped(k), "section: " .. k .. " should be native")
    end
    press "I"
    for _, k in ipairs {
      "<CR>",
      "<2-LeftMouse>",
      "l",
      "h",
      "<Tab>",
      "zR",
      "zM",
      "}",
      "{",
      "/",
      "p",
      "<BS>",
      "u",
      "s",
      "d",
      "o",
      "y",
      "?",
      "<C-q>",
      "<Esc>",
    } do
      ok(mapped(k), "index: " .. k .. " not mapped")
    end
    for _, k in ipairs { "e", "n", "N", "c", "C", "q", "I", "G", "gg", "j", "k" } do
      ok(not mapped(k), "index: " .. k .. " should be unmapped")
    end
    press "p"
    for _, k in ipairs { "e", "p", "n", "c", "I", "<Tab>", "<S-Tab>" } do
      ok(mapped(k), "back on the page: " .. k .. " not mapped")
    end
    for _, k in ipairs { "h", "l", "zR", "d", "G" } do
      ok(not mapped(k), "back on the page: " .. k .. " should be native")
    end
    viewer.close()
  end)

  it("does not write the viewer buffer: modifiable=false, readonly, nofile", function()
    local slug = lua_doc()
    for _, case in ipairs {
      { names = { "assert()" }, mode = "section" },
      { names = { "assert()" }, mode = "page" },
      { names = { "assert()" }, mode = "examples" },
      { mode = "index" },
      { names = { "assert()" }, mode = "page", view_mode = "split" },
      { names = { "assert()" }, mode = "page", view_mode = "vsplit" },
      { names = { "assert()" }, mode = "page", view_mode = "tab" },
    } do
      viewer.close()
      if case.mode == "index" then
        viewer.open_index(slug)
      else
        local e = entry_of(slug, case.names[1])
        viewer.open { slug = slug, path = e.path, entry = e, mode = case.mode, view_mode = case.view_mode }
      end
      local buf = vim.api.nvim_get_current_buf()
      eq(false, vim.bo[buf].modifiable, vim.inspect(case))
      eq(true, vim.bo[buf].readonly, vim.inspect(case))
      eq("nofile", vim.bo[buf].buftype, vim.inspect(case))
    end
    viewer.close()
  end)

  it("Tab and S-Tab stay in the viewer instead of jumping the jumplist", function()
    local slug = lua_doc()
    local hit = {}
    vim.keymap.set("n", "<Tab>", function()
      hit[#hit + 1] = "tab"
    end)
    vim.keymap.set("n", "<S-Tab>", function()
      hit[#hit + 1] = "s-tab"
    end)
    local ok_run, err = pcall(function()
      open_section(slug, "assert()")
      local buf = vim.api.nvim_get_current_buf()
      local win = vim.api.nvim_get_current_win()
      local before = lines()
      press "<Tab>"
      press "<S-Tab>"
      eq({}, hit)
      eq(buf, vim.api.nvim_get_current_buf())
      eq(win, vim.api.nvim_get_current_win())
      eq(before, lines())
      viewer.close()
    end)
    pcall(vim.keymap.del, "n", "<Tab>")
    pcall(vim.keymap.del, "n", "<S-Tab>")
    assert(ok_run, err)
  end)

  it("G stays native: it goes to the bottom of a page and of the index", function()
    local slug = lua_doc()
    open_section(slug, "assert()")
    viewer.set_mode "page"
    press "G"
    eq(60, cur())
    viewer.close()
    viewer.open_index(slug)
    press "zR"
    press "G"
    eq(8, cur())
    press "gg"
    eq(1, cur())
    viewer.close()
  end)

  it("filters entries live with /, keeps the filter on <CR>, and clears it on <Esc>", function()
    local slug = lua_doc()
    viewer.open_index(slug)
    press "/insert<CR>"
    eq("index", mode())
    local l = lines()
    eq(3, #l)
    ok(l[2]:find("Standard Libraries", 1, true), l[2])
    ok(l[2]:find("1/3", 1, true), l[2])
    ok(l[3]:find("table.insert()", 1, true), l[3])
    eq(3, cur())
    ok(title():find("/insert (1)", 1, true), title())
    press "/ins<Esc>" -- a new filter typed, then cancelled
    eq("index", mode())
    eq(3, #lines())
    ok(row_with "▸ Manual")
    viewer.close()
  end)

  it("edits the filter with <BS> while typing", function()
    local slug = lua_doc()
    viewer.open_index(slug)
    press "/errx<BS>or<CR>"
    local l = lines()
    eq(3, #l)
    ok(l[3]:find("error()", 1, true), l[3])
    viewer.close()
  end)

  it("keeps the filter and the cursor across opening an entry and <BS>", function()
    local slug = lua_doc()
    viewer.open_index(slug)
    press "/ass<CR>"
    local filtered = lines()
    local row = cur()
    press "<CR>"
    eq("section", mode())
    ok(vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]:find("assert", 1, true))
    viewer.back()
    eq("index", mode())
    eq(filtered, lines())
    eq(row, cur())
    viewer.close()
  end)

  it("does not touch the recent list or the on_open hook while moving around the index", function()
    local slug = lua_doc()
    local opened, recent = 0, 0
    local saved_push = store.push_recent
    store.push_recent = function(...)
      recent = recent + 1
      return saved_push(...)
    end
    config.resolve {
      data_dir = root,
      hooks = {
        on_open = function()
          opened = opened + 1
        end,
      },
    }
    local ok_run, err = pcall(function()
      viewer.open_index(slug)
      press "zR"
      press "zM"
      press "l"
      press "/e<CR>"
      press "?"
      press "<BS>"
      eq(0, recent)
      eq(0, opened)
      at(3)
      press "zR"
      at(row_with "assert()")
      press "<CR>" -- an entry is a real page open
      eq("section", mode())
      ok(recent >= 1, "opening an entry should be recorded")
      ok(opened >= 1, "opening an entry should call on_open")
    end)
    store.push_recent = saved_push
    config.resolve { data_dir = root }
    viewer.close()
    assert(ok_run, err)
  end)

  it("lists a single-type doc's entries straight under the doc row", function()
    local slug = mkdoc("deno~1", "Deno", "1", { { slug = "api", name = "API", count = 2 } }, {
      { name = "Deno.cwd()", path = "index#2", type = "API" },
      { name = "Deno.exit()", path = "index#pdf-assert", type = "API" },
    })
    viewer.open_index(slug)
    local l = lines()
    eq(3, #l)
    ok(l[1]:find "^▾ Deno", l[1])
    eq("    Deno.cwd()", l[2])
    eq("    Deno.exit()", l[3])
    for _, line in ipairs(l) do
      ok(not line:find("▸", 1, true), line)
    end
    viewer.close()
  end)

  it("says so when a doc has no entries", function()
    local slug = mkdoc("empty~1", "Empty", "1", {}, {})
    viewer.open_index(slug)
    ok(table.concat(lines(), "\n"):find("no entries in empty~1", 1, true), vim.inspect(lines()))
    viewer.close()
  end)

  it("d switches to another installed doc's index and <BS> comes back", function()
    local slug = lua_doc()
    mkdoc("deno~1", "Deno", "1", { { slug = "api", name = "API", count = 2 } }, {
      { name = "Deno.cwd()", path = "index#2", type = "API" },
      { name = "Deno.exit()", path = "index#pdf-assert", type = "API" },
    })
    local saved = vim.ui.select
    local offered
    vim.ui.select = function(items, _, on_choice)
      offered = items
      for _, item in ipairs(items) do
        if vim.inspect(item):find("deno", 1, true) then
          return on_choice(item, 1)
        end
      end
      on_choice(nil)
    end
    viewer.open_index(slug)
    local ok_run, err = pcall(function()
      press "d"
      ok(offered and #offered >= 2, vim.inspect(offered))
      eq("index", mode())
      eq("deno~1", viewer.current_view().slug)
      ok(lines()[1]:find("Deno", 1, true), lines()[1])
      viewer.back()
      eq(slug, viewer.current_view().slug)
      ok(lines()[1]:find("Lua", 1, true), lines()[1])
    end)
    vim.ui.select = saved
    viewer.close()
    assert(ok_run, err)
  end)

  it("redraws the index on VimResized without error", function()
    local slug = lua_doc()
    viewer.open_index(slug)
    press "zR"
    local before = lines()
    vim.api.nvim_exec_autocmds("VimResized", {})
    eq("index", mode())
    eq(#before, #lines())
    viewer.close()
  end)

  it("<BS> to the index of a doc uninstalled meanwhile is a message, not an error", function()
    local slug = lua_doc()
    viewer.open_index(slug)
    press "zR"
    at(row_with "assert()")
    press "<CR>"
    eq("section", mode())
    vim.fn.delete(paths.doc_dir(slug), "rf")
    store.invalidate()
    local ok_run, err
    capture(function()
      ok_run, err = pcall(viewer.back)
    end)
    ok(ok_run, tostring(err))
    viewer.close()
  end)
end)
