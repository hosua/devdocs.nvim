// bun test opentui/   (pure: no renderer)
import { describe, expect, test } from "bun:test";
import { columns, fences, layout, PAIR, pairs, parsePair } from "./layout.ts";

const PAGE = [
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
].join("\n");

describe("layout", () => {
  test("finds fenced blocks, tildes and info strings included", () => {
    const f = fences("```lua value\na\n```\n~~~\nb\n~~~\n".split("\n"));
    expect(f.length).toBe(2);
    expect(f[0]?.info).toBe("lua value");
    expect(f[0]?.lines).toEqual(["a"]);
    expect(f[1]?.lines).toEqual(["b"]);
  });

  test("a longer opener is not closed by a shorter fence inside it", () => {
    const f = fences(["````md", "```lua", "x", "```", "````"]);
    expect(f.length).toBe(1);
    expect(f[0]?.lines).toEqual(["```lua", "x", "```"]);
  });

  test("pairs a block with the output right after it, and only that", () => {
    const p = pairs(PAGE.split("\n"));
    expect(p.length).toBe(2);
    expect(p[0]?.example.info).toBe("lua value");
    expect(p[1]?.output.info).toBe("output");
  });

  test("a pair that fits goes side by side; the one that does not is hidden and counted", () => {
    const r = layout(PAGE, { width: 30 });
    expect([r.side, r.hidden, r.stacked]).toEqual([1, 1, 0]);
    expect(r.content).toContain("```text\nreturn 1 │ 1\n```");
    expect(r.content).not.toContain("{ 'a', 'b' }");
    expect(r.content).toContain("local long");
    expect(r.content).toContain("text between");
    expect(r.content).toContain("```sh\nnot an example\n```");
  });

  test("showOutput stacks the hidden output under its example", () => {
    const r = layout(PAGE, { width: 30, showOutput: true });
    expect([r.side, r.hidden, r.stacked]).toEqual([1, 0, 1]);
    expect(r.content).toContain("```output\n{ 'a', 'b' }\n```");
  });

  test("a wide window puts every pair side by side", () => {
    const r = layout(PAGE, { width: 200 });
    expect([r.side, r.hidden, r.stacked]).toEqual([2, 0, 0]);
    expect(r.content).toContain("│ { 'a', 'b' }");
  });

  test("pads by display width: box drawing counts its cells", () => {
    expect(columns(["╭──╮", "ab"], ["x", "y", "z"])).toEqual(["╭──╮ │ x", "ab   │ y", "     │ z"]);
  });

  test("a page without output blocks passes through byte for byte", () => {
    const md = "# a\n\n```lua\nx\n```\n\ntext\n";
    const r = layout(md, { width: 10 });
    expect(r.content).toBe(md);
    expect([r.side, r.hidden, r.stacked]).toEqual([0, 0, 0]);
  });

  test("an output block with no example before it is left alone", () => {
    const md = "```lua\nx\n```\n\nprose\n\n```output\norphan\n```\n";
    expect(layout(md, { width: 80 }).content).toBe(md);
  });
});

describe("layout with blocks (the core's renderBlock draws the pair, so the example keeps its colours)", () => {
  test("a pair that fits becomes one block that names the language and where the example ends", () => {
    const r = layout(PAGE, { width: 30, blocks: true });
    expect([r.side, r.hidden, r.stacked]).toEqual([1, 1, 0]);
    expect(r.content).toContain("`````devdocs-pair lua 1\nreturn 1\n1\n`````");
    expect(r.content).not.toContain(" │ ");
  });

  test("the pair does not change what hides or stacks", () => {
    const text = layout(PAGE, { width: 30, showOutput: true });
    const blocks = layout(PAGE, { width: 30, showOutput: true, blocks: true });
    expect([blocks.side, blocks.hidden, blocks.stacked]).toEqual([text.side, text.hidden, text.stacked]);
  });

  test("a block with no language says text; a long info string is cut to its first word", () => {
    expect(layout("```\nx\n```\n\n```output\ny\n```\n", { width: 80, blocks: true }).content).toContain("`````devdocs-pair text 1");
    expect(layout("```tsx frame size=40x7\nx\n```\n\n```output\ny\n```\n", { width: 80, blocks: true }).content).toContain("devdocs-pair tsx 1");
  });
});

describe("parsePair", () => {
  test("splits the code of a pair block into the example and the output", () => {
    expect(parsePair(`${PAIR} lua 2`, "a\nb\nout1\nout2")).toEqual({ lang: "lua", example: ["a", "b"], output: ["out1", "out2"] });
  });

  test("blank lines inside either part are kept; a final newline is not a line", () => {
    expect(parsePair(`${PAIR} lua 3`, "a\n\nb\nx\n\ny\n")).toEqual({ lang: "lua", example: ["a", "", "b"], output: ["x", "", "y"] });
  });

  test("not a pair: another block, or an info string without the count", () => {
    expect(parsePair("lua", "x")).toBeUndefined();
    expect(parsePair(PAIR, "x")).toBeUndefined();
    expect(parsePair(`${PAIR} lua x`, "x")).toBeUndefined();
    expect(parsePair(undefined, "x")).toBeUndefined();
  });
});

