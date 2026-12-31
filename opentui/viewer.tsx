// The devdocs viewer as an OpenTUI app (`ui.app`): the doc's index as a Tree on the left, the page
// on the right: MdReader (markdown-tuiview.nvim's reader) for a page of devdocs.io, MdView for a local
// page, whose example/output pairs are blocks only MdView can draw. Lua keeps the docs and answers
// the handlers below; this file keeps what is on screen: the history, the focus, and the
// example/output layout (layout.ts).
//
//   page { slug, path, examples? } -> Page | { error }   a page to show (also another doc's), or its examples
//   link { slug, path, href } -> { page } | { opened } | { error }   follow a markdown link
//   next { slug, path, dir }  not used: ]/[ walk `doc.entries` here
//   yank { slug, path, examples? }  Lua picks the code block and copies it
//   browser { slug, path }  open the page on devdocs.io
//   buffer { slug, path, examples? }  close this window and open the page as a buffer in a split
//
// Standalone (`opentui-nvim app opentui/viewer.tsx --args-file=…`) every call rejects, so the
// frame tests hand the pages over in `args.pages` and links resolve against them.
import { useKeyboard, useRenderer } from "@opentui/react";
import { AppWindow, useApp } from "opentui-nvim/app";
import { keyName } from "opentui-nvim/keys";
import type { PriorityItem } from "opentui-nvim/legend";
import { MdReader, type MdReaderApi } from "opentui-nvim/mdreader";
import { type MdKey, MdView, type MdViewApi } from "opentui-nvim/mdview";
import { Line } from "opentui-nvim/ui";
import { Tree } from "opentui-nvim/tree";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { buildDoc, type Doc, type DocWire } from "./doc_index.ts";
import { type Layout, layout } from "./layout.ts";
import { pairRenderer } from "./pair.ts";
import {
  type At,
  back,
  canBack,
  canForward,
  entryIndex,
  type Focus,
  forward,
  neighbour,
  type Page,
  PAGE_KEYS,
  pageKey,
  panes,
  start,
  textWidth,
  visit,
} from "./viewer_model.ts";

export interface ViewerArgs {
  /** The doc to index: what to read (the files), or the index itself (frame tests). */
  doc: DocWire;
  page: Page;
  /** Standalone only: every page the run may show, by path. */
  pages?: Record<string, Page>;
  /** What the core can do (ui.features): MdView `active`, and `renderBlock`. Missing = an older core. */
  core?: { active?: boolean; render_block?: boolean };
}

type Reply = { page?: Page; opened?: boolean; error?: string };

/** How long the window is still after a page change before it collects garbage. */
const GC_AFTER_MS = 400;
/** Page changes after which the window collects even though keys are still arriving. */
const GC_EVERY = 5;

/** The tree window's legend, with its "quit" given back to the page: `q` and Esc leave the index. */
const treeLegend = (items: readonly PriorityItem[]): PriorityItem[] =>
  items.map((i) => (/^(quit|close)$/.test(i.desc) ? { ...i, desc: "page" } : i));

/** A key of the viewer's own while the reader has the page; without `desc` it works but is not listed. */
interface ReaderKey {
  key: string;
  desc?: string;
  run: () => void;
  priority?: number;
}

/** The reader's legend: the viewer's unlisted keys out, the others with the priority they have here. */
const readerLegend = (items: readonly PriorityItem[], own: readonly ReaderKey[]): PriorityItem[] =>
  items
    .filter((i) => i.desc !== "")
    .map((i) => ({ ...i, priority: own.find((k) => k.key === i.key && k.desc === i.desc)?.priority ?? i.priority }));

function Viewer({ args }: { args: ViewerArgs }) {
  const app = useApp();
  const renderer = useRenderer();
  const [doc, setDoc] = useState<Doc>(() => buildDoc(args.doc));
  const [trail, setTrail] = useState(() => start(args.page));
  const [focus, setFocus] = useState<Focus>("page");
  const [showOutput, setShowOutput] = useState(false);
  const [pageItems, setPageItems] = useState<PriorityItem[]>([]);
  const [treeItems, setTreeItems] = useState<PriorityItem[]>([]);
  const view = useRef<MdViewApi | null>(null);
  const reader = useRef<MdReaderApi | null>(null);
  const treeApi = useRef<{ dispatch: (a: unknown) => void } | null>(null);
  // the lazy groups of the doc whose leaves the tree has (a new doc starts with the open group's)
  const loaded = useRef<Set<string>>(new Set());
  const loadedFor = useRef<Doc | null>(null);
  if (loadedFor.current !== doc) {
    loadedFor.current = doc;
    loaded.current = new Set(doc.tree.filter((r) => r.children !== undefined).map((r) => r.id));
  }
  /** The `children` patch that gives a lazy group row its leaves. */
  const childrenOf = (group: string): { path: string; value: unknown } => {
    loaded.current.add(group);
    const rows = doc.load?.(group);
    return { path: "children", value: rows ? { parent: group, rows } : { parent: group, error: "no such group" } };
  };
  const page = trail.present.page;
  const trailRef = useRef(trail);
  trailRef.current = trail;

  const scrollNow = (): At =>
    (trailRef.current.present.page.web ? reader.current?.place() : view.current?.scrollTop()) ?? 0;
  const problem = (text: string) => app.setTitle(text, { danger: true });

  /** Follow a page of another doc: its index is read from its files, and the one before is let go. */
  const adoptDoc = useCallback((wire: DocWire) => setDoc((d) => (d.slug === wire.slug ? d : buildDoc(wire))), []);

  /** Show a page: the doc's tree follows when it is another doc's. */
  const show = useCallback((next: Page, scroll: At) => {
    if (next.doc) adoptDoc(next.doc);
    setTrail((t) => visit(t, next, scroll));
  }, [adoptDoc]);

  /** Ask Lua for a page; the fixture pages answer first when there are any. */
  const go = useCallback(
    async (slug: string, path: string, examples?: boolean) => {
      if (pageKey({ slug, path, examples }) === pageKey(trailRef.current.present.page)) return;
      const scroll = scrollNow();
      const fixed = args.pages?.[path];
      let reply: Reply;
      if (fixed) reply = { page: fixed };
      else if (args.pages) reply = { error: `no page ${path}` };
      else {
        try {
          reply = (await app.call("page", { slug, path, examples })) as Reply;
        } catch (e) {
          reply = { error: (e as Error).message };
        }
      }
      if (reply.page && !reply.page.error) show(reply.page, scroll);
      else problem(reply.error ?? reply.page?.error ?? "no such page");
    },
    [app, args.pages, show],
  );

  /** ⏎ on a link. Standalone, relative links resolve against the fixture pages. */
  const follow = useCallback(
    async (href: string) => {
      const scroll = scrollNow();
      let reply: Reply;
      try {
        reply = (await app.call("link", { slug: page.slug, path: page.path, href })) as Reply;
      } catch (e) {
        const key = href.replace(/^\.\//, "").replace(/\.md(?=#|$)/, "");
        const hit = args.pages?.[key];
        reply = hit ? { page: hit } : { error: args.pages ? `no page ${key}` : (e as Error).message };
      }
      if (reply.page && !reply.page.error) show(reply.page, scroll);
      else if (reply.error) problem(reply.error);
    },
    [app, args.pages, page.slug, page.path, show],
  );

  const ask = useCallback(
    (handler: string) => {
      const at = { slug: page.slug, path: page.path, examples: page.examples };
      app.call(handler, at).catch((e: Error) => problem(e.message));
    },
    [app, page.slug, page.path, page.examples],
  );

  const step = useCallback(
    (dir: 1 | -1) => {
      const i = neighbour(doc.entries, page.path, dir);
      const next = i === undefined ? undefined : doc.entries.path(i);
      if (next !== undefined) void go(doc.slug, next);
    },
    [doc, page.path, go],
  );

  // the float's title is the page's; a problem (danger) title lasts until the next page
  const appRef = useRef(app);
  appRef.current = app;
  // biome-ignore lint/correctness/useExhaustiveDependencies: `app` is a new object every render; only a new page retitles
  useEffect(() => {
    appRef.current.setTitle(page.title);
  }, [page.title, page.path, page.examples]);

  // the index cursor follows the page, also when the index appears (a narrow window shows one pane)
  // biome-ignore lint/correctness/useExhaustiveDependencies: `focus` is the trigger: the index may have just mounted
  useEffect(() => {
    const i = entryIndex(doc.entries, page.path);
    if (i < 0 || !treeApi.current) return;
    // the entry's group may still be a lazy row: its leaves are made first, in the same patch
    const group = doc.groupOf?.(i);
    const ops: { path: string; value: unknown }[] = [];
    if (group && !loaded.current.has(group)) ops.push(childrenOf(group));
    ops.push({ path: "cursor", value: `e${i}` });
    treeApi.current.dispatch({ type: "patch", ops });
  }, [doc, page.path, focus]);

  // C-w swaps between the index and the page from the index (the page has `I`)
  useKeyboard((e) => {
    if (focus === "index" && app.focused && keyName(e) === "C-w") setFocus("page");
  });

  const hasActive = args.core?.active === true;
  const hasBlocks = args.core?.render_block === true;
  const tokens = app.theme.tokens;
  const truecolor = app.theme.truecolor;
  // a side-by-side pair is a block of its own, so the example keeps its syntax colours
  const renderBlock = useMemo(
    () => (hasBlocks ? pairRenderer(renderer, { fg: tokens.fg, border: tokens.border }, truecolor) : undefined),
    [hasBlocks, renderer, tokens.fg, tokens.border, truecolor],
  );
  // One layout per page, width and output toggle: it splits and joins the whole page, and every
  // render of the window (a key, a legend, the focus) would otherwise do that again.
  const laidFor = useRef<{ page: Page; width: number; showOutput: boolean; res: Layout } | null>(null);
  const laid = (pageW: number): Layout => {
    const width = textWidth(pageW);
    const last = laidFor.current;
    if (last && last.page === page && last.width === width && last.showOutput === showOutput) return last.res;
    const res = layout(page.md, { width, showOutput, blocks: hasBlocks });
    laidFor.current = { page, width, showOutput, res };
    return res;
  };

  // Every page leaves the previous one's blocks and text behind as garbage that the runtime frees late
  // and gives back later still (twenty pages with ] added 100 MB): collect once the window has been
  // still for a moment after a page change, never while keys are still arriving.
  // Held down, ] never leaves that moment: every GC_EVERY pages it collects anyway.
  const pagesSinceGc = useRef(0);
  // biome-ignore lint/correctness/useExhaustiveDependencies: the page change is the trigger
  useEffect(() => {
    const collect = () => {
      pagesSinceGc.current = 0;
      Bun.gc(true);
    };
    if (++pagesSinceGc.current >= GC_EVERY) return collect();
    const t = setTimeout(collect, GC_AFTER_MS);
    return () => clearTimeout(t);
  }, [page]);

  const treeSpec = useMemo(
    () => ({ kind: "tree" as const, id: "devdocs.index", rows: doc.tree, search: true, has_on_select: true, select_desc: "open" }),
    [doc],
  );

  return (
    <AppWindow legend={focus === "index" ? treeLegend(treeItems) : pageItems}>
      {(inner) => {
        const p = panes(inner, focus);
        const res = laid(p.pageW);
        // the page of an index that has the keyboard: the core's `active = false` binds no key; an older core
        // gets every key it reacts to as a hidden no-op of ours (PAGE_KEYS)
        const pageKeys: MdKey[] =
          focus === "index" && !hasActive
            ? PAGE_KEYS.map((key) => ({ key, desc: "", run: () => {}, hidden: true }))
            : [
                { key: "]", desc: "next", run: (a) => ((view.current = a), step(1)), priority: 3 },
                { key: "[", desc: "prev", run: (a) => ((view.current = a), step(-1)), priority: 3 },
                { key: "I", desc: "index", run: (a) => ((view.current = a), setFocus("index")), priority: 2 },
                { key: "C-w", desc: "index", run: () => setFocus("index"), hidden: true },
                { key: "y", desc: "yank code", run: () => ask("yank"), priority: 4 },
                { key: "e", desc: "buffer", run: () => ask("buffer"), priority: 5 },
                ...(page.web
                  ? [{ key: "o", desc: "browser", run: () => ask("browser"), priority: 4 }]
                  : res.hidden + res.stacked > 0
                    ? [
                        {
                          key: "o",
                          desc: showOutput ? "hide output" : "output",
                          run: (a: MdViewApi) => {
                            view.current = a;
                            setShowOutput((v) => !v);
                          },
                          priority: 1,
                        },
                      ]
                    : []),
                { key: "backspace", desc: "back", run: (a) => canBack(trailRef.current) && backTo(a), hidden: true },
              ];
        const readerKeys: ReaderKey[] = [
          { key: "]", desc: "next", run: () => step(1), priority: 3 },
          { key: "[", desc: "prev", run: () => step(-1), priority: 3 },
          { key: "I", desc: "index", run: () => setFocus("index"), priority: 2 },
          { key: "C-w", run: () => setFocus("index") },
          {
            key: "x",
            desc: page.examples ? "page" : "examples",
            run: () => void go(page.slug, page.path, !page.examples),
            priority: 3,
          },
          { key: "y", desc: "yank code", run: () => ask("yank"), priority: 4 },
          { key: "e", desc: "buffer", run: () => ask("buffer"), priority: 5 },
          { key: "o", desc: "browser", run: () => ask("browser"), priority: 4 },
          { key: "H", run: () => backTo() },
          { key: "backspace", run: () => backTo() },
          { key: "L", desc: canForward(trail) ? "forward" : undefined, run: () => fwdTo(), priority: 4 },
        ];
        const backTo = (a?: MdViewApi) => {
          if (a) view.current = a;
          const t = back(trailRef.current, scrollNow());
          if (t === trailRef.current) return;
          if (t.present.page.doc) adoptDoc(t.present.page.doc);
          setTrail(t);
        };
        const fwdTo = (a?: MdViewApi) => {
          if (a) view.current = a;
          const t = forward(trailRef.current, scrollNow());
          if (t === trailRef.current) return;
          if (t.present.page.doc) adoptDoc(t.present.page.doc);
          setTrail(t);
        };
        return (
          <box flexDirection="row" width={inner.w} height={inner.h}>
            {p.tree && (
              <box flexDirection="column" width={p.treeW} height={inner.h} flexShrink={0}>
                <Tree
                  key={doc.slug}
                  spec={treeSpec}
                  size={{ w: p.treeW, h: inner.h }}
                  active={focus === "index"}
                  apiRef={treeApi as never}
                  onLegend={setTreeItems}
                  onEffect={(e) => {
                    if (e.type === "quit") return setFocus("page");
                    // ⏎ or l on a group that is not loaded yet: the leaves are made here, from the doc's text
                    if (e.type === "event" && e.event.action === "expand" && e.event.row) {
                      treeApi.current?.dispatch({ type: "patch", ops: [childrenOf(e.event.row)] });
                      return;
                    }
                    if (e.type === "event" && e.event.action === "select" && e.event.row?.startsWith("e")) {
                      const i = Number(e.event.row.slice(1));
                      if (i >= 0 && i < doc.entries.length) {
                        setFocus("page");
                        void go(doc.slug, doc.entries.path(i));
                      }
                    }
                  }}
                />
              </box>
            )}
            {p.tree && p.page && (
              <box flexDirection="column" width={1} height={inner.h} flexShrink={0}>
                {Array.from({ length: inner.h }, (_, i) => (
                  <Line key={i} row={[{ t: "│", fg: tokens.border }]} tc={app.theme.truecolor} />
                ))}
              </box>
            )}
            {p.page && (
              <box flexDirection="column" width={p.pageW} height={inner.h} flexShrink={0}>
                {page.web ? (
                  <MdReader
                    id={pageKey(page)}
                    content={res.content}
                    start={typeof trail.present.scroll === "number" ? { heading: -1 } : { place: trail.present.scroll }}
                    size={{ w: p.pageW, h: inner.h }}
                    active={focus === "page" && app.focused}
                    linkTargets={false}
                    viewRef={reader}
                    keys={readerKeys.map(({ key, desc, run }) => ({ key, desc: desc ?? "", run }))}
                    onQuit={() => app.close("quit")}
                    onLink={(link) => void follow(link.href)}
                    onBack={canBack(trail) ? () => backTo() : undefined}
                    onLegend={(items) => setPageItems(readerLegend(items, readerKeys))}
                  />
                ) : (
                  <MdView
                    key={pageKey(page)}
                    content={res.content}
                    title={page.title}
                    legend={false}
                    truecolor={truecolor}
                    header={false}
                    size={{ w: p.pageW, h: inner.h }}
                    onQuit={() => app.close("quit")}
                    onLink={(link, a) => ((view.current = a), void follow(link.href))}
                    keys={pageKeys}
                    active={hasActive ? focus === "page" : undefined}
                    renderBlock={renderBlock}
                    history={{ canBack: canBack(trail), canForward: canForward(trail), onBack: backTo, onForward: fwdTo }}
                    initialScroll={typeof trail.present.scroll === "number" ? trail.present.scroll : 0}
                    onLegend={setPageItems}
                  />
                )}
              </box>
            )}
          </box>
        );
      }}
    </AppWindow>
  );
}

export default function main(args: ViewerArgs) {
  return <Viewer args={args} />;
}
