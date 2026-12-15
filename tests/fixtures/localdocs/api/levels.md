# levels
<!-- type: concept -->
A level gives a message or a dialog a meaning: the border colour and a glyph in front of the title. It is a field on `ui.notice`, `ui.toast` and `ui.confirm`.

## Fields

- `level = "plain" | "info" | "warn" | "danger"`.
  - `plain`: no glyph, default tokens. `info`: the `info` token. `warn`: the `warn` token and `icons.warn`. `danger`: the `danger` token and `icons.danger`.
- `"ok"` stays a level with the `ok` token. `"error"` is an alias of `"danger"`.
- `danger = true` on a confirm is `level = "danger"`. A different `level` with it is refused.
- The glyphs are config: `setup({ icons = { warn = "⚠", danger = "✖", info = "", ok = "" } })`. `""` draws none.
- Colours are theme tokens, never hex. See [colours and contrast](colours-and-contrast.md).
- A danger confirm draws the choices that are not the default as danger.
- `ui.confirm.yn` and `ui.confirm.ync` take the level in `opts`.

## Examples

```lua frame size=40x8
require("opentui.ui").confirm({
  title = "Overwrite?",
  level = "warn",
  lines = { "report.md exists." },
  choices = { { key = "y", label = "overwrite" }, { key = "n", label = "keep", default = true } },
})
```

```output
╭──────────── ⚠ Overwrite? ────────────╮
│                                      │
│  report.md exists.                   │
│                                      │
│  y  overwrite                        │
│  n  keep                             │
│                                      │
╰─ y overwrite  n keep  esc/q cancel ──╯
```

```lua frame size=40x8
require("opentui.ui").confirm({
  title = "Delete",
  level = "error",
  lines = { "This cannot be undone." },
  choices = { { key = "y", label = "delete" }, { key = "n", label = "keep", default = true } },
})
```

```output
╭────────────── ✖ Delete ──────────────╮
│                                      │
│  This cannot be undone.              │
│                                      │
│  y  delete                           │
│  n  keep                             │
│                                      │
╰─── y delete  n keep  esc/q cancel ───╯
```

```lua value
local ui = require("opentui.ui")
local ok, err = pcall(ui.confirm, { level = "loud", choices = { { key = "y", label = "yes" } } })
return err
```

```output
level: expected "plain", "info", "warn", "danger", "ok" or "error", got "loud"
```

```lua value
-- a user without a wide-glyph font changes the glyph, or draws none
require("opentui").setup({ icons = { warn = "!", danger = "" } })
return require("opentui.config").get().icons
```

```output
{
  danger = "",
  info = "",
  ok = "",
  warn = "!"
}
```

## Errors

- `level: expected "plain", "info", "warn", "danger", "ok" or "error", got "loud"`.
- `danger: danger = true is level = "danger", and level is "warn"`.
- `icons.name: unknown field` and `icons.warn: expected a one-line string`.

## Feature flag

- `ui.features.levels`
