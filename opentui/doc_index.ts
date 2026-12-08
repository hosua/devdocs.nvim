// The viewer's index of a doc, built in the app from the doc's own files. Lua used to scan
// entries.tsv, build the glossary's tree and send it (and a copy of every entry) over the wire:
// openjdk's 50 000 entries crossed three heaps (Lua tables, the msgpack decode, JS objects) and
// stayed as three copies in the app. Now Lua names the files and the app reads them once.
//
// Pure given the files' text: no React, no Neovim. bun test opentui/

import { readFileSync } from "node:fs";

/** The group that holds the entries without a type, always last (glossary.OTHER in Lua). */
export const OTHER = "Other";

export interface TreeRow {
  id: string;
  label: string;
  hint?: string;
  children?: TreeRow[];
  expanded?: boolean;
  /** Its children are made when it is first opened (`load`). */
  lazy?: boolean;
}

/** The entries in tree order: entry `i` is the leaf `e<i>`. A list of the paths only; nothing is a table per entry. */
export interface EntryList {
  readonly length: number;
  path(i: number): string;
}

export interface Doc {
  slug: string;
  name: string;
  /** Tree rows: groups "g<k>" with entry leaves "e<i>", or leaves only for a flat doc. */
  tree: TreeRow[];
  entries: EntryList;
  /** A big doc's groups are lazy rows: the leaves of group row `id`, made when it is opened. */
  load?: (id: string) => TreeRow[] | undefined;
  /** The group row that holds entry `i` (a doc with lazy groups). */
  groupOf?: (i: number) => string | undefined;
}

/** Docs with more entries than this list their groups without their leaves until a group is opened. */
export const LAZY_ABOVE = 3000;

/** Where the entries come from: files the app reads (an installed doc), or the text itself (a local source). */
export interface DocSource {
  /** entries.tsv: `name<TAB>path<TAB>type` per line. */
  entries?: string;
  /** meta.json: its `types` give the order of the groups. */
  meta?: string;
  /** The text of an entries.tsv, when there is no file. */
  tsv?: string;
  /** The type names in group order, when there is no meta.json. */
  types?: string[];
  /** The page on screen: the group that holds it starts open. */
  open?: string;
}

/** A doc as it crosses the wire: a source to read, or (frame tests, older Lua) the finished index. */
export interface DocWire {
  slug: string;
  name: string;
  source?: DocSource;
  tree?: TreeRow[];
  entries?: { path: string; name?: string }[];
}

/** An EntryList over plain objects (a doc handed over whole). */
export function listOf(rows: readonly { path: string }[]): EntryList {
  return { length: rows.length, path: (i) => (rows[i] as { path: string }).path };
}

const pageOf = (path: string): string => path.split("#")[0] as string;

function readText(file: string | undefined): string {
  if (!file) return "";
  try {
    return readFileSync(file, "utf8");
  } catch {
    return "";
  }
}

/** The names of meta.json's `types`, in order. A broken or missing file has none. */
export function typeNames(metaText: string): string[] {
  try {
    const types = (JSON.parse(metaText) as { types?: { name?: unknown }[] }).types;
    return Array.isArray(types) ? types.map((t) => (typeof t?.name === "string" ? t.name : "")) : [];
  } catch {
    return [];
  }
}

/**
 * The doc's index: type groups holding entry leaves `e<i>`; a doc with at most one type lists the
 * entries directly. The groups are the glossary's: meta.types first (empty names and "Other" left
 * out), then types as they are first seen, "Other" (the untyped) last. Only the group that holds
 * `source.open` starts open: the entry with that path, else the first entry of the same page.
 */
export function buildDoc(wire: DocWire, lazyAbove: number = LAZY_ABOVE): Doc {
  if (!wire.source) {
    return { slug: wire.slug, name: wire.name, tree: wire.tree ?? [], entries: listOf(wire.entries ?? []) };
  }
  const src = wire.source;
  const text = src.tsv ?? readText(src.entries);
  const types = src.types ?? typeNames(readText(src.meta));

  const groupOf = new Map<string, number>();
  const names: string[] = [];
  const group = (name: string): number => {
    let g = groupOf.get(name);
    if (g === undefined) {
      g = names.length;
      groupOf.set(name, g);
      names.push(name);
    }
    return g;
  };
  for (const t of types) if (t !== "" && t !== OTHER) group(t);

  // One pass over the lines: where each entry's name and path are, and its group. A line is an
  // entry when it has a name, a tab and a path (the type after a second tab is optional).
  const open = src.open;
  const page = open === undefined ? undefined : pageOf(open);
  let start = new Uint32Array(1024);
  let pathAt = new Uint32Array(1024);
  let pathEnd = new Uint32Array(1024);
  let grp = new Uint32Array(1024);
  let n = 0;
  let exact = -1;
  let samePage = -1;
  let lastTyp: string | undefined;
  let lastGroup = 0;
  const len = text.length;
  for (let pos = 0; pos < len; ) {
    let nl = text.indexOf("\n", pos);
    if (nl < 0) nl = len;
    const t1 = text.indexOf("\t", pos);
    if (nl > pos && t1 >= 0 && t1 < nl) {
      let t2 = text.indexOf("\t", t1 + 1);
      if (t2 < 0 || t2 > nl) t2 = nl;
      // the type is the rest of the line: the same as the line before's, mostly (no string made then)
      const ts = t2 < nl ? t2 + 1 : nl;
      let g = lastGroup;
      if (lastTyp === undefined || nl - ts !== lastTyp.length || !text.startsWith(lastTyp, ts)) {
        lastTyp = text.slice(ts, nl);
        g = group(lastTyp !== "" ? lastTyp : OTHER);
        lastGroup = g;
      }
      if (n === start.length) {
        const grow = <T extends Uint32Array>(a: T): T => {
          const b = new Uint32Array(a.length * 2) as T;
          b.set(a);
          return b;
        };
        start = grow(start);
        pathAt = grow(pathAt);
        pathEnd = grow(pathEnd);
        grp = grow(grp);
      }
      start[n] = pos;
      pathAt[n] = t1 + 1;
      pathEnd[n] = t2;
      grp[n] = g;
      if (open !== undefined && exact < 0) {
        const at = t1 + 1;
        if (t2 === at + open.length && text.startsWith(open, at)) exact = g;
        else if (samePage < 0 && page !== undefined && text.startsWith(page, at)) {
          const end = at + page.length;
          if (t2 === end || (end < t2 && text.charCodeAt(end) === 35)) samePage = g;
        }
      }
      n++;
    }
    pos = nl + 1;
  }
  const openGroup = exact >= 0 ? exact : samePage;

  // groups in order: the named ones, "Other" last; empty groups count for "flat" but have no row
  const other = groupOf.get(OTHER);
  const order: number[] = [];
  for (let g = 0; g < names.length; g++) if (g !== other) order.push(g);
  if (other !== undefined) order.push(other);

  // entries in tree order: counting sort of the lines by the group's place in `order`
  const place = new Uint32Array(names.length);
  order.forEach((g, k) => {
    place[g] = k;
  });
  const counts = new Uint32Array(order.length + 1);
  for (let i = 0; i < n; i++) {
    const k = (place[grp[i] as number] as number) + 1;
    counts[k] = (counts[k] as number) + 1;
  }
  for (let k = 1; k < counts.length; k++) counts[k] = (counts[k] as number) + (counts[k - 1] as number);
  const first = counts.slice(0, order.length);
  const at = new Uint32Array(n);
  const fill = counts.slice(0, order.length);
  for (let i = 0; i < n; i++) {
    const k = place[grp[i] as number] as number;
    const slot = fill[k] as number;
    at[slot] = i;
    fill[k] = slot + 1;
  }

  const label = (line: number): string => text.slice(start[line] as number, (pathAt[line] as number) - 1);
  const entries: EntryList = {
    length: n,
    path: (i) => {
      const line = at[i] as number;
      return text.slice(pathAt[line] as number, pathEnd[line] as number);
    },
  };

  const leavesOf = (from: number, to: number): TreeRow[] => {
    const leaves: TreeRow[] = [];
    for (let i = from; i < to; i++) leaves.push({ id: `e${i}`, label: label(at[i] as number) });
    return leaves;
  };
  const rangeOf = (k: number): [number, number] => [first[k] as number, k + 1 < order.length ? (first[k + 1] as number) : n];

  const tree: TreeRow[] = [];
  const flat = order.length <= 1;
  // A big doc lists its groups and makes the leaves of the one that holds the page; the others when
  // they are opened. 50 000 leaves are 15 MB of the window's heap, and only the open groups are shown.
  const lazy = !flat && n > lazyAbove;
  order.forEach((g, k) => {
    const [from, to] = rangeOf(k);
    if (to <= from) return;
    if (flat) {
      tree.push(...leavesOf(from, to));
      return;
    }
    const row: TreeRow = { id: `g${k + 1}`, label: names[g] as string, hint: String(to - from) };
    if (!lazy || g === openGroup) row.children = leavesOf(from, to);
    else row.lazy = true;
    if (g === openGroup) row.expanded = true;
    tree.push(row);
  });
  const doc: Doc = { slug: wire.slug, name: wire.name, tree, entries };
  if (lazy) {
    doc.load = (id) => {
      const k = /^g(\d+)$/.test(id) ? Number(id.slice(1)) - 1 : -1;
      if (k < 0 || k >= order.length) return undefined;
      return leavesOf(...rangeOf(k));
    };
    doc.groupOf = (i) => {
      let lo = 0;
      let hi = order.length - 1;
      while (lo < hi) {
        const mid = (lo + hi + 1) >> 1;
        if ((first[mid] as number) <= i) lo = mid;
        else hi = mid - 1;
      }
      return i >= 0 && i < n ? `g${lo + 1}` : undefined;
    };
  }
  return doc;
}
