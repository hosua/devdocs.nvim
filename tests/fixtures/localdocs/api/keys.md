# keys
<!-- type: concept -->
`keys` is the table of extra keys a window takes. The legend is built from it and a press runs `on_action(action, ctx)`, so the keys and the legend cannot drift.

## Fields

- `keys = { { key, desc, action, priority, danger, confirm, marks } }`.
  - `key`: Neovim notation: `x`, `<C-x>`, `<A-x>`, `<Space>`, `<CR>`, `<Tab>`.
  - `desc`: the legend text. `action`: the name `on_action` gets.
  - `priority`: an integer of at least 1. Higher drops first when the window is narrow. `q close` never drops.
  - `danger = true`: a danger confirm asks first, naming the row (and every marked row). `confirm = false` skips the question; `marks = false` keeps the one-row question.
- Accepted by `notice` and `toast` (with `focusable = true`), `confirm`, `input`, `form`, `app`, `list`, `table`, `tree` and `tabs`.
- In an `input` and a `form` only chords (`<C-x>`, `<A-x>`) are accepted, because a plain key is text.
- A confirm's choice keys and the window's own keys are refused with the field path.
- The standard keys are always bound: `j k J K l h g G z / n N q ⏎ ⇥ Esc C-d C-u` and the arrows. `p` and `g` can be handed over with `free_keys`.
- Digits are vim counts in a list, table or tree. In tabs they pick a tab.
- `ui.tabs{ keys, on_action }` takes one table for every tab.

## Examples

```lua frame size=48x8
require("opentui.ui").list({
  id = "docs.keys",
  title = "Branches",
  sections = { { id = "b", title = "Local", rows = { { id = "m", label = "main" }, { id = "d", label = "dev" } } } },
  keys = {
    { key = "d", desc = "delete", action = "delete", danger = true, priority = 2 },
    { key = "r", desc = "rename", action = "rename" },
  },
  on_action = function(action, ctx) end,
})
```

```output
╭────────────────── Branches ──────────────────╮
│▾ Local  (2)                                  │
│  • main                                      │
│  • dev                                       │
│                                              │
│                                              │
│                                              │
╰─── j/k move  d delete  r rename  q close ────╯
```

```lua frame size=36x6
require("opentui.ui").list({
  id = "docs.keys.narrow",
  title = "Narrow",
  sections = { { id = "b", title = "Local", rows = { { id = "m", label = "main" } } } },
  keys = { { key = "d", desc = "delete", action = "delete", priority = 3 }, { key = "r", desc = "rename", action = "rename", priority = 2 } },
  on_action = function() end,
})
```

```output
╭───────────── Narrow ─────────────╮
│▾ Local  (1)                      │
│  • main                          │
│                                  │
│                                  │
╰── j/k move  r rename  q close ───╯
```

```lua value
local ui = require("opentui.ui")
local ok, err = pcall(ui.list, { id = "x", sections = {}, keys = { { key = "j", desc = "down", action = "down" } } })
return err
```

```output
keys[1].key: "j" is a standard navigation key and cannot be rebound
```

## Errors

- `keys[1].key: "j" is a standard navigation key and cannot be rebound`.
- `keys[1].key: unsupported key "..." (use Neovim notation: x, <Space>, <C-x>, <CR>, <Tab>)`.
- `keys[1].key: "x" would be typed into the input: use a chord such as <C-x> or <A-x>`.
- `keys[1].priority: expected an integer >= 1 (0 is reserved for q close)`.
- `on_action: only with keys`.

## Feature flag

- `ui.features.keys_all`, `ui.features.keys_alt`, `ui.features.free_keys`.
