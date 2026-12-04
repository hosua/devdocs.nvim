--- Measure the first in-process lookup without opening a window or using the user's docs.
--- From the checkout: nvim --headless -u NONE -i NONE -l scripts/bench_memory.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.runtimepath:prepend(root)
local data = vim.fn.tempname()
local doc = data .. "/docs/fixture"
vim.fn.mkdir(doc, "p")

local function run()
  vim.fn.writefile({ '{"version":1,"slug":"fixture"}' }, doc .. "/meta.json")
  local f = assert(io.open(doc .. "/entries.tsv", "wb"))
  for i = 1, 2048 do
    assert(f:write(("symbol%d\tpage%d\tAPI\n"):format(i, i)))
  end
  assert(f:close())
  collectgarbage "collect"
  local before = assert(vim.uv.resident_set_memory())
  require("devdocs.config").resolve { data_dir = data }
  local sources = require("devdocs.index").sources { "fixture" }
  local hits = require("devdocs.rank").lookup({ "symbol2048" }, sources)
  assert(#hits == 1 and hits[1].entry.path == "page2048")
  local after = assert(vim.uv.resident_set_memory())
  print(
    ("2048 entries, first lookup RSS: before %d KiB, after %d KiB, delta %+d KiB"):format(
      before / 1024,
      after / 1024,
      (after - before) / 1024
    )
  )
end

local ok, err = xpcall(run, debug.traceback)
vim.fn.delete(data, "rf")
assert(ok, err)
