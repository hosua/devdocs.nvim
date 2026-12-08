--- Search: full-text search over installed docs with ripgrep, plus the
--- entry-name matches that go on top of it. rg is streamed with --json so
--- the picker can show hits as they arrive; results carry slug + page so
--- the viewer can open them and the browser link can be built.
local config = require "devdocs.config"
local index = require "devdocs.index"
local paths = require "devdocs.paths"
local rank = require "devdocs.rank"
local store = require "devdocs.store"

local M = {}

--- @class DevDocsGrepHit
--- @field slug string
--- @field page string
--- @field line integer
--- @field col integer 1-based byte column of the first submatch
--- @field text string the matched line, trimmed
--- @field priority integer position of the slug in the requested order

--- "@css grid gap" -> "css", "grid gap"; "grid" -> nil, "grid".
--- @param query string
--- @return string|nil slug_filter, string text
function M.parse_query(query)
  local slug, rest = query:match "^@([%w%.%-_~+]+)%s*(.*)$"
  if slug then
    return slug, rest
  end
  return nil, query
end

--- Queries shorter than this (in bytes) can only score through a name that contains them: the
--- fuzzy tier of rank.score_name (a subsequence, capped at 25) reaches rank.lookup's min_score of
--- 20 only with 7 or more characters (5 + 4 * mean of 1 + streak: 6 characters, 5 of them in one
--- run and 1 apart, give 5 + 4 * 21 / 6 = 19).
local FUZZY_MIN = 7

--- ripgrep pattern for the name field of an entries.tsv line: the query inside it, or for a long
--- query its characters in order (what the fuzzy tier needs). Case-insensitive with -i. It never
--- drops a hit rank.lookup would keep; the raw name still has the `()` that normalize strips, so it
--- may keep a few more, and the scoring below decides.
--- @param q string normalized query
--- @return string
local function pattern(q)
  local parts = {}
  for c in q:gmatch "[%z\1-\127\194-\244][\128-\191]*" do
    parts[#parts + 1] = (c:find "^[%w\128-\255]") and c or ("\\" .. c)
  end
  return "^[^\\t]*" .. table.concat(parts, #q >= FUZZY_MIN and "[^\\t]*" or "")
end

--- Entry-name hits of `slugs` for the candidate names `cands` (most specific first), best first, found
--- by one ripgrep over their entries.tsv and scored line by line: no doc is parsed into Lua tables (all
--- the newest docs are 2.7M entries, 330 MB of them) and nothing is kept but the hits. The same hits as
--- rank.lookup(cands, index.sources(slugs, tier), { limit = limit, min_score = min_score }).
--- @param cands string[]
--- @param slugs string[] installed, not local
--- @param tier table<string, integer>
--- @param limit integer
--- @param min_score number the lowest score a name may have against a candidate (before the tier bonus)
--- @param cb fun(hits: DevDocsHit[]|nil) hits, or nil when ripgrep cannot run; always called asynchronously
---   unless there is nothing to run
--- @return vim.SystemObj|nil proc the ripgrep process, so a superseded query can kill it
local function ranked_async(cands, slugs, tier, limit, min_score, cb)
  local rg = config.get().search.rg
  if vim.fn.executable(rg) ~= 1 then
    cb(nil)
    return nil
  end
  local queries = {}
  for ci, cand in ipairs(cands) do
    local q = rank.normalize(cand)
    if q ~= "" then
      queries[#queries + 1] = { ci = ci, cand = cand, q = q }
    end
  end
  if #queries == 0 or #slugs == 0 then
    cb {}
    return nil
  end
  local cmd = {
    rg,
    "--no-config",
    "--ignore-case",
    "--no-heading",
    "--no-line-number",
    "--no-messages",
    "--null",
    "--with-filename",
  }
  for _, qr in ipairs(queries) do
    vim.list_extend(cmd, { "-e", pattern(qr.q) })
  end
  cmd[#cmd + 1] = "--"
  local slug_of = {}
  for _, slug in ipairs(slugs) do
    local file = paths.entries_file(slug)
    slug_of[file] = slug
    cmd[#cmd + 1] = file
  end
  local best, buffer, kept, floor = {}, "", 0, -math.huge
  -- keep the best `limit` hits once there are a few thousand: a short query scores a hundred
  -- thousand lines, and nothing below the limit's last score can come back into the top
  local function prune()
    local top = rank.top(vim.tbl_values(best), limit)
    best, kept = {}, 0
    for _, h in ipairs(top) do
      best[h.slug .. "\0" .. h.entry.path .. "\0" .. h.entry.name] = h
      kept = kept + 1
    end
    floor = top[#top] and #top >= limit and top[#top].score or -math.huge
  end
  local function consume(text)
    local file, name, path, typ = text:match "^([^%z]+)%z([^\t]*)\t([^\t]*)\t?(.*)$"
    local slug = file and slug_of[file]
    if not slug then
      return
    end
    local key = slug .. "\0" .. path .. "\0" .. name
    for _, qr in ipairs(queries) do
      local score = rank.score_name(name, qr.cand)
      if score and score >= min_score then
        -- earlier candidates are more specific: a hit on them is worth more
        score = score + (rank.TIER_BONUS[tier[slug]] or 0) - (qr.ci - 1) * 5
        if score >= floor and (not best[key] or best[key].score < score) then
          kept = best[key] and kept or kept + 1
          best[key] =
            { slug = slug, entry = { name = name, path = path, type = typ }, score = score, candidate = qr.ci }
          if kept >= limit + 2000 then
            prune()
          end
        end
      end
    end
  end
  -- Scored as it arrives: a short query matches a hundred thousand lines, 19 MB, and none of that
  -- should exist at once.
  return vim.system(cmd, {
    text = true,
    stdout = function(_, data)
      if not data then
        return
      end
      buffer = buffer .. data
      local pos = 1
      while true do
        local nl = buffer:find("\n", pos, true)
        if not nl then
          break
        end
        consume(buffer:sub(pos, nl - 1))
        pos = nl + 1
      end
      buffer = buffer:sub(pos)
    end,
  }, function(res)
    vim.schedule(function()
      if res.code ~= 0 and res.code ~= 1 then -- 1: nothing matched
        cb(nil)
        return
      end
      if buffer ~= "" then
        consume(buffer)
      end
      cb(rank.top(vim.tbl_values(best), limit))
    end)
  end)
end

--- Entry-name hits for a query over the given slugs, without blocking. Nothing but the hits is kept
--- afterwards. Without ripgrep (and for the folders of config `sources`, which have no entries.tsv)
--- the docs are read through store.entries one at a time, which keeps a bounded number of them.
--- `cb(hits)` runs on the main loop (at once when there is nothing to run or no ripgrep).
--- @param query string
--- @param slugs string[] ordered, most relevant first
--- @param opts { limit?: integer }|nil
--- @param cb fun(hits: DevDocsHit[])
--- @return vim.SystemObj|nil proc
function M.entries_async(query, slugs, opts, cb)
  if query == "" then
    vim.schedule(function()
      cb {}
    end)
    return nil
  end
  local limit = (opts or {}).limit or 50
  local tier = {}
  for i, slug in ipairs(slugs) do
    tier[slug] = i == 1 and 1 or 2
  end
  local plain, other = {}, {}
  for _, slug in ipairs(slugs) do
    if store.is_installed(slug) then
      table.insert(store.is_local(slug) and other or plain, slug)
    end
  end
  return ranked_async({ query }, plain, tier, limit, 20, function(hits)
    if not hits then
      hits, other = {}, vim.tbl_filter(store.is_installed, slugs)
    end
    for _, slug in ipairs(other) do
      local source = { slug = slug, entries = store.entries(slug), tier = tier[slug] }
      vim.list_extend(hits, rank.lookup({ query }, { source }, { limit = limit, min_score = 20 }))
    end
    cb(rank.top(hits, limit))
  end)
end

--- Entry-name hits for a query over the given slugs (synchronous: waits for entries_async).
--- @param query string
--- @param slugs string[] ordered, most relevant first
--- @param opts { limit?: integer }|nil
--- @return DevDocsHit[]
function M.entries(query, slugs, opts)
  return require("devdocs.sync").await(function(done) -- client-only
    M.entries_async(query, slugs, opts, done)
  end)
end

--- The entries of `slugs` that rank.lookup would rank for the candidate names `cands`, best first: what
--- `rank.lookup(cands, index.sources(slugs, tiers), opts)` returns, found without parsing the docs into
--- Lua tables (an entry table, its name and its normalized name are 0.5 KB each of the heap: openjdk's
--- 50 000 entries stay as ~25 MB of resident memory in Neovim after the window is gone). Docs with no
--- entries.tsv (config `sources`) and a box without ripgrep take the tables.
--- `cb(hits, docs)`: docs is how many of `slugs` are installed (0: there is nothing to look in).
--- @param cands string[] most specific first
--- @param slugs string[] ordered, most relevant first
--- @param tiers table<string, integer>|nil slug -> tier (default 2)
--- @param opts { limit?: integer, min_score?: number }|nil
--- @param cb fun(hits: DevDocsHit[], docs: integer)
--- @return vim.SystemObj|nil proc
function M.lookup_async(cands, slugs, tiers, opts, cb)
  opts = opts or {}
  local limit, min_score = opts.limit or 25, opts.min_score or 30
  local tier, plain, other, docs = {}, {}, {}, 0
  for _, slug in ipairs(slugs) do
    if store.is_installed(slug) then
      docs = docs + 1
      tier[slug] = tiers and tiers[slug] or 2
      table.insert(store.is_local(slug) and other or plain, slug)
    end
  end
  return ranked_async(cands, plain, tier, limit, min_score, function(hits)
    if not hits then
      hits, other = {}, vim.tbl_filter(store.is_installed, slugs)
    end
    if #other > 0 then
      vim.list_extend(hits, rank.lookup(cands, index.sources(other, tier), { limit = limit, min_score = min_score }))
    end
    cb(rank.top(hits, limit), docs)
  end)
end

--- lookup_async, waiting for the answer (the editor's lookups: keystroke paths that need a value now).
--- @param cands string[] most specific first
--- @param slugs string[]
--- @param tiers table<string, integer>|nil
--- @param opts { limit?: integer, min_score?: number }|nil
--- @return DevDocsHit[] hits, integer docs
function M.lookup(cands, slugs, tiers, opts)
  return require("devdocs.sync").await(function(done) -- client-only
    M.lookup_async(cands, slugs, tiers, opts, done)
  end)
end

--- @param cmd string[]
--- @param slugs string[]
--- @return string[] cmd with one pages dir per installed slug appended
local function with_dirs(cmd, slugs)
  local out = vim.list_slice(cmd)
  for _, slug in ipairs(slugs) do
    if store.is_installed(slug) then
      out[#out + 1] = paths.pages_dir(slug)
    end
  end
  return out
end

--- Run ripgrep over the pages of `slugs`. Results arrive in `cb` once, sorted
--- by slug priority then page then line. Returns the process so a picker can
--- kill a superseded search.
--- @param query string
--- @param slugs string[] ordered, most relevant first
--- @param opts { max_results?: integer, regex?: boolean, rg?: string, threads?: integer }|nil  threads = 1 runs `rg -j1` (deterministic order for specs)
--- @param cb fun(hits: DevDocsGrepHit[], err: string|nil)
--- @return vim.SystemObj|nil
function M.grep(query, slugs, opts, cb)
  opts = opts or {}
  local cfg = config.get()
  local rg = opts.rg or cfg.search.rg
  if query == "" then
    cb({}, nil)
    return nil
  end
  if vim.fn.executable(rg) ~= 1 then
    cb({}, ("%s is not installed"):format(rg))
    return nil
  end
  local max_results = opts.max_results or cfg.search.max_results
  local cmd = {
    rg,
    "--json",
    "--smart-case",
    "--max-count",
    "3",
    "--max-columns",
    "240",
    "--max-columns-preview",
    "--no-messages",
    "-g",
    "*.md",
  }
  if opts.threads then
    vim.list_extend(cmd, { "-j", tostring(opts.threads) })
  end
  if not opts.regex then
    cmd[#cmd + 1] = "--fixed-strings"
  end
  cmd[#cmd + 1] = "-e"
  cmd[#cmd + 1] = query
  local n = #cmd
  cmd = with_dirs(cmd, slugs)
  if #cmd == n then
    cb({}, "none of the requested docs is installed")
    return nil
  end
  local priority = {}
  for i, slug in ipairs(slugs) do
    priority[slug] = i
  end
  local hits, count, buffer = {}, 0, ""
  local proc
  local function consume(line)
    if count >= max_results then
      return
    end
    local ok, ev = pcall(vim.json.decode, line)
    if not ok or type(ev) ~= "table" or ev.type ~= "match" then
      return
    end
    local d = ev.data
    local file = d.path and d.path.text
    if not file then
      return
    end
    local slug, page = paths.page_from_file(file)
    if not slug or not page then
      return
    end
    local sub = d.submatches and d.submatches[1]
    count = count + 1
    hits[count] = {
      slug = slug,
      page = page,
      line = d.line_number,
      col = sub and (sub.start + 1) or 1,
      text = vim.trim((d.lines and d.lines.text or ""):gsub("\n", "")),
      priority = priority[slug] or #slugs + 1,
    }
  end
  local done = false
  proc = vim.system(cmd, {
    text = true,
    stdout = function(_, data)
      -- Past max_results every further line is dropped, so stop ripgrep instead of reading what it
      -- would print for the rest of the docs (a common word is hundreds of MB of JSON events).
      if not data or done then
        return
      end
      buffer = buffer .. data
      local pos = 1
      while true do
        local nl = buffer:find("\n", pos, true)
        if not nl then
          break
        end
        consume(buffer:sub(pos, nl - 1))
        pos = nl + 1
        if count >= max_results then
          done, buffer = true, ""
          if proc then
            proc:kill "sigterm"
          end
          return
        end
      end
      buffer = buffer:sub(pos)
    end,
  }, function(res)
    if buffer ~= "" then
      consume(buffer)
    end
    vim.schedule(function()
      -- rg exits 1 when nothing matched, 2 on error (partial results still valid)
      local err
      if res.code == 2 and #hits == 0 then
        err = vim.trim(res.stderr or "")
        err = err ~= "" and err or "ripgrep failed"
      end
      table.sort(hits, function(a, b)
        if a.priority ~= b.priority then
          return a.priority < b.priority
        end
        if a.page ~= b.page then
          return a.page < b.page
        end
        return a.line < b.line
      end)
      cb(hits, err)
    end)
  end)
  return proc
end

return M
