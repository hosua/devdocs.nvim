import { describe, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { buildDoc, type DocWire, type EntryList, typeNames } from "./doc_index.ts";
import { entryIndex, neighbour } from "./viewer_model.ts";

const fixtures = join(import.meta.dir, "..", "tests", "fixtures", "doc_index");
const pathsOf = (e: EntryList): string[] => Array.from({ length: e.length }, (_, i) => e.path(i));

interface Case {
  slug: string;
  open?: string;
  tree: unknown;
  paths: string[];
}

describe("buildDoc reads the files like the glossary's tree (tests/fixtures/doc_index/cases.json)", () => {
  // cases.json is written by tests/spec/memory_spec.lua from glossary.build: Lua's tree is the reference
  const cases: Case[] = JSON.parse(readFileSync(join(fixtures, "cases.json"), "utf8"));
  for (const c of cases) {
    test(`${c.slug} open at ${c.open ?? "nothing"}`, () => {
      const doc = buildDoc({
        slug: c.slug,
        name: c.slug,
        source: { entries: join(fixtures, c.slug, "entries.tsv"), meta: join(fixtures, c.slug, "meta.json"), open: c.open },
      });
      expect(JSON.parse(JSON.stringify(doc.tree))).toEqual(c.tree as never);
      expect(pathsOf(doc.entries)).toEqual(c.paths);
    });
  }
});

describe("buildDoc", () => {
  const wire = (tsv: string, extra: object = {}): DocWire => ({ slug: "d", name: "D", source: { tsv, ...extra } });

  test("a doc handed over whole is used as it is (frame tests)", () => {
    const doc = buildDoc({ slug: "d", name: "D", tree: [{ id: "e0", label: "x" }], entries: [{ path: "x", name: "x" }] });
    expect(doc.tree).toEqual([{ id: "e0", label: "x" }]);
    expect(pathsOf(doc.entries)).toEqual(["x"]);
  });

  test("a missing or broken file is an empty index, not a crash", () => {
    const doc = buildDoc({ slug: "d", name: "D", source: { entries: join(fixtures, "nope.tsv"), meta: join(fixtures, "nope.json") } });
    expect(doc.tree).toEqual([]);
    expect(doc.entries.length).toBe(0);
    expect(typeNames("{not json")).toEqual([]);
    expect(typeNames('{"types":[{"name":"A"},{"x":1},5]}')).toEqual(["A", "", ""]);
  });

  test("a tab in the type stays in it, a line without a tab is not an entry, CR stays", () => {
    const doc = buildDoc(wire("a\tp\tT\tU\nnotab\n\nb\tq\tT\tU\n"));
    expect(doc.tree).toEqual([{ id: "e0", label: "a" }, { id: "e1", label: "b" }]);
    expect(pathsOf(doc.entries)).toEqual(["p", "q"]);
  });

  test("types the meta lists come first, in its order, then the others as first seen", () => {
    const doc = buildDoc(wire("x\t1\tZ\ny\t2\tB\nz\t3\tA\n", { types: ["A", "B"] }));
    expect(doc.tree.map((r) => r.label)).toEqual(["A", "B", "Z"]);
    expect(pathsOf(doc.entries)).toEqual(["3", "2", "1"]);
    expect(doc.tree.map((r) => r.id)).toEqual(["g1", "g2", "g3"]);
  });

  test("more entries than the first buffers hold", () => {
    const lines: string[] = [];
    for (let i = 0; i < 5000; i++) lines.push(`n${i}\tp/${i}\t${i % 3 === 0 ? "" : `T${i % 3}`}`);
    const doc = buildDoc(wire(lines.join("\n"), { open: "p/4999" }));
    expect(doc.entries.length).toBe(5000);
    expect(doc.tree.map((r) => [r.label, r.hint, r.expanded])).toEqual([
      ["T1", "1667", true],
      ["T2", "1666", undefined],
      ["Other", "1667", undefined],
    ]);
    const first = doc.tree[0]?.children?.[0];
    expect(first).toEqual({ id: "e0", label: "n1" });
    expect(doc.entries.path(0)).toBe("p/1");
    expect(doc.entries.path(4999)).toBe("p/4998");
    // every entry is listed once
    expect(new Set(pathsOf(doc.entries)).size).toBe(5000);
  });

  test("the entry list answers entryIndex and neighbour like the objects did", () => {
    const doc = buildDoc(wire("a\ta\tT\nb\tb#x\tT\nc\tb#y\tT\nd\td\tT\n"));
    expect(entryIndex(doc.entries, "b#y")).toBe(2);
    expect(entryIndex(doc.entries, "b#nope")).toBe(1);
    expect(entryIndex(doc.entries, "zz")).toBe(-1);
    expect(neighbour(doc.entries, "b#x", 1)).toBe(2);
    expect(neighbour(doc.entries, "a", -1)).toBeUndefined();
    expect(neighbour(doc.entries, "zz", 1)).toBe(0);
  });
});
