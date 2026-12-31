--- The viewer on the OpenTUI core: a `ui.app` whose body is opentui/viewer.tsx (the doc's index as a
--- Tree on the left, the page on the right: a DevDocs page in the core's MdReader, the reader
--- markdown-tuiview.nvim uses, a local page in its MdView). Lua owns the docs; the app asks
--- through the handlers below and keeps the history, the focus and the example/output layout.
---
--- Used for the float view of a page, a section or its examples. Split and tab views stay real buffers, and a
--- core without `app_mdreader`, without its binary, or `ui.backend = "legacy"` keeps the original
--- viewer (ui/viewer.lua), which calls `M.open` first and falls back when it returns false.
local config = require "devdocs.config"
local core = require "devdocs.ui.core"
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
M.FEATURES = { "app", "app_full", "app_mdview", "app_mdreader" }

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

--- The doc to index, as the app is told of it: what to read, not the index. The app reads
--- entries.tsv and meta.json itself and builds the tree (opentui/doc_index.ts): the 50 000 entries of
--- openjdk used to be scanned here, sent as a tree and a copy of every entry, and kept in three heaps.
--- A local source has no files: its entries go over as the text of an entries.tsv.
--- @param slug string
--- @param path string|nil the page on screen: the group that holds it starts open
--- @return { slug: string, name: string, source: table }
function M.doc(slug, path)
  local name = (store.meta(slug) or {}).name or slug
  if store.is_local(slug) then
    local types = {}
    for _, t in ipairs((store.meta_full(slug) or {}).types or {}) do
      types[#types + 1] = t.name or ""
    end
    local rows = {}
    for _, e in ipairs(store.entries(slug)) do
      -- a tab or a newline in a name would cut the line: the index shows them as spaces
      rows[#rows + 1] = { (e.name:gsub("[\t\r\n]", " ")), (e.path:gsub("[\t\r\n]", " ")), e.type or "" }
    end
    local lines = {}
    for i, r in ipairs(rows) do
      lines[i] = table.concat(r, "\t")
    end
    return {
      slug = slug,
      name = name,
      source = { tsv = table.concat(lines, "\n"), types = types, open = path },
    }
  end
  return {
    slug = slug,
    name = name,
    source = { entries = paths.entries_file(slug), meta = paths.meta_file(slug), open = path },
  }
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

--- Only the code blocks of an entry, each under its caption; the whole page's when the entry has none.
--- @param slug string
--- @param path string page path, fragment allowed
--- @return table|nil page, string|nil err
function M.examples(slug, path)
  local page, err = M.page(slug, path)
  if not page then
    return nil, err
  end
  local where = " › examples"
  local blocks = M.code_blocks(vim.split(page.md, "\n", { plain = true }))
  if #blocks == 0 then
    blocks = M.code_blocks(index.page(slug, (paths.split_fragment(path))) or {})
    where = " › examples (whole page)"
  end
  local lines = index.examples_markdown(blocks)
  if #blocks == 0 then
    lines, where = { ("No examples in %s."):format(page.name or path) }, " › examples"
  end
  local cut
  lines, cut = M.limit(lines, config.get().view.max_page_kb * 1024)
  return vim.tbl_extend("force", page, {
    title = page.title .. where,
    md = table.concat(lines, "\n"),
    examples = true,
    cut = cut or false,
  })
end

--- What a view shows: the page, or only its examples.
local function content(slug, path, examples)
  if examples then
    return M.examples(slug, path)
  end
  return M.page(slug, path)
end

--- The reply of the `page` and `link` handlers: the page, plus the doc's index when it is another
--- doc's than the one the window shows. Also records the visit like the original viewer does.
--- @param shown string slug of the doc the window's index shows
--- @param slug string
--- @param path string
--- @param examples boolean|nil only the examples of the page
--- @return table reply
function M.reply(shown, slug, path, examples)
  local page, err = content(slug, path, examples)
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
--- @param view { slug: string, path: string, mode: string|nil }
--- @return table|nil args, string|nil err
function M.args(view)
  local page, err = content(view.slug, view.path, view.mode == "examples")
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
--- @param examples boolean|nil
--- @return DevDocsCodeBlock[]
local function blocks_of(slug, path, examples)
  local page = content(slug, path, examples)
  return page and M.code_blocks(vim.split(page.md, "\n", { plain = true })) or {}
end

--- y: copy a code block of the page. One block is copied; several are asked for.
--- @param slug string
--- @param path string
--- @param examples boolean|nil
function M.yank(slug, path, examples)
  local blocks = blocks_of(slug, path, examples)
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
      shown.page = { slug = reply.page.slug, path = reply.page.path, examples = reply.page.examples }
    end
    return reply
  end
  return {
    page = function(p)
      p = at(p)
      if not p then
        return { error = "page: needs { slug, path }" }
      end
      return remember(M.reply(shown.slug, p.slug, p.path, p.examples == true))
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
          M.yank(p.slug, p.path, p.examples == true)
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
          mode = p.examples == true and "examples" or store.is_local(p.slug) and "page" or "section",
          view_mode = "split",
        }
      end)
      return { ok = true }
    end,
  }
end

--- Where the window goes: the whole editor but one cell on every side, like markdown-tuiview's preview,
--- or a centred window when the config has a `view.width` or `view.height`.
--- @return { position: string|nil, width: integer|nil, height: integer|nil }
function M.placement()
  local v = config.get().view
  if not v.width and not v.height then
    return { position = "full" }
  end
  local function cells(n, total)
    return n <= 1 and math.floor(total * n) or math.floor(n)
  end
  local width, height = config.view_size()
  return { width = cells(width, vim.o.columns), height = cells(height, vim.o.lines) }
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
  local place = M.placement()
  local shown = { slug = view.slug, page = { slug = view.slug, path = view.path, examples = args.page.examples } }
  local handle
  handle = ui.app {
    id = "devdocs.viewer",
    title = args.page.title,
    entry = M.ENTRY,
    args = args,
    handlers = M.handlers(shown),
    position = place.position,
    width = place.width,
    height = place.height,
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
    return { slug = p.slug, path = p.path, mode = p.examples and "examples" or "section" }
  end
  current = nil
end

return M
