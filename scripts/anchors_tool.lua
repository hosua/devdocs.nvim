-- Worker for big anchors.json files (runs in a child process, never in the editor or the service):
--
--   nvim --headless -u NONE -l scripts/anchors_tool.lua build <anchors.json> <anchors.idx>
--   nvim --headless -u NONE -l scripts/anchors_tool.lua page  <anchors.json> <page>
--
-- build writes anchors.idx atomically; page prints the page's anchors as one JSON object.
local this = debug.getinfo(1, "S").source:gsub("^@", "")
vim.opt.runtimepath:prepend(vim.fn.fnamemodify(this, ":p:h:h"))

local store = require "devdocs.store"
local mode, file, arg3 = arg[1], arg[2], arg[3]

local function fail(msg)
  io.stderr:write(msg .. "\n")
  os.exit(1)
end

if not mode or not file or not arg3 then
  fail "usage: anchors_tool.lua build <anchors.json> <anchors.idx> | page <anchors.json> <page>"
end
local raw = store.read_file(file)
if not raw then
  fail("cannot read " .. file)
end
if mode == "build" then
  local st = vim.uv.fs_stat(file)
  local text = require("devdocs.anchors_idx").build(raw, st.size, st.mtime.sec)
  local ok, err = store.write_file(arg3, text)
  if not ok then
    fail(tostring(err))
  end
elseif mode == "page" then
  io.stdout:write(vim.json.encode(store.slice_page(raw, arg3) or vim.empty_dict()))
else
  fail("unknown mode " .. tostring(mode))
end
os.exit(0)
