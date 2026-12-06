"""Contrast of the float whose title contains argv[3]: title, legend and body text against their
own background (the float's cell colours, else the editor background argv[2] "r,g,b").
argv[1] is an opentui.nvim checkout (its tests/live/cells.py parses `tmux capture-pane -p -e`)."""
import importlib.util
import sys

spec = importlib.util.spec_from_file_location("cells", sys.argv[1] + "/tests/live/cells.py")
cells = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cells)
default_bg = tuple(map(int, sys.argv[2].split(",")))
TITLE = sys.argv[3]
worst = {}
inside = False
for row in cells.parse(sys.stdin.read()):
    text = "".join(c[0] for c in row)
    if "╭" in text and TITLE in text:
        inside, kind, left, right = True, "title", "╭", "╮"
    elif inside and "╰" in text and ("close" in text or "quit" in text):
        kind, left, right = "legend", "╰", "╯"
    elif inside and "│" in text:
        kind, left, right = "body", "│", "│"
    else:
        continue
    for ch, fg, bg, _, reverse in row[text.index(left) + 1 : text.rindex(right)]:
        if ch.isspace() or ch in "─│" or fg is None:
            continue
        ratio = cells.cr(fg, bg or default_bg)
        if kind not in worst or ratio < worst[kind][0]:
            worst[kind] = ratio, ch
    if kind == "legend":
        break
for kind in ("title", "legend", "body"):
    assert kind in worst, f"{kind}: no visible text measured"
    print(f"  {kind}: {worst[kind][0]:.2f}:1 ({worst[kind][1]!r})")
sys.exit(any(value[0] < 4.5 for value in worst.values()))
