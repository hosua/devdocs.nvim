--- The viewer on the OpenTUI core: a `ui.app` whose body is opentui/viewer.tsx (the doc's index as a
--- Tree on the left, the page as the core's MdView on the right). Lua owns the docs; the app asks
--- through the handlers below and keeps the history, the focus and the example/output layout.
---
--- Used for the float view of a page or a section. Split and tab views stay real buffers, and a
--- core without `app_mdview`, without its binary, or `ui.backend = "legacy"` keeps the original
--- viewer (ui/viewer.lua), which calls `M.open` first and falls back when it returns false.
local config = require "devdocs.config"
local core = require "devdocs.ui.core"
local glossary = require "devdocs.ui.glossary"
local index = require "devdocs.index"
local local_source = require "devdocs.local_source"
local paths = require "devdocs.paths"
local store = require "devdocs.store"

local M = {}

--- The open window: { handle, shown = { slug, path } } (what it shows now), or nil.
local current

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h:h")
--- The app's entry file.
M.ENTRY = root .. "/opentui/viewer.tsx"

--- Core fields the app needs besides the ones every devdocs window needs (ui/core.lua).
M.FEATURES = { "app", "app_mdview" }

--- The core's `ui` when the app can open now, else nil and why.
--- @return table|nil ui, string|nil why
function M.available()
  local ui, why = core.ui()
  if not ui then
    return nil, why
  end
  for _, name in ipairs(M.FEATURES) do
    if not (ui.features or {})[name] then
      return nil, "opentui.nvim is too old (no " .. name .. ")"
    end
  end
  local ok_bin, bin = pcall(function()
    return require("opentui").bin()
  end)
  if not ok_bin or vim.fn.executable(bin) ~= 1 then
    return nil, "the opentui binary is not built"
  end
  return ui
end

local function notify(msg, level)
  vim.notify("devdocs: " .. msg, level or vim.log.levels.INFO)
end

-- ---------------------------------------------------------------- data for the app (pure given the docs)

--- The doc's index for the Tree: type groups holding entry leaves `e<i>` (a doc with at most one
--- type lists the entries directly). Only the group that holds `path` starts open.
--- @param slug string
--- @param path string|nil the page on screen
--- @return { slug: string, name: string, tree: table[], entries: { path: string, name: string }[] }
function M.doc(slug, path)
  local meta = store.meta_full(slug) or {}
  -- The entries are scanned once into per-type arrays of names and paths (no table per entry, nothing
  -- cached): the glossary's order (meta.types, then first seen, "Other" last) without its entry tables.
  local by_name, groups = {}, {}
  local function group(name)
    local g = by_name[name]
    if not g then
      g = { name = name, names = {}, paths = {} }
      by_name[name] = g
      groups[#groups + 1] = g
    end
    return g
  end
  for _, t in ipairs(meta.types or {}) do
    if t.name and t.name ~= "" and t.name ~= glossary.OTHER then
      group(t.name)
    end
  end
  -- the group that starts open holds `path`: the first entry with that path, else the first entry of
  -- the same page (index.entry_for_path)
  local page = path and paths.split_fragment(path)
  local page_hash = page and (page .. "#")
  local exact, same_page
  store.scan_entries(slug, function(name, p, typ)
    local g = group(typ ~= "" and typ or glossary.OTHER)
    local n = #g.names + 1
    g.names[n], g.paths[n] = name, p
    if path and not exact then
      if p == path then
        exact = g
      elseif not same_page and (p == page or p:find(page_hash, 1, true) == 1) then
        same_page = g
      end
    end
  end)
  local at = exact or same_page
  local out, other = {}, nil
  for _, g in ipairs(groups) do
    if g.name == glossary.OTHER then
      other = g
    else
      out[#out + 1] = g
    end
  end
  out[#out + 1] = other
  local flat, wire, i = {}, {}, 0
  local function leaves_of(g)
    local leaves = {}
    for k = 1, #g.names do
      i = i + 1
      flat[i] = { path = g.paths[k], name = g.names[k] }
      leaves[k] = { id = "e" .. (i - 1), label = g.names[k] }
    end
    return leaves
  end
  for k, g in ipairs(out) do
    if #g.names > 0 then
      local leaves = leaves_of(g)
      if #out <= 1 then
        vim.list_extend(wire, leaves)
      else
        wire[#wire + 1] =
          { id = "g" .. k, label = g.name, hint = tostring(#g.names), children = leaves, expanded = (g == at) or nil }
      end
    end
  end
  return { slug = slug, name = meta.name or slug, tree = wire, entries = flat }
end

--- The `<!-- type: function -->` line under a page's title is for the index, not the reader.
--- @param lines string[]
--- @return string[]
function M.strip_marker(lines)
  local out = {}
  for _, l in ipairs(lines) do
    if not l:match "^<!%-%-%s*type:%s*[%w_%-]+%s*%-%->%s*$" then
      out[#out + 1] = l
    end
  end
  return out
end

--- The lines of a page cut at the last whole line that keeps them under `max_bytes`, with a note
--- saying so; a fenced block that the cut falls in is closed first. Pure.
--- @param lines string[]
--- @param max_bytes integer 0 or less: no limit
--- @return string[] lines, { shown: integer, total: integer }|nil cut
function M.limit(lines, max_bytes)
  if max_bytes <= 0 then
    return lines
  end
  local total = 0
  for _, l in ipairs(lines) do
    total = total + #l + 1
  end
  if total <= max_bytes then
    return lines
  end
  local out, bytes, fence = {}, 0, nil
  for _, l in ipairs(lines) do
    if bytes + #l + 1 > max_bytes then
      break
    end
    bytes = bytes + #l + 1
    out[#out + 1] = l
    local f = l:gsub("^%s+", ""):match "^(````?)"
    if fence then
      if f and l:gsub("^%s+", ""):match("^" .. fence .. "%s*$") then
        fence = nil
      end
    elseif f then
      fence = f
    end
  end
  if fence then
    out[#out + 1] = fence
  end
  local function size(n)
    return n >= 1048576 and ("%.1f MB"):format(n / 1048576) or ("%d KB"):format(math.floor(n / 1024))
  end
  vim.list_extend(out, {
    "",
    ("> The page goes on: %s of %s are shown. `e` opens all of it in a buffer."):format(size(bytes), size(total)),
  })
  return out, { shown = bytes, total = total }
end

--- A page as the app shows it: the whole page for a local doc (its pages are short and carry their
--- examples), the entry's slice for a DevDocs page (the whole page without a fragment).
--- @param slug string
--- @param path string page path, fragment allowed
--- @return table|nil page, string|nil err
function M.page(slug, path)
  if not store.is_installed(slug) then
    return nil, ("%s is not installed (:DevDocs install %s)"):format(slug, slug)
  end
  local lines, err
  local is_local = store.is_local(slug)
  if is_local then
    lines, err = index.page(slug, (paths.split_fragment(path)))
  else
    local _
    lines, _, err = index.section(slug, path)
  end
  if not lines then
    return nil, err
  end
  local entry = index.entry_for_path(slug, path)
  if is_local then
    lines = M.strip_marker(lines)
  end
  local name = entry and entry.name or index.title(lines)
  local cut
  lines, cut = M.limit(lines, config.get().view.max_page_kb * 1024)
  return {
    slug = slug,
    path = path,
    title = index.breadcrumb(slug, entry),
    md = table.concat(lines, "\n"),
    web = not is_local or nil,
    name = name,
    cut = cut,
  }
end

--- The reply of the `page` and `link` handlers: the page, plus the doc's index when it is another
--- doc's than the one the window shows. Also records the visit like the original viewer does.
--- @param shown string slug of the doc the window's index shows
--- @param slug string
--- @param path string
--- @return table reply
function M.reply(shown, slug, path)
  local page, err = M.page(slug, path)
  if not page then
    return { error = err }
  end
  if slug ~= shown then
    page.doc = M.doc(slug, path)
  end
  store.push_recent(slug, path, page.name)
  local hook = config.get().hooks.on_open
  if type(hook) == "function" then
    pcall(hook, slug, path)
  end
  return { page = page }
end

--- What the app is told about the core, so it uses the core's own features where they exist: MdView
--- `active` (a page that has not the keyboard binds no key) and `renderBlock` (an example and its
--- output side by side, with the example's syntax colours). Without them the app falls back to its
--- older ways (a table of silenced keys, one plain text block).
--- @param features table|nil `ui.features` of the core
--- @return { active: boolean, render_block: boolean }
function M.core_flags(features)
  features = features or {}
  return { active = features.mdview_active == true, render_block = features.mdview_render_block == true }
end

--- What the window is given at mount.
--- @param view { slug: string, path: string }
--- @return table|nil args, string|nil err
function M.args(view)
  local page, err = M.page(view.slug, view.path)
  if not page then
    return nil, err
  end
  local ui = core.ui()
  return { doc = M.doc(view.slug, view.path), page = page, core = M.core_flags(ui and ui.features) }
end

-- ---------------------------------------------------------------- handlers

--- The fenced code blocks of markdown lines, for y. `index.code_blocks` knows fences with a bare
--- language only; the API docs write "```lua value" and "```tsx frame size=40x7", so the info string
--- is cut to its first word first, and the `output` blocks (what the example prints) are left out.
--- @param lines string[]
--- @return DevDocsCodeBlock[]
function M.code_blocks(lines)
  local plain, fence = {}, nil
  for i, l in ipairs(lines) do
    local f, info = l:match "^%s*(````?)%s*(.-)%s*$"
    if fence then
      if f and info == "" and #f >= #fence then
        fence = nil
      end
      plain[i] = l
    elseif f then
      fence = f
      plain[i] = f .. (info:match "^[%w%+#-]+" or "")
    else
      plain[i] = l
    end
  end
  return vim.tbl_filter(function(b)
    return b.lang ~= "output"
  end, index.code_blocks(plain))
end

--- The fenced code blocks of a page, as the viewer shows it.
--- @param slug string
--- @param path string
--- @return DevDocsCodeBlock[]
local function blocks_of(slug, path)
  local page = M.page(slug, path)
  return page and M.code_blocks(vim.split(page.md, "\n", { plain = true })) or {}
end

--- y: copy a code block of the page. One block is copied; several are asked for.
--- @param slug string
--- @param path string
function M.yank(slug, path)
  local blocks = blocks_of(slug, path)
  local function copy(b)
    local text = table.concat(b.lines, "\n")
    vim.fn.setreg("+", text)
    vim.fn.setreg('"', text)
    notify(("yanked %d line%s"):format(#b.lines, #b.lines == 1 and "" or "s"))
  end
  if #blocks == 0 then
    notify "no code block on this page"
  elseif #blocks == 1 then
    copy(blocks[1])
  else
    vim.ui.select(blocks, {
      prompt = "Yank which code block?",
      format_item = function(b)
        local first = vim.trim(b.lines[1] or "")
        return ("%s%s  (%d lines)"):format(b.lang ~= "" and b.lang .. "  " or "", first, #b.lines)
      end,
    }, function(b)
      if b then
        copy(b)
      end
    end)
  end
end

--- o on a DevDocs page.
--- @param slug string
--- @param path string
function M.browser(slug, path)
  if store.is_local(slug) then
    notify "a local page has no web page"
    return
  end
  local url = paths.browser_url(slug, path)
  local ok, err = pcall(vim.ui.open, url)
  if not ok then
    notify("could not open a browser: " .. tostring(err), vim.log.levels.ERROR)
  else
    notify("opened " .. url)
  end
end

--- The handlers of the window, for the doc it was opened on.
--- @param shown { slug: string }  the doc whose index the window shows; the window follows `page.doc`
--- @return table<string, fun(p: table, ctx: table): any>
function M.handlers(shown)
  local function at(p)
    return type(p) == "table" and type(p.slug) == "string" and type(p.path) == "string" and p
  end
  local function remember(reply)
    if reply.page then
      shown.slug = reply.page.doc and reply.page.doc.slug or shown.slug
      shown.page = { slug = reply.page.slug, path = reply.page.path }
    end
    return reply
  end
  return {
    page = function(p)
      p = at(p)
      if not p then
        return { error = "page: needs { slug, path }" }
      end
      return remember(M.reply(shown.slug, p.slug, p.path))
    end,
    link = function(p)
      p = at(p)
      if not p or type(p.href) ~= "string" then
        return { error = "link: needs { slug, path, href }" }
      end
      local target = local_source.resolve_link(p.slug, p.path, p.href)
      if target.kind == "page" then
        return remember(M.reply(shown.slug, target.slug, target.path))
      elseif target.kind == "external" then
        local ok, err = pcall(vim.ui.open, target.url)
        return ok and { opened = true } or { error = "could not open " .. target.url .. ": " .. tostring(err) }
      end
      return { error = target.reason }
    end,
    yank = function(p)
      p = at(p)
      if p then
        vim.schedule(function()
          M.yank(p.slug, p.path)
        end)
      end
      return { ok = true }
    end,
    browser = function(p)
      p = at(p)
      if p then
        M.browser(p.slug, p.path)
      end
      return { ok = true }
    end,
    buffer = function(p, ctx)
      p = at(p)
      if not p then
        return { error = "buffer: needs { slug, path }" }
      end
      ctx.handle:close()
      vim.schedule(function()
        -- the original viewer keeps the buffer views: a split with the page as markdown
        require("devdocs.ui.viewer").open {
          slug = p.slug,
          path = p.path,
          entry = index.entry_for_path(p.slug, p.path),
          mode = store.is_local(p.slug) and "page" or "section",
          view_mode = "split",
        }
      end)
      return { ok = true }
    end,
  }
end

--- The window's inner size from `view.width` and `view.height` of the config.
--- @return integer width, integer height
function M.size()
  local v = config.get().view
  local function cells(n, total)
    return n <= 1 and math.floor(total * n) or math.floor(n)
  end
  return cells(v.width, vim.o.columns), cells(v.height, vim.o.lines)
end

--- Open the viewer as the app. Returns false (nothing opened) when the core cannot show it, so the
--- original viewer takes over.
--- @param view { slug: string, path: string, entry: DevDocsEntry|nil, mode: string|nil, view_mode: string|nil }
--- @return table|false handle
function M.open(view)
  local ui = M.available()
  if not ui then
    return false
  end
  local args, err = M.args(view)
  if not args then
    notify(err or "no such page", vim.log.levels.WARN)
    return false
  end
  store.push_recent(view.slug, view.path, args.page.name)
  local hook = config.get().hooks.on_open
  if type(hook) == "function" then
    pcall(hook, view.slug, view.path)
  end
  local width, height = M.size()
  local shown = { slug = view.slug, page = { slug = view.slug, path = view.path } }
  local handle
  handle = ui.app {
    id = "devdocs.viewer",
    title = args.page.title,
    entry = M.ENTRY,
    args = args,
    handlers = M.handlers(shown),
    width = width,
    height = height,
    on_close = function()
      if current and current.handle == handle then
        current = nil
      end
      -- the entries and anchors this window read are not needed once it is gone
      vim.schedule(store.release)
    end,
  }
  current = { handle = handle, shown = shown }
  return handle
end

--- Close the window (the original viewer's `close` calls this too).
function M.close()
  if current then
    local h = current.handle
    current = nil
    pcall(function()
      h:close()
    end)
  end
end

--- What the open window shows, in the shape of the original viewer's view, or nil.
--- @return { slug: string, path: string, mode: string }|nil
function M.current_view()
  if current and current.handle:is_open() then
    local p = current.shown.page
    return { slug = p.slug, path = p.path, mode = "section" }
  end
  current = nil
end

return M
