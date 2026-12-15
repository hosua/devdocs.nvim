--- Two tiny docs as a file:// "CDN" plus the docs.json that lists them, so a spec or a live test
--- can install and open real docs with no network and no copy of the owner's data:
---
---   local cdn = dofile("tests/fixtures/cdn.lua").build(dir)   -- from a spec
---   nvim --headless -u NONE -l tests/fixtures/cdn.lua <dir>    -- from a shell script
---
--- Layout of <dir>: docs.json, <slug>.tar.gz and <slug>/{db,index,meta}.json, the three layouts
--- devdocs.install.{manifest_url,tarball_url,doc_url} read. `cdn.config(dir)` is the matching
--- `install` config.
local M = {}

M.DOCS = {
  {
    name = "Alpha",
    slug = "alpha",
    type = "lua",
    version = "",
    release = "1.0",
    mtime = 100,
    db_size = 2048,
    pages = {
      index = '<h1 id="top">Alpha manual</h1><p>Alpha greets people.</p>'
        .. '<h2 id="greet">greet(name)</h2><p>Returns a greeting for <code>name</code>.</p>'
        .. '<pre data-language="lua">print(greet("ann"))</pre>',
      ["lib/text"] = '<h1 id="top">text</h1><p>Text helpers.</p>'
        .. '<h2 id="parse">parse(s)</h2><p>Splits <code>s</code> into words.</p>',
    },
    entries = {
      { name = "greet(name)", path = "index#greet", type = "API" },
      { name = "parse(s)", path = "lib/text#parse", type = "API" },
    },
  },
  {
    name = "Beta",
    slug = "beta~2",
    type = "lua",
    version = "2",
    release = "2.1",
    mtime = 200,
    db_size = 4096,
    pages = {
      index = '<h1 id="top">Beta manual</h1><p>Beta draws widgets.</p>'
        .. '<h2 id="greet">greet</h2><p>Beta greeting banner.</p>'
        .. '<h2 id="widget">Widget</h2><p>A Beta widget has a title.</p>',
    },
    entries = {
      { name = "greet", path = "index#greet", type = "API" },
      { name = "Widget", path = "index#widget", type = "Class" },
    },
  },
}

local function write(file, content)
  vim.fn.mkdir(vim.fs.dirname(file), "p")
  assert(vim.fn.writefile(vim.split(content, "\n", { plain = true }), file) == 0)
end

--- @param dir string an existing or new directory
--- @return table the manifest (list of docs)
function M.build(dir)
  local manifest = {}
  for _, d in ipairs(M.DOCS) do
    local meta = {
      name = d.name,
      slug = d.slug,
      type = d.type,
      version = d.version,
      release = d.release,
      mtime = d.mtime,
      db_size = d.db_size,
    }
    local types = {}
    for _, e in ipairs(d.entries) do
      types[e.type] = (types[e.type] or 0) + 1
    end
    local type_list = {}
    for name, count in pairs(types) do
      type_list[#type_list + 1] = { name = name, count = count, slug = name:lower() }
    end
    table.sort(type_list, function(a, b)
      return a.name < b.name
    end)
    local out = dir .. "/" .. d.slug
    write(out .. "/db.json", vim.json.encode(d.pages))
    write(out .. "/index.json", vim.json.encode { entries = d.entries, types = type_list })
    write(out .. "/meta.json", vim.json.encode(meta))
    local res = vim.system({ "tar", "-czf", dir .. "/" .. d.slug .. ".tar.gz", "-C", out, "." }):wait()
    assert(res.code == 0, res.stderr)
    manifest[#manifest + 1] = meta
  end
  write(dir .. "/docs.json", vim.json.encode(manifest))
  return manifest
end

--- The `install` table for `devdocs.config.resolve` that reads from `dir`.
--- @param dir string
--- @return table
function M.config(dir)
  return {
    manifest_url = "file://" .. dir .. "/docs.json",
    tarball_url = "file://" .. dir .. "/{slug}.tar.gz",
    doc_url = "file://" .. dir .. "/{slug}/{file}",
    max_jobs = 1,
  }
end

if arg and arg[1] and arg[0] and arg[0]:match "cdn%.lua$" then
  M.build(arg[1])
end

return M
