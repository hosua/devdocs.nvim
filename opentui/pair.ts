// An example and its output side by side as one MdView block, drawn by `renderBlock` (the core's
// `mdview_render_block`): the example keeps its syntax colours, which a single text block cannot.
// layout.ts writes the block (`PAIR`, language, number of example lines); this reads it back.
import { BoxRenderable, CodeRenderable, type Renderable, TextRenderable } from "@opentui/core";
import type { MdRenderBlock } from "opentui-nvim/mdview";
import { paint } from "opentui-nvim/truecolor";
import { PAIR, parsePair, SEPARATOR } from "./layout.ts";

type Ctx = ConstructorParameters<typeof BoxRenderable>[0];

const widest = (lines: readonly string[]) => lines.reduce((w, l) => Math.max(w, Bun.stringWidth(l)), 0);

/** The `renderBlock` for pair blocks; any other block keeps the default. */
export function pairRenderer(renderer: Ctx, colours: { fg: string; border: string }, truecolor: boolean): MdRenderBlock {
  const fg = paint(colours.fg, truecolor);
  const border = paint(colours.border, truecolor);
  return (block, ctx): Renderable | null | undefined => {
    if (block.kind !== "code" || !block.info?.startsWith(PAIR)) return ctx.defaultRender();
    const pair = parsePair(block.info, block.text);
    if (!pair) return ctx.defaultRender();
    const row = new BoxRenderable(renderer, { flexDirection: "row", flexShrink: 0 });
    row.add(
      new CodeRenderable(renderer, {
        content: pair.example.join("\n"),
        filetype: pair.lang,
        syntaxStyle: ctx.syntaxStyle,
        treeSitterClient: ctx.treeSitterClient,
        conceal: false,
        fg,
        width: widest(pair.example),
        flexShrink: 0,
      }),
    );
    const rows = Math.max(pair.example.length, pair.output.length);
    row.add(new TextRenderable(renderer, { content: Array.from({ length: rows }, () => SEPARATOR).join("\n"), fg: border, flexShrink: 0 }));
    row.add(new TextRenderable(renderer, { content: pair.output.join("\n"), fg, flexShrink: 0 }));
    return row;
  };
}
