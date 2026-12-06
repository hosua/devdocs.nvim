# lib.MdView
<!-- type: library -->
`MdView` is the markdown viewer as an app component. Inside an app it draws with the theme's tokens.

## Fields

- `content` (required): the markdown text. A new `content` starts a fresh page: no link chosen, search cleared.
- `title`, `legend` (show the in-window legend: `false` in a float), `truecolor`, `onQuit`.
- `size`: the inner size `AppWindow` gives. `header = false` hides the title bar. `themed` is on by default inside an app.
- `onLink(link, view)`: `Tab` and `S-Tab` pick a link; `⏎` calls this. Without it there are no link keys.
- `keys`: extra `{ key, desc, run(view) }`, bound and listed with the viewer's own. A plugin key wins.
- `history = { canBack, canForward, onBack, onForward }`: `H` and `L`, listed only while they can go.
- `initialScroll`, `onLegend(items)`.
- `view` has `scrollTop()`, `scrollTo(n)`, `links`, `link()` and `quit()`.

## Examples

```tsx frame size=50x10
import { AppWindow } from "opentui-nvim/app";
import { MdView } from "opentui-nvim/mdview";
import { useState } from "react";

const page = "# Notes\n\nSome **bold** text and a [link](other.md).\n\n- one\n- two\n";

export default function main() {
  const [legend, setLegend] = useState([]);
  return (
    <AppWindow legend={legend}>
      {(inner) => <MdView content={page} title="notes" legend={false} truecolor header={false} size={inner} onQuit={() => {}} onLegend={setLegend} />}
    </AppWindow>
  );
}
```

```output
╭────────────────────────────────────────────────╮
│ Notes                                          │
│                                                │
│ Some bold text and a link (other.md).          │
│                                                │
│ - one                                          │
│ - two                                          │
│                                                │
│ All                                            │
╰──── j k move  gg G first, last  q/Esc quit ────╯
```

```tsx frame size=50x10 keys=tab
import { AppWindow } from "opentui-nvim/app";
import { MdView } from "opentui-nvim/mdview";
import { useState } from "react";

const page = "# Index\n\nSee [the guide](guide.md).";

export default function main() {
  const [legend, setLegend] = useState([]);
  return (
    <AppWindow legend={legend}>
      {(inner) => (
        <MdView content={page} title="index" legend={false} truecolor header={false} size={inner}
          onQuit={() => {}} onLegend={setLegend} onLink={() => {}} />
      )}
    </AppWindow>
  );
}
```

```output
╭────────────────────────────────────────────────╮
│ Index                                          │
│                                                │
│ See the guide (guide.md).                      │
│                                                │
│                                                │
│                                                │
│                                                │
│ 1/1  the guide  →  guide.md                    │
╰── j k move  ⇥/⇧⇥ link  ⏎ follow  q/Esc quit ───╯
```

## Errors

- Without `onLink`, `Tab` does nothing and the legend has no link keys.
- A link `href` is handed to `onLink` as written; resolving it is the app's job.

## Feature flag

- `ui.features.app_mdview`
