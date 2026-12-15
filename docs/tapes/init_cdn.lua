-- Editor for the core-window tapes (manager, search, glossary): this checkout, popup.nvim and
-- opentui.nvim from $POPUP_DIR / $OPENTUI_DIR (and $PLENARY_DIR), plus a file:// "CDN" of six tiny
-- docs built from tests/fixtures/cdn.lua into $DEVDOCS_DATA/cdn. Nothing is downloaded, nothing
-- of the owner's data dir is read.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:gsub("^@", ""), ":p:h:h:h")
vim.opt.runtimepath:prepend(root)
vim.opt.runtimepath:append(assert(os.getenv "POPUP_DIR", "POPUP_DIR is not set"))
vim.opt.runtimepath:append(assert(os.getenv "OPENTUI_DIR", "OPENTUI_DIR is not set"))
if os.getenv "PLENARY_DIR" then
  vim.opt.runtimepath:append(os.getenv "PLENARY_DIR")
end
vim.o.termguicolors = true
vim.o.winborder = "rounded"
local data = assert(os.getenv "DEVDOCS_DATA", "DEVDOCS_DATA is not set")
local cdn = dofile(root .. "/tests/fixtures/cdn.lua")
local function extra(name, slug, version, text)
  return {
    name = name,
    slug = slug,
    type = "lua",
    version = version,
    release = version ~= "" and version .. ".0" or "1.0",
    mtime = 300,
    db_size = 3072,
    pages = {
      index = '<h1 id="top">'
        .. name
        .. " manual</h1><p>"
        .. text
        .. '</p><h2 id="greet">greet</h2><p>'
        .. text
        .. "</p>",
    },
    entries = { { name = "greet", path = "index#greet", type = "API" } },
  }
end
vim.list_extend(cdn.DOCS, {
  extra("Gamma", "gamma", "", "Gamma parses text."),
  extra("Delta", "delta~3", "3", "Delta draws charts."),
  extra("Epsilon", "epsilon", "", "Epsilon greets servers."),
  extra("Zeta", "zeta", "", "Zeta schedules jobs."),
})
for i, d in ipairs(cdn.DOCS) do
  d.mtime = 1790000000 - i * 2500000 -- plausible release dates in the Released column
end
cdn.build(data .. "/cdn")
require("devdocs").setup {
  data_dir = data .. "/data",
  notify = false,
  install_as_needed = false,
  import = { import_only = true },
  list = { release_dates = false },
  install = cdn.config(data .. "/cdn"),
}
