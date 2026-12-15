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

describe("buildDoc of a big doc: the groups are lazy rows", () => {
  const lines: string[] = [];
  for (let i = 0; i < 40; i++) lines.push(`n${i}\tp/${i}\t${["B", "A", "", "C"][i % 4]}`);
  const tsv = lines.join("\n");
  const types = ["A", "Unused", "B"];
  const eager = (open?: string) => buildDoc({ slug: "d", name: "D", source: { tsv, types, open } }, 1000);
  const lazy = (open?: string) => buildDoc({ slug: "d", name: "D", source: { tsv, types, open } }, 10);

  test("only the group that holds the page has its leaves", () => {
    const doc = lazy("p/5");
    expect(doc.tree.map((r) => [r.id, r.label, r.hint, r.expanded, r.lazy, r.children?.length])).toEqual([
      ["g1", "A", "10", true, undefined, 10],
      ["g3", "B", "10", undefined, true, undefined],
      ["g4", "C", "10", undefined, true, undefined],
      ["g5", "Other", "10", undefined, true, undefined],
    ]);
  });

  test("no page open: every group is lazy", () => {
    expect(lazy().tree.every((r) => r.lazy === true && r.children === undefined)).toBe(true);
  });

  test("load gives the leaves the eager tree has, ids included; the entries are the same list", () => {
    const want = eager("p/5");
    const doc = lazy("p/5");
    expect(pathsOf(doc.entries)).toEqual(pathsOf(want.entries));
    for (const row of doc.tree) {
      const full = want.tree.find((r) => r.id === row.id);
      expect(row.children ?? doc.load?.(row.id)).toEqual(full?.children as never);
    }
    expect(doc.load?.("e3")).toBeUndefined();
    expect(doc.load?.("g99")).toBeUndefined();
    expect(eager("p/5").load).toBeUndefined();
  });

  test("groupOf names the group row of every entry", () => {
    const doc = lazy();
    const want = eager();
    for (let i = 0; i < doc.entries.length; i++) {
      const row = want.tree.find((r) => r.children?.some((c) => c.id === `e${i}`));
      expect(doc.groupOf?.(i)).toBe(row?.id as string);
    }
    expect(doc.groupOf?.(-1)).toBeUndefined();
    expect(doc.groupOf?.(40)).toBeUndefined();
  });

  test("a doc with one group stays a flat list of leaves, however big", () => {
    const doc = buildDoc({ slug: "d", name: "D", source: { tsv: lines.map((l) => l.replace(/\t[^\t]*$/, "\tT")).join("\n") } }, 10);
    expect(doc.tree.length).toBe(40);
    expect(doc.load).toBeUndefined();
  });
});
