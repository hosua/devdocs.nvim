local layout = require "devdocs.layout"

local PAGE = table.concat({
  "# t",
  "",
  "```lua value",
  "return 1",
  "```",
  "",
  "```output",
  "1",
  "```",
  "",
  "text between",
  "",
  "```lua",
  "local long = 'a fairly long line of example code that will not fit'",
  "```",
  "",
  "```output",
  "{ 'a', 'b' }",
  "```",
  "",
  "```sh",
  "not an example",
  "```",
}, "\n")

describe("layout", function()
  it("finds fenced blocks, tildes and info strings included", function()
    local f = layout.fences(vim.split("```lua value\na\n```\n~~~\nb\n~~~\n", "\n", { plain = true }))
    eq(2, #f)
    eq("lua value", f[1].info)
    eq({ "a" }, f[1].lines)
    eq({ "b" }, f[2].lines)
  end)

  it("a fence of three backticks does not close on a longer opener's inner line", function()
    local f = layout.fences { "````md", "```lua", "x", "```", "````" }
    eq(1, #f)
    eq({ "```lua", "x", "```" }, f[1].lines)
  end)

  it("pairs a block with the output block right after it, and only that", function()
    local lines = vim.split(PAGE, "\n", { plain = true })
    local p = layout.pairs(lines)
    eq(2, #p)
    eq("lua value", p[1].example.info)
    eq("output", p[2].output.info)
  end)

  it("puts a pair that fits side by side, padded to the example's width", function()
    local r = layout.apply(PAGE, { width = 30 })
    eq(1, r.side)
    eq(1, r.hidden)
    ok(r.content:find("```text\nreturn 1 │ 1\n```", 1, true), r.content)
    -- nothing else of the page moved
    ok(r.content:find("text between", 1, true))
    ok(r.content:find("```sh\nnot an example\n```", 1, true))
  end)

  it("hides an output that does not fit and counts it", function()
    local r = layout.apply(PAGE, { width = 30 })
    eq(1, r.hidden)
    ok(not r.content:find("{ 'a', 'b' }", 1, true))
    ok(r.content:find("local long", 1, true))
  end)

  it("show_output stacks the hidden output under its example", function()
    local r = layout.apply(PAGE, { width = 30, show_output = true })
    eq(1, r.side)
    eq(0, r.hidden)
    eq(1, r.stacked)
    ok(r.content:find("```output\n{ 'a', 'b' }\n```", 1, true))
  end)

  it("a wide window puts every pair side by side", function()
    local r = layout.apply(PAGE, { width = 200 })
    eq({ 2, 0, 0 }, { r.side, r.hidden, r.stacked })
    ok(r.content:find("│ { 'a', 'b' }", 1, true))
  end)

  it("pads by display width: wide glyphs and box drawing count their cells", function()
    local out = layout.columns({ "╭──╮", "ab" }, { "x", "y", "z" })
    eq({ "╭──╮ │ x", "ab   │ y", "     │ z" }, out)
  end)

  it("a page without output blocks passes through byte for byte", function()
    local md = "# a\n\n```lua\nx\n```\n\ntext\n"
    local r = layout.apply(md, { width = 10 })
    eq(md, r.content)
    eq({ 0, 0, 0 }, { r.side, r.hidden, r.stacked })
  end)

  it("a code block that only looks like an example (no output after it) is untouched", function()
    local md = "```lua\nx\n```\n\nprose\n\n```output\norphan\n```\n"
    eq(md, layout.apply(md, { width = 80 }).content)
  end)
end)
