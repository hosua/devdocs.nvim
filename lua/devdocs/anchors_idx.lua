--- anchors.idx: for a big doc, where each page's object sits inside anchors.json, so one page is a ranged
--- read instead of a read of 37 MB. Pure functions over text; the file is written by scripts/anchors_tool.lua
--- (a worker process), atomically, when a page of a big doc is first asked for.
---
--- Format (text, one record per line):
---   devdocs-anchors-idx 1 <size of anchors.json> <mtime seconds>
---   <page as JSON string, the way anchors.json has it> TAB <offset, 0-based> TAB <length>
--- The header ties the idx to the exact anchors.json it was built from; a doc that is reinstalled makes the
--- idx stale and `valid` says so.
local M = {}

M.MAGIC = "devdocs-anchors-idx 1"

--- Index of the `}` (or `]`) that closes the object (or array) opened at `open`, string-aware; nil when the
--- text ends first.
--- @param raw string
--- @param open integer
--- @return integer|nil
local function object_end(raw, open)
  local depth, i = 0, open
  while true do
    local c = raw:find('["{}%[%]]', i)
    if not c then
      return nil
    end
    local b = raw:byte(c)
    if b == 34 then
      local j = c + 1
      while true do
        local q = raw:find('["\\]', j)
        if not q then
          return nil
        end
        if raw:byte(q) == 92 then
          j = q + 2
        else
          j = q + 1
          break
        end
      end
      i = j
    elseif b == 123 or b == 91 then
      depth = depth + 1
      i = c + 1
    else
      depth = depth - 1
      if depth == 0 then
        return c
      end
      i = c + 1
    end
  end
end

--- End (index after the closing quote) of the JSON string that starts at `open`.
local function string_end(raw, open)
  local j = open + 1
  while true do
    local q = raw:find('["\\]', j)
    if not q then
      return nil
    end
    if raw:byte(q) == 92 then
      j = q + 2
    else
      return q + 1
    end
  end
end

--- The idx text of an anchors.json given as text.
--- @param raw string
--- @param size integer bytes of the file
--- @param mtime integer seconds
--- @return string idx
function M.build(raw, size, mtime)
  local out = { ("%s %d %d"):format(M.MAGIC, size, mtime) }
  local _, open = raw:find('"pages":{', 1, true)
  if not open then
    return table.concat(out, "\n") .. "\n"
  end
  local pos = open + 1
  while true do
    local c = raw:byte(pos)
    if c == 44 then
      pos = pos + 1 -- ","
    elseif c ~= 34 then
      break -- "}" (end of pages) or anything unexpected
    end
    local kend = string_end(raw, pos)
    local open_byte = kend and raw:byte(kend) == 58 and raw:byte(kend + 1)
    if open_byte ~= 123 and open_byte ~= 91 then
      break
    end
    local vend = object_end(raw, kend + 1)
    if not vend then
      break
    end
    -- a page without anchors is written as `[]` (an empty Lua table): it has no object to list
    if open_byte == 123 then
      out[#out + 1] = ("%s\t%d\t%d"):format(raw:sub(pos, kend - 1), kend, vend - kend) -- 0-based offset of "{"
    end
    pos = vend + 1
  end
  return table.concat(out, "\n") .. "\n"
end

--- Is `text` an idx of the anchors.json whose stat is `st`?
--- @param text string
--- @param st { size: integer, mtime: { sec: integer } }
--- @return boolean
function M.valid(text, st)
  return vim.startswith(text, ("%s %d %d\n"):format(M.MAGIC, st.size, st.mtime.sec))
end

--- Byte range of a page's object: 0-based offset and length, nil when the page is not listed.
--- @param text string
--- @param page string
--- @return integer|nil offset, integer|nil length
function M.find(text, page)
  local needle = "\n" .. vim.json.encode(page) .. "\t"
  local at = text:find(needle, 1, true)
  if not at then
    return nil
  end
  local off, len = text:match("^(%d+)\t(%d+)", at + #needle)
  return tonumber(off), tonumber(len)
end

return M
