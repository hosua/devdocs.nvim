"""Is the text argv[2] drawn in the same foreground colours as the text argv[3], on the screen read from
stdin (`tmux capture-pane -p -e`)? A side-by-side example must look like the code block next to it,
whatever the core's syntax highlighting does to either. argv[1] is an opentui.nvim checkout (its
tests/live/cells.py parses the capture)."""
import importlib.util
import sys

spec = importlib.util.spec_from_file_location("cells", sys.argv[1] + "/tests/live/cells.py")
cells = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cells)
screen = list(cells.parse(sys.stdin.read()))


def colours(needle):
    for row in screen:
        text = "".join(c[0] for c in row)
        at = text.find(needle)
        if at >= 0:
            return {c[1] for c in row[at : at + len(needle)] if not c[0].isspace() and c[1] is not None}
    print(f"  {needle!r} is not on the screen")
    sys.exit(2)


a, b = colours(sys.argv[2]), colours(sys.argv[3])
print(f"  {sys.argv[2]!r}: {sorted(map(str, a))}; {sys.argv[3]!r}: {sorted(map(str, b))}")
sys.exit(0 if a == b else 1)
