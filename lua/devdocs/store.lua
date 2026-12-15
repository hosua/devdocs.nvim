--- Store: the on-disk records (state.json, meta.json, entries.tsv, anchors.json).
--- All writes are atomic (temp file + rename) and every JSON record carries a
--- `version`; a file written by a newer plugin is never overwritten.
--- Reads of per-doc data are cached for the session; installer.lua calls
--- invalidate() after it changes docs on disk.
local paths = require "devdocs.paths"

local M = {}

local temp_seq = 0

M.VERSIONS = { state = 1, meta = 1, anchors = 1, projects = 1 }

local cache = { meta = {}, entries = {}, names = {}, anchors = {}, installed = nil, state = nil }
local subscribers = {}

-- Per-doc data is the part of the cache that grows with what the user opens: entries.tsv parsed
-- into tables (about 0.5 KB an entry: ansible's 11k entries are 6 MB, openjdk's 50k about 25 MB)
-- and the decoded anchors of single pages. Both are bounded, and `release()` drops them when a
-- window closes, so a long session does not keep every doc it ever showed.
--- Entries (summed over the cached docs) the cache may hold: room for the biggest doc (50k) and a
--- few small ones. The doc asked for last is always kept, even when it alone is over the budget.
M.ENTRIES_BUDGET = 60000
--- Decoded pages of anchors kept: the page on screen, its neighbours, and a few steps of history.
M.ANCHOR_PAGES = 16

local lru = { order = {}, total = 0 }
local anchor_pages = { order = {}, map = {} }

--- Call `fn` whenever installed docs or state change (detect.lua drops its
--- per-buffer profiles then).
--- @param fn fun()
function M.on_invalidate(fn)
  subscribers[#subscribers + 1] = fn
end

local function notify_subscribers()
  for _, fn in ipairs(subscribers) do
    pcall(fn)
  end
end

--- Drop every cached record (one slug, or all).
--- @param slug string|nil
function M.invalidate(slug)
  require("devdocs.local_source").reset()
  if slug then
    cache.meta[slug], cache.entries[slug], cache.names[slug], cache.anchors[slug] = nil, nil, nil, nil
    M.forget_pages(slug)
    M.forget_entries(slug)
  else
    cache = { meta = {}, entries = {}, names = {}, anchors = {}, installed = nil, state = nil }
    M.release()
  end
  cache.installed = nil
  cache.state = nil
  notify_subscribers()
end

--- Mark `slug`'s entries as the most recently used and evict the oldest docs while the cached
--- entries exceed ENTRIES_BUDGET.
--- @param slug string
function M.touch_entries(slug)
  for i, s in ipairs(lru.order) do
    if s == slug then
      table.remove(lru.order, i)
      break
    end
  end
  lru.order[#lru.order + 1] = slug
  local total = 0
  for _, s in ipairs(lru.order) do
    total = total + #(cache.entries[s] or {})
  end
  while total > M.ENTRIES_BUDGET and #lru.order > 1 do
    local old = table.remove(lru.order, 1)
    total = total - #(cache.entries[old] or {})
    cache.entries[old], cache.names[old] = nil, nil
  end
  lru.total = total
end

--- @param slug string
function M.forget_entries(slug)
  for i, s in ipairs(lru.order) do
    if s == slug then
      table.remove(lru.order, i)
      break
    end
  end
  cache.entries[slug], cache.names[slug] = nil, nil
end

--- Entries cached now, summed over the docs (for tests and :checkhealth).
--- @return integer
function M.cached_entries()
  return lru.total
end

--- @param slug string
function M.forget_pages(slug)
  local keep = {}
  for _, key in ipairs(anchor_pages.order) do
    if vim.startswith(key, slug .. "\0") then
      anchor_pages.map[key] = nil
    else
      keep[#keep + 1] = key
    end
  end
  anchor_pages.order = keep
end

--- Drop what a closed window no longer needs: the parsed entries, their normalized names and the
--- decoded anchor pages of every doc. meta, the installed list and the state stay (small, and asked
--- for on every buffer). The next window reads what it needs again, one doc at a time.
function M.release()
  cache.entries, cache.names, cache.anchors = {}, {}, {}
  lru = { order = {}, total = 0 }
  anchor_pages = { order = {}, map = {} }
  -- A compiled trace holds the tables a hot loop was recorded on (the glossary build over a doc's
  -- entries) as GC constants: without this the dropped 50k entries of openjdk stay alive, +17 MB
  -- of Lua heap that no collection frees.
  if jit and jit.flush then
    jit.flush()
  end
  collectgarbage "collect"
end

--- @param file string
--- @return string|nil content, string|nil err
function M.read_file(file)
  local f, err = io.open(file, "rb")
  if not f then
    return nil, err
  end
  local content = f:read "*a"
  f:close()
  return content
end

--- Write `content` to `file` atomically: same directory temp file, then rename.
--- @param file string
--- @param content string
--- @return boolean ok, string|nil err
function M.write_file(file, content)
  vim.fn.mkdir(vim.fs.dirname(file), "p")
  temp_seq = temp_seq + 1
  local tmp = ("%s.%d.%d.tmp"):format(file, vim.uv.os_getpid(), temp_seq)
  local fd, err = vim.uv.fs_open(tmp, "w", 420)
  if not fd then
    return false, err
  end
  local offset = 0
  while offset < #content do
    local n, werr = vim.uv.fs_write(fd, content:sub(offset + 1), offset)
    if not n then
      vim.uv.fs_close(fd)
      os.remove(tmp)
      return false, werr
    end
    offset = offset + n
  end
  vim.uv.fs_close(fd)
  local rok, rerr = vim.uv.fs_rename(tmp, file)
  if not rok then
    os.remove(tmp)
    return false, rerr
  end
  return true
end

--- @param file string
--- @return table|nil tbl, string|nil err ("missing" when the file does not exist)
function M.read_json(file)
  local content, err = M.read_file(file)
  if not content then
    return nil, vim.uv.fs_stat(file) and err or "missing"
  end
  local ok, decoded = pcall(vim.json.decode, content, { luanil = { object = true, array = true } })
  if not ok or type(decoded) ~= "table" then
    return nil, ("corrupt JSON in %s: %s"):format(file, tostring(decoded))
  end
  return decoded
end

--- Refuse to write over a record whose version is newer than this plugin knows.
--- @param file string
--- @param kind "state"|"meta"|"anchors"|"projects"
--- @return boolean ok, string|nil err
local function version_guard(file, kind)
  local existing = M.read_json(file)
  if existing and type(existing.version) == "number" and existing.version > M.VERSIONS[kind] then
    return false,
      ("%s was written by a newer devdocs.nvim (version %d > %d); refusing to overwrite"):format(
        file,
        existing.version,
        M.VERSIONS[kind]
      )
  end
  return true
end

--- @param file string
--- @param tbl table
--- @param kind "state"|"meta"|"anchors"|"projects"
--- @return boolean ok, string|nil err
function M.write_json(file, tbl, kind)
  local ok, err = version_guard(file, kind)
  if not ok then
    return false, err
  end
  local record = vim.tbl_extend("force", tbl, { version = M.VERSIONS[kind] })
  return M.write_file(file, vim.json.encode(record))
end

-- ---------------------------------------------------------------- state

local function default_state()
  return { version = M.VERSIONS.state, enabled = {}, recent = {} }
end

--- Read once per session (detect.lua asks on every buffer); update_state and
--- invalidate() refresh it. Callers get a copy.
--- @return table state (never nil; a missing or corrupt file yields the defaults)
--- @return string|nil err set when the file exists but could not be read
function M.state()
  if not cache.state then
    local st, err = M.read_json(paths.state_file())
    if not st then
      -- a read error is not cached: the next call tries again
      return default_state(), err ~= "missing" and err or nil
    end
    cache.state = vim.tbl_deep_extend("keep", st, default_state())
  end
  return vim.deepcopy(cache.state)
end

--- Run `fn` holding the cross-instance "state" lock (state.json and
--- projects.json read-modify-write). Re-entrant within this process.
--- @generic T
--- @param fn fun(): T
--- @return boolean ok, T|string result_or_err
function M.with_state_lock(fn)
  local ok, res = require("devdocs.lock").with("state", fn, 5000)
  if not ok then
    return false, ("could not lock the devdocs state: %s"):format(tostring(res))
  end
  return true, res
end

--- Re-read, apply `fn` (which returns the new state), write; all under the
--- state lock, so two Neovim instances never lose each other's update. Never
--- mutates the table it hands to `fn`'s caller.
--- @param fn fun(state: table): table
--- @return boolean ok, string|nil err
function M.update_state(fn)
  local locked, res = M.with_state_lock(function()
    cache.state = nil
    local st = M.state()
    return { M.write_json(paths.state_file(), fn(st), "state") }
  end)
  cache.state = nil
  if not locked then
    return false, res
  end
  notify_subscribers()
  return res[1], res[2]
end

-- ---------------------------------------------------------------- meta / installed

--- @param slug string
--- @return table|nil meta
function M.meta(slug)
  if cache.meta[slug] == nil then
    local lsrc = require "devdocs.local_source"
    -- a local source (local_source.lua) has no meta.json: its meta is made from index.json
    local meta = lsrc.meta(slug)
    if not meta then
      meta = M.read_json(paths.meta_file(slug))
      -- `types` is 97% of a meta.json (2.7 of 2.75 MB over 832 docs, ~8 MB as Lua tables) and only the
      -- glossary reads it: the cache keeps the small record, meta_full() reads the rest when it is wanted.
      if meta then
        meta.types = nil
      end
    end
    cache.meta[slug] = meta or false
  end
  return cache.meta[slug] or nil
end

--- The whole meta.json of an installed doc, `types` included, read from disk and NOT cached (the
--- glossary of one doc is the only reader). A local source's meta already holds its types.
--- @param slug string
--- @return table|nil meta
function M.meta_full(slug)
  local lsrc = require "devdocs.local_source"
  return lsrc.meta(slug) or M.read_json(paths.meta_file(slug))
end

--- Slugs with a readable meta.json, plus the local sources (local_source.lua), sorted.
--- @return string[]
function M.installed()
  if cache.installed then
    return vim.deepcopy(cache.installed)
  end
  local out = {}
  local dir = paths.docs_dir()
  if vim.uv.fs_stat(dir) then
    for name, kind in vim.fs.dir(dir) do
      if kind == "directory" and paths.valid_slug(name) and M.meta(name) then
        out[#out + 1] = name
      end
    end
  end
  for _, slug in ipairs(require("devdocs.local_source").slugs()) do
    out[#out + 1] = slug
  end
  table.sort(out)
  cache.installed = out
  return vim.deepcopy(out)
end

--- @param slug string
--- @return boolean
function M.is_installed(slug)
  return paths.valid_slug(slug) and M.meta(slug) ~= nil
end

--- A doc read from a folder (config `sources`), not installed: nothing may update or remove it.
--- @param slug string
--- @return boolean
function M.is_local(slug)
  return require("devdocs.local_source").is_local(slug)
end

--- Installed docs only: what an update, a prune or the health check manages.
--- @return string[]
function M.managed()
  return vim.tbl_filter(function(slug)
    return not M.is_local(slug)
  end, M.installed())
end

-- ---------------------------------------------------------------- entries / anchors

--- @class DevDocsEntry
--- @field name string   "std::cout", "os.path.join()"
--- @field path string   "io/basic_ostream" or "library/os.path#os.path.join"
--- @field type string   the index.json type, e.g. "Standard Libraries"

--- Parse entries.tsv into a list. Cached per slug.
--- @param slug string
--- @return DevDocsEntry[] entries
function M.entries(slug)
  if cache.entries[slug] then
    M.touch_entries(slug)
    return cache.entries[slug]
  end
  local lentries = require("devdocs.local_source").entries(slug)
  if lentries then
    cache.entries[slug] = lentries
    M.touch_entries(slug)
    return lentries
  end
  local content = M.read_file(paths.entries_file(slug)) or ""
  local out = {}
  for line in vim.gsplit(content, "\n", { plain = true }) do
    if line ~= "" then
      local name, path, typ = line:match "^([^\t]*)\t([^\t]*)\t?(.*)$"
      if name and path then
        out[#out + 1] = { name = name, path = path, type = typ or "" }
      end
    end
  end
  cache.entries[slug] = out
  M.touch_entries(slug)
  return out
end

--- Call `fn(name, path, type)` for every entry of a doc in file order, without building an entry table
--- per line and without caching: the one-shot readers (the viewer's index) take 3 strings a line
--- instead of a table of them kept alive in the cache (openjdk: 50k entries, 17 MB live, 56 MB allocated
--- by the old path over the window's life).
--- @param slug string
--- @param fn fun(name: string, path: string, type: string)
function M.scan_entries(slug, fn)
  local cached = cache.entries[slug]
  local entries = cached or require("devdocs.local_source").entries(slug)
  if entries then
    for _, e in ipairs(entries) do
      fn(e.name, e.path, e.type or "")
    end
    return
  end
  local content = M.read_file(paths.entries_file(slug)) or ""
  local pos, n = 1, #content
  while pos <= n do
    local nl = content:find("\n", pos, true) or (n + 1)
    local name, path, typ = content:match("^([^\t\n]*)\t([^\t\n]*)\t?([^\n]*)", pos)
    if name and path and nl > pos then
      fn(name, path, typ or "")
    end
    pos = nl + 1
  end
end

--- The start of the line that holds byte `at` of `content`.
local function line_start(content, at)
  while at > 1 and content:byte(at - 1) ~= 10 do
    at = at - 1
  end
  return at
end

--- The entry of a doc whose path field is `path` (`exact`), or whose path is `path` or `path#...`
--- (`page`: the entries of one page), the first in file order: found in the text of entries.tsv with
--- plain finds, nothing parsed and nothing cached (the window of a 50 000 entry doc asks once a page).
--- @param content string
--- @param path string
--- @param exact boolean
--- @return DevDocsEntry|nil
local function find_in_tsv(content, path, exact)
  local needle = "\t" .. path
  local from = 1
  while true do
    local at = content:find(needle, from, true)
    if not at then
      return nil
    end
    local after = content:byte(at + #needle)
    -- the path field ends at a tab, a newline or the end; a page also at the "#" of a fragment
    local ends = after == nil or after == 9 or after == 10 or (not exact and after == 35)
    if ends then
      local ls = line_start(content, at)
      -- the match must be the second field: the line's first tab is the one in front of it
      if content:find("\t", ls, true) == at then
        local nl = content:find("\n", at, true) or (#content + 1)
        local typ_at = content:find("\t", at + 1, true)
        return {
          name = content:sub(ls, at - 1),
          path = content:sub(at + 1, math.min(typ_at or nl, nl) - 1),
          type = (typ_at and typ_at < nl) and content:sub(typ_at + 1, nl - 1) or "",
        }
      end
    end
    from = at + 1
  end
end

--- The entry of `slug` whose path is exactly `path`, else the first one on the same page. Reads what
--- is cached; otherwise looks in the file without building the doc's entry tables (50 000 of them are
--- 17 MB of Lua heap that the allocator keeps).
--- @param slug string
--- @param path string
--- @return DevDocsEntry|nil
function M.find_entry(slug, path)
  local entries = cache.entries[slug] or require("devdocs.local_source").entries(slug)
  local page = paths.split_fragment(path)
  if entries then
    local same_page
    for _, e in ipairs(entries) do
      if e.path == path then
        return e
      end
      if not same_page and paths.split_fragment(e.path) == page then
        same_page = e
      end
    end
    return same_page
  end
  local content = M.read_file(paths.entries_file(slug))
  if not content then
    return nil
  end
  return find_in_tsv(content, path, true) or find_in_tsv(content, page, false)
end

--- Normalized entry names of a doc, index-aligned with entries(slug). Cached.
--- @param slug string
--- @return string[]
function M.names(slug)
  if not cache.names[slug] then
    cache.names[slug] = require("devdocs.rank").normalized_names(M.entries(slug))
  end
  return cache.names[slug]
end

--- @param entries DevDocsEntry[]
--- @return string tsv
function M.encode_entries(entries)
  local lines = {}
  for i, e in ipairs(entries) do
    lines[i] = table.concat({ e.name, e.path, e.type or "" }, "\t")
  end
  return table.concat(lines, "\n") .. "\n"
end

--- Every page's anchors of a doc, decoded whole and NOT cached: anchors.json of a big doc is
--- tens of MB (ansible's: 37 MB, half a million anchors, about 100 MB as Lua tables). Readers that
--- need one page use page_anchors().
--- @param slug string
--- @return table<string, table<string, integer>> page -> fragment -> 1-based line
function M.anchors(slug)
  local rec = M.read_json(paths.anchors_file(slug))
  return rec and rec.pages or {}
end

--- The object of one page in the raw text of anchors.json, decoded; nil when the page has no
--- entry. The writer (write_json) encodes keys the way vim.json.encode does, so the page's key is
--- looked up as that text, and a hit must follow `{` or `,` (a key, not a string inside one).
--- @param raw string
--- @param page string
--- @return table<string, integer>|nil
local function slice_page(raw, page)
  local needle = vim.json.encode(page) .. ":{"
  local from = 1
  while true do
    local at = raw:find(needle, from, true)
    if not at then
      return nil
    end
    local prev = at > 1 and raw:byte(at - 1) or nil
    if prev == 123 or prev == 44 then -- "{" or ","
      local open = at + #needle - 1
      local close = open
      while true do
        close = raw:find("}", close + 1, true)
        if not close then
          return nil
        end
        -- the values are numbers: the first "}" that makes valid JSON ends the page
        local ok, tbl = pcall(vim.json.decode, raw:sub(open, close))
        if ok and type(tbl) == "table" then
          return tbl
        end
      end
    end
    from = at + 1
  end
end

--- Fragment -> 1-based line for one page of a doc. Reads the doc's anchors.json once per page
--- (not once per doc, and the file is not kept), keeps the last ANCHOR_PAGES pages decoded.
--- @param slug string
--- @param page string page path without fragment
--- @return table<string, integer> anchors empty when the page has none
function M.page_anchors(slug, page)
  local key = slug .. "\0" .. page
  local hit = anchor_pages.map[key]
  if hit then
    return hit
  end
  local raw = M.read_file(paths.anchors_file(slug))
  local tbl = raw and slice_page(raw, page) or {}
  raw = nil
  anchor_pages.map[key] = tbl
  anchor_pages.order[#anchor_pages.order + 1] = key
  while #anchor_pages.order > M.ANCHOR_PAGES do
    anchor_pages.map[table.remove(anchor_pages.order, 1)] = nil
  end
  return tbl
end

-- ---------------------------------------------------------------- recent

M.RECENT_MAX = 50

--- Push a page onto the recent list (most recent first, de-duplicated).
--- @param slug string
--- @param path string
--- @param name string|nil
function M.push_recent(slug, path, name)
  return M.update_state(function(st)
    local recent = { { slug = slug, path = path, name = name, at = os.time() } }
    for _, r in ipairs(st.recent) do
      if (r.slug ~= slug or r.path ~= path) and #recent < M.RECENT_MAX then
        recent[#recent + 1] = r
      end
    end
    st.recent = recent
    return st
  end)
end

return M
