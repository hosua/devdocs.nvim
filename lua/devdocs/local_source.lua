--- Local sources: a folder of markdown pages with an `index.json` (the shape `opentui.nvim`'s
--- `docs/api` ships, see design/docs/12-docs-format.md) read as if it were an installed doc.
---
---   require("devdocs").setup { sources = { { name = "opentui", path = "~/dev/opentui.nvim/docs/api" } } }
---   require("devdocs").setup { detect_local_docs = true }   -- every plugin on 'runtimepath' with docs/api/index.json
---
--- A local doc has the slug `<name>~local` (version "local"), so search, the manager, the index
--- and the viewer treat it like any other doc, and nothing ever writes to the folder. store.lua,
--- paths.lua and installer.lua ask this module first; it reads files and config and nothing else.
---
--- index.json: { "entries": [ { "name", "path", "type" } ], "types": [ { "name", "count", "slug" } ] }
--- `path` is the page file relative to the folder (`ui.notice.md`, `guide/start.md#intro`).
local M = {}

M.SUFFIX = "~local"

--- @class DevDocsLocalDoc
--- @field slug string
--- @field name string
--- @field dir string        absolute folder that holds index.json and the pages
--- @field entries DevDocsEntry[]
--- @field types table[]
--- @field mtime integer     index.json's mtime, seconds
--- @field size integer      bytes of every page

local docs = {} -- dir -> DevDocsLocalDoc (reused while index.json's mtime is the same)
local warned = {}

local function warn(msg)
  if warned[msg] then
    return
  end
  warned[msg] = true
  vim.notify("devdocs: " .. msg, vim.log.levels.WARN)
end

--- Forget what was read (a spec, or after the folder changed).
function M.reset()
  docs, warned = {}, {}
end

--- "OpenTUI API" -> "opentui-api": letters, digits and `._-+`, the rest becomes `-`.
--- @param name string
--- @return string
function M.slug_base(name)
  local s = tostring(name):lower():gsub("[^%w%._%+%-]+", "-"):gsub("^[%-%._]+", ""):gsub("%-+$", "")
  return s
end

--- @param name string
--- @return string slug
function M.slug(name)
  return M.slug_base(name) .. M.SUFFIX
end

--- @param slug string
--- @return boolean
function M.is_slug(slug)
  return type(slug) == "string" and slug:sub(-#M.SUFFIX) == M.SUFFIX
end

--- A page path that stays inside the folder: no empty, `.`, `..` or absolute segments.
--- @param page string
--- @return boolean
local function safe_page(page)
  if type(page) ~= "string" or page == "" or page:sub(1, 1) == "/" or page:find("\\", 1, true) then
    return false
  end
  for seg in vim.gsplit(page, "/", { plain = true }) do
    if seg == "" or seg == "." or seg == ".." then
      return false
    end
  end
  return true
end

--- "ui.notice.md#x" -> "ui.notice", "x"
--- @param path string
--- @return string page, string|nil fragment
local function page_of(path)
  local page, frag = path:match "^([^#]*)#(.*)$"
  page = (page or path):gsub("%.md$", "")
  return page, frag
end

--- @param dir string folder given in the config (`~`, relative and plugin roots allowed)
--- @return string|nil folder holding index.json
local function find_dir(dir)
  dir = vim.fs.normalize(dir)
  for _, d in ipairs { dir, dir .. "/docs/api" } do
    if vim.uv.fs_stat(d .. "/index.json") then
      return (vim.fn.fnamemodify(d, ":p"):gsub("/$", ""))
    end
  end
end

--- @param dir string
--- @param name string
--- @return DevDocsLocalDoc|nil doc, string|nil err
local function load(dir, name)
  local file = dir .. "/index.json"
  local stat = vim.uv.fs_stat(file)
  if not stat then
    return nil, ("%s does not exist"):format(file)
  end
  local cached = docs[dir]
  if cached and cached.mtime == stat.mtime.sec and cached.name == name then
    return cached
  end
  local f = io.open(file, "rb")
  if not f then
    return nil, ("cannot read %s"):format(file)
  end
  local text = f:read "*a"
  f:close()
  local ok, rec = pcall(vim.json.decode, text, { luanil = { object = true, array = true } })
  if not ok or type(rec) ~= "table" or type(rec.entries) ~= "table" then
    return nil, ("%s is not an index.json ({ entries = [ { name, path, type } ] })"):format(file)
  end
  local entries, size = {}, 0
  for _, e in ipairs(rec.entries) do
    if type(e) == "table" and type(e.name) == "string" and type(e.path) == "string" then
      local page, frag = page_of(e.path)
      if safe_page(page) then
        entries[#entries + 1] = {
          name = e.name,
          path = frag and (page .. "#" .. frag) or page,
          type = type(e.type) == "string" and e.type or "",
        }
        local pstat = vim.uv.fs_stat(dir .. "/" .. page .. ".md")
        size = size + (pstat and pstat.size or 0)
      end
    end
  end
  local doc = {
    slug = M.slug(name),
    name = name,
    dir = dir,
    entries = entries,
    types = type(rec.types) == "table" and rec.types or {},
    mtime = stat.mtime.sec,
    size = size,
  }
  docs[dir] = doc
  return doc
end

--- "opentui.nvim" -> "opentui"
local function plugin_name(dir)
  local root = dir:gsub("/docs/api$", "")
  return (vim.fs.basename(root):gsub("%.nvim$", ""):gsub("%.vim$", ""))
end

--- Every local doc: the config's `sources` first, then (with `detect_local_docs`) each plugin on
--- the runtimepath that ships docs/api/index.json. A slug is used once; the first wins.
--- @return DevDocsLocalDoc[]
function M.list()
  local cfg = require("devdocs.config").get()
  local out, seen_slug, seen_dir = {}, {}, {}
  local function add(dir, name)
    dir = find_dir(dir)
    if not dir or seen_dir[dir] then
      return
    end
    local doc, err = load(dir, name)
    if not doc then
      warn(err)
      return
    end
    local slug = doc.slug
    if not require("devdocs.paths").valid_slug(slug) then
      warn(("local source %q: the name makes no valid doc slug"):format(name))
      return
    end
    if seen_slug[slug] then
      return
    end
    seen_dir[dir], seen_slug[slug] = true, true
    out[#out + 1] = doc
  end
  for _, s in ipairs(cfg.sources or {}) do
    if not find_dir(s.path) then
      warn(("local source %q: no index.json in %s"):format(s.name, s.path))
    else
      add(s.path, s.name)
    end
  end
  if cfg.detect_local_docs then
    for _, file in ipairs(vim.api.nvim_get_runtime_file("docs/api/index.json", true)) do
      local dir = vim.fs.dirname(file)
      add(dir, plugin_name(dir))
    end
  end
  table.sort(out, function(a, b)
    return a.slug < b.slug
  end)
  return out
end

--- @param slug string
--- @return DevDocsLocalDoc|nil
function M.get(slug)
  if not M.is_slug(slug) then
    return nil
  end
  for _, d in ipairs(M.list()) do
    if d.slug == slug then
      return d
    end
  end
end

--- @param slug string
--- @return boolean
function M.is_local(slug)
  return M.get(slug) ~= nil
end

--- @return string[] slugs
function M.slugs()
  return vim.tbl_map(function(d)
    return d.slug
  end, M.list())
end

--- What the manager, the index and the picker read from meta.json for an installed doc.
--- @param slug string
--- @return table|nil meta
function M.meta(slug)
  local d = M.get(slug)
  if not d then
    return nil
  end
  return {
    name = d.name,
    slug = slug,
    doc_version = "local",
    release = "",
    mtime = d.mtime,
    db_size = d.size,
    types = d.types,
    ["local"] = true,
    dir = d.dir,
  }
end

--- @param slug string
--- @return DevDocsEntry[]|nil
function M.entries(slug)
  local d = M.get(slug)
  return d and d.entries or nil
end

--- @param slug string
--- @return string|nil folder
function M.pages_dir(slug)
  local d = M.get(slug)
  return d and d.dir or nil
end

--- The markdown file of a page ("ui.notice", fragment ignored), or nil for an unsafe path.
--- @param slug string
--- @param page string
--- @return string|nil file
function M.page_file(slug, page)
  local d = M.get(slug)
  if not d then
    return nil
  end
  local p = page_of(page)
  if not safe_page(p) then
    return nil
  end
  return d.dir .. "/" .. p .. ".md"
end

--- Absolute page file -> slug, page; nil when no local doc owns it.
--- @param file string
--- @return string|nil slug, string|nil page
function M.page_from_file(file)
  for _, d in ipairs(M.list()) do
    local prefix = d.dir .. "/"
    if file:sub(1, #prefix) == prefix and file:sub(-3) == ".md" then
      local page = file:sub(#prefix + 1, -4)
      if safe_page(page) then
        return d.slug, page
      end
    end
  end
end

--- "guide/a" + "../b.md#x" -> "b#x"
--- @param from string page the link is on
--- @param href string
--- @return string|nil path
local function join(from, href)
  local base = {}
  for seg in vim.gsplit(from, "/", { plain = true }) do
    base[#base + 1] = seg
  end
  base[#base] = nil -- the page's own file name
  local target, frag = href:match "^([^#]*)#(.*)$"
  target = target or href
  if target:sub(1, 1) == "/" then
    return nil
  end
  for seg in vim.gsplit(target, "/", { plain = true }) do
    if seg == ".." then
      if #base == 0 then
        return nil
      end
      base[#base] = nil
    elseif seg ~= "." and seg ~= "" then
      base[#base + 1] = seg
    end
  end
  local page = table.concat(base, "/"):gsub("%.md$", "")
  if page == "" then
    return nil
  end
  return frag and (page .. "#" .. frag) or page
end

--- @alias DevDocsLinkTarget
--- | { kind: "page", slug: string, path: string }
--- | { kind: "external", url: string }
--- | { kind: "missing", reason: string }

--- Where a markdown link on page `from` of `slug` goes. Pure apart from the existence check of a
--- local page (a link to a page that is not there says so instead of opening nothing).
---   `devdocs://slug/path`   another doc's page (any doc)
---   `https://…`, `mailto:…`  the system opener
---   `#frag`, `other.md#x`    a page of this local doc
--- @param slug string
--- @param from string page path (fragment allowed)
--- @param href string
--- @return DevDocsLinkTarget
function M.resolve_link(slug, from, href)
  href = vim.trim(href or "")
  if href == "" then
    return { kind = "missing", reason = "empty link" }
  end
  local dslug, dpath = require("devdocs.paths").parse_devdocs_url(href)
  if dslug then
    return { kind = "page", slug = dslug, path = dpath }
  end
  if href:match "^%a[%w+.-]*:" then
    return { kind = "external", url = href }
  end
  local page_from = (from:match "^([^#]*)" or from):gsub("%.md$", "")
  if href:sub(1, 1) == "#" then
    return { kind = "page", slug = slug, path = page_from .. href }
  end
  if not M.is_slug(slug) then
    return { kind = "missing", reason = "relative links work in local docs only: " .. href }
  end
  local path = join(page_from, href)
  if not path then
    return { kind = "missing", reason = "link leaves the folder: " .. href }
  end
  local file = M.page_file(slug, path)
  if not file or not vim.uv.fs_stat(file) then
    return { kind = "missing", reason = "no page " .. (path:match "^[^#]*") }
  end
  return { kind = "page", slug = slug, path = path }
end

return M
