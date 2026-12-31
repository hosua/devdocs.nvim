// The devdocs viewer's pure state: where the user has been (history), which entry comes next, how
// the window is split between the index and the page, and which keys the page must ignore while
// the index has the keyboard. No React, no I/O; viewer.tsx wires it up. bun test opentui/

import type { ReaderPlace } from "opentui-nvim/mdreader";
import type { DocWire, EntryList } from "./doc_index.ts";

/** One page as Lua (the `page` handler) or the fixture args hand it over. */
export interface Page {
  slug: string;
  /** The page path with its fragment, as the index lists it. */
  path: string;
  title: string;
  /** The markdown, before the example/output layout. */
  md: string;
  /** Only the examples of the page: `x` swaps the two. */
  examples?: boolean;
  /** A page of devdocs.io: MdReader shows it, and `o` opens it in the browser. A local page has its own `o` (output). */
  web?: boolean;
  /** Set when `slug` is another doc than the one the index shows: the index follows (what to read, not the index). */
  doc?: DocWire;
  /** A reason instead of a page (a link to a page that is not there). */
  error?: string;
}

export interface Loc {
  page: Page;
  /** Where the user left the page. */
  scroll: At;
}

/** A place on a page: the reader's own, or the first visible line of an MdView. */
export type At = number | ReaderPlace;

/** What tells two pages of the history apart: a page and its examples share a path. */
export const pageKey = (p: { slug: string; path: string; examples?: boolean }): string =>
  `${p.slug}/${p.path}${p.examples ? "?examples" : ""}`;

/** Back and forward over whole pages: documents are kept, so going back costs no request. */
export interface Trail {
  past: Loc[];
  present: Loc;
  future: Loc[];
}

const LIMIT = 100;
/** The pages kept for going back may hold this many characters of markdown together: the oldest go first. */
export const HISTORY_CHARS = 4 * 1024 * 1024;

export const start = (page: Page): Trail => ({ past: [], present: { page, scroll: 0 }, future: [] });

/** Go to `page`; `scroll` is where the page being left was scrolled to. */
export function visit(t: Trail, page: Page, scroll: At): Trail {
  const left = { ...t.present, scroll };
  return { past: within([...t.past, left].slice(-LIMIT), page), present: { page, scroll: 0 }, future: [] };
}

/** `past` without its oldest pages while it (and the page now shown) holds more than HISTORY_CHARS. */
function within(past: Loc[], now: Page): Loc[] {
  let chars = now.md.length;
  let from = past.length;
  for (let i = past.length - 1; i >= 0; i--) {
    chars += (past[i] as Loc).page.md.length;
    // the page just left always stays: Backspace goes there
    if (chars > HISTORY_CHARS && i < past.length - 1) break;
    from = i;
  }
  return past.slice(from);
}

export const canBack = (t: Trail) => t.past.length > 0;
export const canForward = (t: Trail) => t.future.length > 0;

export function back(t: Trail, scroll: At): Trail {
  const prev = t.past[t.past.length - 1];
  if (!prev) return t;
  return { past: t.past.slice(0, -1), present: prev, future: [{ ...t.present, scroll }, ...t.future] };
}

export function forward(t: Trail, scroll: At): Trail {
  const next = t.future[0];
  if (!next) return t;
  return { past: [...t.past, { ...t.present, scroll }], present: next, future: t.future.slice(1) };
}

/** "ui.notice#fields" -> "ui.notice" */
export const pageOf = (path: string): string => path.split("#")[0] as string;

/** The index of the entry that `path` is: the exact path, else the first entry on the same page. */
export function entryIndex(entries: EntryList, path: string): number {
  let same = -1;
  const page = pageOf(path);
  for (let i = 0; i < entries.length; i++) {
    const p = entries.path(i);
    if (p === path) return i;
    if (same < 0 && pageOf(p) === page) same = i;
  }
  return same;
}

/** `]` (dir 1) and `[` (dir -1): the entry after or before the current one; undefined at the ends. */
export function neighbour(entries: EntryList, path: string, dir: 1 | -1): number | undefined {
  const at = entryIndex(entries, path);
  if (at < 0) return dir === 1 && entries.length > 0 ? 0 : undefined;
  const next = at + dir;
  return next >= 0 && next < entries.length ? next : undefined;
}

export type Focus = "page" | "index";

export interface Panes {
  /** The index is drawn. */
  tree: boolean;
  /** The page is drawn. */
  page: boolean;
  treeW: number;
  pageW: number;
}

/** Windows narrower than this show one pane at a time; `I` swaps them. */
export const SPLIT_MIN = 80;

/** Side by side when there is room (index left, page right), else the focused pane alone. */
export function panes(inner: { w: number; h: number }, focus: Focus): Panes {
  if (inner.w >= SPLIT_MIN) {
    const treeW = Math.max(22, Math.min(34, Math.round(inner.w * 0.28)));
    return { tree: true, page: true, treeW, pageW: inner.w - treeW - 1 };
  }
  return focus === "index"
    ? { tree: true, page: false, treeW: inner.w, pageW: 0 }
    : { tree: false, page: true, treeW: 0, pageW: inner.w };
}

/** The markdown view pads one cell on each side and a code block insets its text once more. */
export const PAGE_PAD = 2;
export const FENCE_INSET = 2;

/** Cells a code block's text may use on a page `pageW` wide. */
export const textWidth = (pageW: number): number => Math.max(10, pageW - PAGE_PAD - FENCE_INSET);

/**
 * Every key the markdown view reacts to. While the index has the keyboard the page gets this table
 * as its own (hidden, doing nothing): the view runs a plugin key before anything of its own, so
 * nothing reaches it. Only for a core whose MdView has no `active` prop (`ui.features.mdview_active`); a newer core gets `active = false` instead.
 */
export const PAGE_KEYS: readonly string[] = [
  ...Array.from({ length: 94 }, (_, i) => String.fromCharCode(33 + i)),
  "space",
  "return",
  "escape",
  "tab",
  "S-tab",
  "backspace",
  "C-d",
  "C-u",
  "C-f",
  "C-b",
];

/** The text of a link target for the status line when there is none to follow. */
export const hostOf = (url: string): string => url.replace(/^[a-z]+:\/\//, "").split("/")[0] as string;
