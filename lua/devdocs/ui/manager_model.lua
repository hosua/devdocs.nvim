--- The docs manager (`<leader>dl`) as a `ui.table`: pure functions from the data (manifest, what is
--- installed, running jobs, the docs this project suggests, release dates) to rows, the keys, and
--- what a key acts on. ui/manager.lua opens the window and runs the effects.
local manifest = require "devdocs.manifest"
local model = require "devdocs.ui.model"
local render = require "devdocs.ui.render"

local M = {}

--- @type table[]
M.COLUMNS = {
  { id = "name", title = "Doc", fill = true },
  { id = "version", title = "Version", width = 17 },
  { id = "size", title = "Size", width = 8, align = "right" },
  { id = "released", title = "Released", width = 11 },
  { id = "state", title = "State", width = 28 },
}

--- Keys of the window. `d` carries its own confirmation (it names every marked doc and the disk it
--- frees), so the core's one-row confirm is off for it.
--- @return table[]
function M.keys()
  return {
    { key = "i", desc = "install", action = "install", priority = 2 },
    { key = "u", desc = "update", action = "update", priority = 2 },
    { key = "d", desc = "remove", action = "remove", priority = 2, danger = true, confirm = false },
    { key = "a", desc = "install-project", action = "project", priority = 3 },
    { key = "r", desc = "re-detect", action = "refresh", priority = 3 },
    { key = "U", desc = "update all", action = "update_all", priority = 5 },
    { key = "e", desc = "enable/disable", action = "toggle", priority = 6 },
    { key = "o", desc = "browser", action = "browser", priority = 5 },
  }
end

--- The sort order of the states: what needs attention first.
local STATE_RANK = {
  installing = 1,
  error = 2,
  outdated = 3,
  installed = 4,
  disabled = 5,
  suggested = 6,
  available = 7,
}

local STATE_HL = {
  installing = "info",
  error = "danger",
  outdated = "warn",
  installed = "ok",
  disabled = "dim",
  suggested = "key",
}

--- "installing 62%", "update available", "not installed · suggested", …
--- @param state string a model.status value, or "suggested"
--- @param job DevDocsJob|nil
--- @return string
function M.state_text(state, job)
  if state == "installing" then
    if job and job.stage == "queued" then
      return "queued"
    end
    return ("installing %d%%"):format(math.floor(((job and job.progress) or 0) * 100))
  elseif state == "error" then
    -- the first clause only ("already installing"): the toast carries the whole message
    local why = job and job.err or ""
    if job and job.slug then
      why = why:gsub(vim.pesc(job.slug), "")
    end
    why = vim.trim((why:gsub("%s*%(.*$", ""):gsub("%s+", " ")))
    return why ~= "" and ("failed: " .. why) or "failed"
  elseif state == "outdated" then
    return "update available"
  elseif state == "installed" then
    return "installed"
  elseif state == "disabled" then
    return "disabled"
  elseif state == "suggested" then
    return "not installed · suggested"
  end
  return ""
end

--- "3.12", "3.12.1 → 3.12.3" when an update is waiting, "current 22.2" for the rolling slug.
local function version_text(doc, meta, status)
  local v = doc.version or ""
  if v == "" then
    local release = doc.release or ""
    if release == "" and meta then
      release = meta.release or ""
    end
    v = release ~= "" and ("current " .. release) or "current"
  end
  if status == "outdated" and meta and (meta.release or "") ~= "" and (doc.release or "") ~= (meta.release or "") then
    return ("%s → %s"):format(meta.release, doc.release or "?")
  end
  return v
end

local function released_text(slug, doc, dates)
  local known = (dates or {})[slug]
  if known and known.date then
    return (known.exact and "" or "≈") .. known.date
  end
  local mtime = doc.mtime or 0
  if mtime > 0 then
    return "≈" .. os.date("!%Y-%m-%d", mtime)
  end
  return ""
end

--- A sortable version string: numbers padded, so "3.9" sorts before "3.12".
local function version_key(v)
  local out = {}
  for n in tostring(v):gmatch "%d+" do
    out[#out + 1] = ("%06d"):format(tonumber(n))
  end
  return table.concat(out, ".")
end

--- The doc of a slug the manifest does not list (installed from an older manifest).
local function synthetic(slug, meta)
  return {
    slug = slug,
    name = meta.name or slug,
    version = meta.doc_version or (slug:match "~(.+)$" or ""),
    release = meta.release or "",
    db_size = meta.db_size or 0,
    mtime = meta.mtime or 0,
  }
end

--- One table row per doc: every doc the manifest lists, plus installed docs and running jobs it does
--- not list. Installed and busy docs first, then the ones this project suggests, then the rest;
--- inside a group by name, newest version first.
--- @param data { docs: table[], installed: table<string, table>, jobs: table<string, table>, disabled: table<string, boolean>, suggested: table<string, boolean>, release_dates: table<string, table> }
--- @return table[] rows
function M.rows(data)
  local by_slug = manifest.by_slug(data.docs or {})
  local slugs, seen = {}, {}
  local function add(slug)
    if not seen[slug] then
      seen[slug] = true
      slugs[#slugs + 1] = slug
    end
  end
  for _, d in ipairs(data.docs or {}) do
    add(d.slug)
  end
  for slug in pairs(data.installed or {}) do
    add(slug)
  end
  for slug, job in pairs(data.jobs or {}) do
    -- a finished job of a doc nobody lists or has installed (it was removed since) is not a row
    if job.stage ~= "done" then
      add(slug)
    end
  end
  local out = {}
  for _, slug in ipairs(slugs) do
    local meta = (data.installed or {})[slug]
    local doc = by_slug[slug] or synthetic(slug, type(meta) == "table" and meta or {})
    local status = model.status({
      jobs = data.jobs or {},
      installed = data.installed or {},
      disabled = data.disabled or {},
    }, slug, by_slug[slug])
    if status == "available" and (data.suggested or {})[slug] then
      status = "suggested"
    end
    local job = (data.jobs or {})[slug]
    local size = (type(meta) == "table" and meta.db_size) or doc.db_size
    out[#out + 1] = {
      id = slug,
      cells = {
        name = doc.name or slug,
        version = version_text(doc, type(meta) == "table" and meta or nil, status),
        size = render.size(size),
        released = released_text(slug, doc, data.release_dates),
        state = M.state_text(status, job),
      },
      hl = STATE_HL[status],
      sort = {
        name = (doc.name or slug):lower(),
        version = version_key(doc.version ~= "" and doc.version or doc.release or ""),
        size = size or 0,
        released = released_text(slug, doc, data.release_dates):gsub("≈", ""),
        state = STATE_RANK[status] or 9,
      },
      kind = status,
      data = { slug = slug, status = status, doc = doc, rank = STATE_RANK[status] or 9 },
    }
  end
  table.sort(out, function(a, b)
    local ga = a.data.rank <= 5 and 1 or (a.data.rank == 6 and 2 or 3)
    local gb = b.data.rank <= 5 and 1 or (b.data.rank == 6 and 2 or 3)
    if ga ~= gb then
      return ga < gb
    end
    if a.sort.name ~= b.sort.name then
      return a.sort.name < b.sort.name
    end
    local c = manifest.compare_versions(a.data.doc.version or "", b.data.doc.version or "")
    if c ~= 0 then
      return c > 0
    end
    return a.id < b.id
  end)
  return out
end

--- The slugs a key acts on: the marked rows when any are marked, else the row under the cursor.
--- @param ctx { row: table|nil, marked: string[]|nil }
--- @return string[]
function M.targets(ctx)
  if ctx.marked and #ctx.marked > 0 then
    return vim.deepcopy(ctx.marked)
  end
  if ctx.row and ctx.row.id then
    return { ctx.row.id }
  end
  return {}
end

--- Split slugs by what a key can do with them.
--- @param slugs string[]
--- @param data { installed: table<string, table>, jobs: table<string, table> }
--- @return { installed: string[], missing: string[], busy: string[] }
function M.split(slugs, data)
  local out = { installed = {}, missing = {}, busy = {} }
  for _, slug in ipairs(slugs) do
    local job = (data.jobs or {})[slug]
    if job and job.stage ~= "done" and job.stage ~= "error" then
      out.busy[#out.busy + 1] = slug
    elseif (data.installed or {})[slug] then
      out.installed[#out.installed + 1] = slug
    else
      out.missing[#out.missing + 1] = slug
    end
  end
  return out
end

--- The line `h:busy` shows while installs run, or nil when none does.
--- @param jobs table<string, table>
--- @return string|nil
function M.busy_text(jobs)
  local running, queued = {}, 0
  for _, j in pairs(jobs or {}) do
    if j.stage == "queued" then
      queued = queued + 1
    elseif j.stage ~= "done" and j.stage ~= "error" then
      running[#running + 1] = j
    end
  end
  table.sort(running, function(a, b)
    return a.slug < b.slug
  end)
  if #running == 0 and queued == 0 then
    return nil
  end
  local parts = {}
  for _, j in ipairs(running) do
    parts[#parts + 1] = ("%s %s %d%%"):format(j.slug, j.stage, math.floor((j.progress or 0) * 100))
  end
  if queued > 0 then
    parts[#parts + 1] = ("%d queued"):format(queued)
  end
  return "Installing: " .. table.concat(parts, ", ")
end

return M
