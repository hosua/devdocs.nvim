// Example and output side by side (design/docs/12-docs-format.md, "Viewer"). The pages of a local
// API doc carry examples as a code block followed by an `output` block. Per pair:
//   - both fit the width   -> one text block, example on the left, output on the right;
//   - they do not fit      -> the output is hidden, and `o output` in the legend reveals it
//                             stacked under the example (`showOutput`).
// Pure text to text, so the viewer can lay a page out again when the window is resized or `o` is
// pressed without asking Lua. Pages without `output` blocks and every other block pass through.

export const SEPARATOR = " │ ";

/** The info word of a side-by-side block drawn by the viewer's `renderBlock`: ``` ````` devdocs-pair <lang> <example lines> ```. */
export const PAIR = "devdocs-pair";

/** A pair block's code: the example's lines, then the output's. */
export interface PairBlock {
  lang: string;
  example: string[];
  output: string[];
}

/** Read a pair block back from its info string and code; undefined for any other block. */
export function parsePair(info: string | undefined, text: string): PairBlock | undefined {
  const m = new RegExp(`^${PAIR} (\\S+) (\\d+)$`).exec((info ?? "").trim());
  if (!m) return undefined;
  const lines = text.replace(/\n$/, "").split("\n");
  const n = Number(m[2]);
  return { lang: m[1] as string, example: lines.slice(0, n), output: lines.slice(n) };
}

export interface Fenced {
  /** Line index of the opening fence. */
  first: number;
  /** Line index of the closing fence (the last line when it never closes). */
  last: number;
  /** What follows the fence characters: "lua value", "output". */
  info: string;
  /** The lines between the fences. */
  lines: string[];
}

const OPEN = /^ {0,3}(`{3,}|~{3,})[ \t]*(.*?)[ \t]*$/;
const CLOSE = /^ {0,3}(`{3,}|~{3,})[ \t]*$/;

/** Every fenced block of the markdown, in order. */
export function fences(lines: readonly string[]): Fenced[] {
  const out: Fenced[] = [];
  let i = 0;
  while (i < lines.length) {
    const m = OPEN.exec(lines[i] as string);
    // a backtick fence cannot have a backtick in its info string (that is inline code)
    if (!m || ((m[1] as string)[0] === "`" && (m[2] as string).includes("`"))) {
      i++;
      continue;
    }
    const fence = m[1] as string;
    const block: Fenced = { first: i, last: i, info: m[2] as string, lines: [] };
    let j = i + 1;
    while (j < lines.length) {
      const c = CLOSE.exec(lines[j] as string);
      if (c && (c[1] as string)[0] === fence[0] && (c[1] as string).length >= fence.length) break;
      block.lines.push(lines[j] as string);
      j++;
    }
    block.last = Math.min(j, lines.length - 1);
    out.push(block);
    i = j + 1;
  }
  return out;
}

const isOutput = (b: Fenced) => b.info === "output" || b.info.startsWith("output ");

export interface Pair {
  example: Fenced;
  output: Fenced;
}

/** The `{ example, output }` blocks that follow each other with only blank lines between. */
export function pairs(lines: readonly string[]): Pair[] {
  const blocks = fences(lines);
  const out: Pair[] = [];
  for (let k = 0; k + 1 < blocks.length; k++) {
    const a = blocks[k] as Fenced;
    const b = blocks[k + 1] as Fenced;
    if (isOutput(a) || !isOutput(b)) continue;
    let gap = true;
    for (let l = a.last + 1; l < b.first; l++) if ((lines[l] as string).trim() !== "") gap = false;
    if (gap) out.push({ example: a, output: b });
  }
  return out;
}

const widest = (lines: readonly string[]) => lines.reduce((w, l) => Math.max(w, Bun.stringWidth(l)), 0);

/** Two blocks as one: `left` padded to its widest line, a rule, then `right`. */
export function columns(left: readonly string[], right: readonly string[]): string[] {
  const lw = widest(left);
  const out: string[] = [];
  for (let i = 0; i < Math.max(left.length, right.length); i++) {
    const l = left[i] ?? "";
    out.push(l + " ".repeat(lw - Bun.stringWidth(l)) + SEPARATOR + (right[i] ?? ""));
  }
  return out;
}

export interface Layout {
  /** The markdown to show. */
  content: string;
  /** Pairs drawn side by side. */
  side: number;
  /** Pairs whose output is not shown; `o output` reveals it. */
  hidden: number;
  /** Pairs whose output sits under the example. */
  stacked: number;
}

/** Lay the pairs of a page out for `width` cells. With `blocks` a side-by-side pair is a `PAIR` block for `renderBlock`, not one text block. */
export function layout(md: string, opts: { width: number; showOutput?: boolean; blocks?: boolean }): Layout {
  const lines = md.split("\n");
  const res: Layout = { content: md, side: 0, hidden: 0, stacked: 0 };
  const found = pairs(lines);
  if (found.length === 0) return res;
  // first line of a block -> the line it ends on and what stands there instead
  const replace = new Map<number, { upto: number; text: string[] }>();
  for (const { example: ex, output: ou } of found) {
    if (widest(ex.lines) + Bun.stringWidth(SEPARATOR) + widest(ou.lines) <= opts.width) {
      res.side++;
      const lang = ex.info.split(/\s+/)[0] || "text";
      replace.set(ex.first, {
        upto: ou.last,
        text: opts.blocks
          ? [`\`\`\`\`\`${PAIR} ${lang} ${ex.lines.length}`, ...ex.lines, ...ou.lines, "`````"]
          : ["```text", ...columns(ex.lines, ou.lines), "```"],
      });
    } else if (opts.showOutput) {
      res.stacked++;
    } else {
      res.hidden++;
      replace.set(ou.first, { upto: ou.last, text: [] });
      // the blank line before a hidden block goes with it
      const prev = ou.first - 1;
      if (prev > ex.last && lines[prev] === "") replace.set(prev, { upto: prev, text: [] });
    }
  }
  const out: string[] = [];
  for (let i = 0; i < lines.length; ) {
    const r = replace.get(i);
    if (r) {
      out.push(...r.text);
      i = r.upto + 1;
    } else {
      out.push(lines[i] as string);
      i++;
    }
  }
  res.content = out.join("\n");
  return res;
}
