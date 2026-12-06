import { describe, expect, test } from "bun:test";
import { existsSync, readFileSync } from "node:fs";
import { back, canBack, canForward, entryIndex, forward, neighbour, type Page, PAGE_KEYS, panes, start, textWidth, visit } from "./viewer_model.ts";

const page = (path: string): Page => ({ slug: "d", path, title: path, md: `# ${path}` });
const entries = ["a", "b#x", "b#y", "c"].map((path) => ({ path, name: path }));

describe("trail", () => {
  test("visit, back and forward keep the page and where it was scrolled", () => {
    let t = start(page("a"));
    t = visit(t, page("b"), 7);
    t = visit(t, page("c"), 3);
    expect([canBack(t), canForward(t)]).toEqual([true, false]);
    t = back(t, 0);
    expect(t.present.page.path).toBe("b");
    expect(t.present.scroll).toBe(3);
    expect(canForward(t)).toBe(true);
    t = forward(t, 5);
    expect(t.present.page.path).toBe("c");
    t = back(back(t, 0), 0);
    expect(t.present.page.path).toBe("a");
    expect(t.present.scroll).toBe(7);
    expect(canBack(t)).toBe(false);
  });

  test("a new visit drops what was ahead", () => {
    let t = visit(start(page("a")), page("b"), 0);
    t = back(t, 0);
    t = visit(t, page("c"), 0);
    expect(canForward(t)).toBe(false);
  });

  test("back and forward at the ends change nothing", () => {
    const t = start(page("a"));
    expect(back(t, 1)).toBe(t);
    expect(forward(t, 1)).toBe(t);
  });
});

describe("entries", () => {
  test("a path is its entry, or the first entry on its page", () => {
    expect(entryIndex(entries, "b#y")).toBe(2);
    expect(entryIndex(entries, "b")).toBe(1);
    expect(entryIndex(entries, "zzz")).toBe(-1);
  });

  test("] and [ step through the list and stop at its ends", () => {
    expect(neighbour(entries, "a", 1)).toBe(1);
    expect(neighbour(entries, "b#y", 1)).toBe(3);
    expect(neighbour(entries, "c", 1)).toBeUndefined();
    expect(neighbour(entries, "a", -1)).toBeUndefined();
    expect(neighbour(entries, "c", -1)).toBe(2);
  });

  test("from a page that is no entry, ] starts at the top", () => {
    expect(neighbour(entries, "elsewhere", 1)).toBe(0);
    expect(neighbour(entries, "elsewhere", -1)).toBeUndefined();
  });
});

describe("panes", () => {
  test("a wide window shows both, the index on the left", () => {
    const p = panes({ w: 100, h: 20 }, "page");
    expect(p.tree && p.page).toBe(true);
    expect(p.treeW + 1 + p.pageW).toBe(100);
  });

  test("a narrow one shows the focused pane alone", () => {
    expect(panes({ w: 60, h: 20 }, "page")).toEqual({ tree: false, page: true, treeW: 0, pageW: 60 });
    expect(panes({ w: 60, h: 20 }, "index")).toEqual({ tree: true, page: false, treeW: 60, pageW: 0 });
  });

  test("code blocks get the page width less padding", () => {
    expect(textWidth(60)).toBe(56);
    expect(textWidth(5)).toBe(10);
  });
});

describe("page keys", () => {
  test("cover every printable ascii key once, plus the named ones", () => {
    expect(new Set(PAGE_KEYS).size).toBe(PAGE_KEYS.length);
    for (const k of ["j", "k", "/", "n", "N", "G", "g", "H", "L", "q", "1", "0", "space", "return", "C-d"]) expect(PAGE_KEYS).toContain(k);
    expect(PAGE_KEYS).not.toContain(" ");
  });
});

describe("page keys against the core", () => {
  const core = process.env.OPENTUI_DIR ?? `${process.env.HOME}/dev/hosua/nvim/submodules/opentui.nvim`;
  const lib = `${core}/ts/src/lib`;
  const have = existsSync(`${lib}/mdview.tsx`) && existsSync(`${lib}/nav.ts`);

  test.skipIf(!have)("every key MdView or its nav binds is silenced by PAGE_KEYS", () => {
    const bound = new Set<string>();
    const nav = readFileSync(`${lib}/nav.ts`, "utf8");
    for (const m of nav.matchAll(/case "([^"]+)":/g)) bound.add(m[1] as string);
    const md = readFileSync(`${lib}/mdview.tsx`, "utf8");
    for (const m of md.matchAll(/key === "([^"]+)"/g)) bound.add(m[1] as string);
    // a count is any digit; the nav's own regex for it
    for (const d of "0123456789") bound.add(d);
    expect(bound.size).toBeGreaterThan(15);
    const missing = [...bound].filter((k) => !PAGE_KEYS.includes(k));
    expect(missing).toEqual([]);
  });
});
