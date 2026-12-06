--- Example and output side by side (design/docs/12-docs-format.md, "Viewer"): the pages of a local
--- API doc carry examples as a code block followed by an `output` block. Per pair:
---
---   * both fit the width        -> one block, example on the left, output on the right;
---   * they do not fit           -> the output is hidden, and `o output` in the legend reveals it
---                                  stacked under the example (`show_output`).
---
--- Pure text to text: the viewer asks Lua for a page at its width and shows the markdown it gets.
--- Pages without `output` blocks, and every other block, pass through untouched.
local M = {}

M.SEPARATOR = " │ "

--- @class DevDocsFenced
--- @field first integer  line of the opening fence
--- @field last integer   line of the closing fence (the last line when it never closes)
--- @field info string    what follows the fence characters: "lua value", "output"
--- @field lines string[] the lines between the fences

--- Every fenced block of the markdown, in order.
--- @param lines string[]
--- @return DevDocsFenced[]
function M.fences(lines)
  local out, i = {}, 1
  while i <= #lines do
    local indent, fence, info = lines[i]:match "^(%s*)(`+)%s*(.-)%s*$"
    if not fence or #fence < 3 or #indent > 3 then
      indent, fence, info = lines[i]:match "^(%s*)(~+)%s*(.-)%s*$"
    end
    if fence and #fence >= 3 and #indent <= 3 and not (fence:sub(1, 1) == "`" and info:find("`", 1, true)) then
      local block = { first = i, info = info, lines = {} }
      local j = i + 1
      while j <= #lines do
        local close = lines[j]:match "^%s*([`~]+)%s*$"
        if close and close:sub(1, 1) == fence:sub(1, 1) and #close >= #fence then
          break
        end
        block.lines[#block.lines + 1] = lines[j]
        j = j + 1
      end
      block.last = math.min(j, #lines)
      out[#out + 1] = block
      i = j + 1
    else
      i = i + 1
    end
  end
  return out
end

local function is_output(block)
  return block.info == "output" or block.info:match "^output%s" ~= nil
end

--- The `{ example, output }` blocks that follow each other with only blank lines between.
--- @param lines string[]
--- @return { example: DevDocsFenced, output: DevDocsFenced }[]
function M.pairs(lines)
  local blocks, out = M.fences(lines), {}
  for k = 1, #blocks - 1 do
    local a, b = blocks[k], blocks[k + 1]
    if not is_output(a) and is_output(b) then
      local gap = true
      for l = a.last + 1, b.first - 1 do
        if lines[l]:match "%S" then
          gap = false
        end
      end
      if gap then
        out[#out + 1] = { example = a, output = b }
      end
    end
  end
  return out
end

local function width_of(lines)
  local w = 0
  for _, l in ipairs(lines) do
    w = math.max(w, vim.fn.strdisplaywidth(l))
  end
  return w
end

--- Two blocks as one text block: `left` padded to its widest line, a rule, then `right`.
--- @param left string[]
--- @param right string[]
--- @return string[]
function M.columns(left, right)
  local lw, out = width_of(left), {}
  for i = 1, math.max(#left, #right) do
    local l = left[i] or ""
    out[i] = l .. (" "):rep(lw - vim.fn.strdisplaywidth(l)) .. M.SEPARATOR .. (right[i] or "")
  end
  return out
end

--- @class DevDocsLayout
--- @field content string   the markdown to show
--- @field side integer     pairs drawn side by side
--- @field hidden integer   pairs whose output is not shown (`o output` reveals it)
--- @field stacked integer  pairs whose output sits under the example

--- Lay the pairs of a page out for `width` cells.
--- @param md string
--- @param opts { width: integer, show_output: boolean|nil }
--- @return DevDocsLayout
function M.apply(md, opts)
  local lines = vim.split(md, "\n", { plain = true })
  local res = { side = 0, hidden = 0, stacked = 0 }
  local found = M.pairs(lines)
  if #found == 0 then
    res.content = md
    return res
  end
  -- first line of an example -> what replaces lines first..last of the output
  local replace = {}
  for _, p in ipairs(found) do
    local ex, ou = p.example, p.output
    local fits = width_of(ex.lines) + vim.fn.strdisplaywidth(M.SEPARATOR) + width_of(ou.lines) <= opts.width
    if fits then
      res.side = res.side + 1
      replace[ex.first] = {
        upto = ou.last,
        text = vim.list_extend({ "```text" }, vim.list_extend(M.columns(ex.lines, ou.lines), { "```" })),
      }
    elseif opts.show_output then
      res.stacked = res.stacked + 1
    else
      res.hidden = res.hidden + 1
      replace[ou.first] = { upto = ou.last, text = {} }
      -- the blank line before the hidden block goes with it
      local prev = ou.first - 1
      if prev > ex.last and lines[prev] == "" then
        replace[prev] = { upto = prev, text = {} }
      end
    end
  end
  local out, i = {}, 1
  while i <= #lines do
    local r = replace[i]
    if r then
      vim.list_extend(out, r.text)
      i = r.upto + 1
    else
      out[#out + 1] = lines[i]
      i = i + 1
    end
  end
  res.content = table.concat(out, "\n")
  return res
end

return M
