# ui.notice
<!-- type: function -->
`ui.notice(lines, opts)` shows a message to read. It stays until the cursor moves, or with `wait = true` until `⏎`. It is a Lua float: no process starts.

## Fields

- `lines`: a string or a list of strings.
- `opts.level`, `opts.title`: the level picks the border colour and the glyph. See [levels](levels.md).
- `opts.wait = true`: stays until `⏎` or `Esc`.
- `opts.timeout_ms = false`: never times out.
- `opts.dismiss_on`: closes it on an event, a list of events, or when a function returns true.
  - `{ event = "User CapsLockOff" }` or `{ event = "CursorMoved", pattern = "..." }`.
  - `poll_ms` (default 200, at least 20) sets how often a function is polled.
- `opts.position`, `opts.focusable`, `opts.keys`, `opts.on_action`, `opts.on_close(reason)`.
- Returns a handle with `win`, `close(reason)` and `is_open()`.
- A `dismiss_on` event that fires where Neovim forbids closing a window (`TextYankPost`) closes it as soon as the event is over.

## Examples

```lua value
local h = require("opentui.ui").notice({ "Saved 3 files.", "Nothing to commit." }, { level = "info", title = "Done" })
return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(h.win), 0, -1, false)
```

```output
{ "", "  Saved 3 files.  ", "  Nothing to commit.  ", "" }
```

```lua value
-- closes on its event, with reason "event"
local reasons = {}
local n = require("opentui.ui").notice({ "caps lock is on" }, {
  level = "warn",
  timeout_ms = false,
  dismiss_on = { event = "User", pattern = "CapsLockOff" },
  on_close = function(reason) reasons[#reasons + 1] = reason end,
})
local before = n.is_open()
vim.api.nvim_exec_autocmds("User", { pattern = "CapsLockOff" })
vim.wait(200, function() return not n.is_open() end)
return { open_before = before, open_after = n.is_open(), reasons = reasons }
```

```output
{
  open_after = false,
  open_before = true,
  reasons = { "event" }
}
```

```lua value
local ok, err = pcall(require("opentui.ui").notice, { "x" }, { dismiss_on = { event = "NoSuchEvent" } })
return err
```

```output
opts.dismiss_on.event: expected an autocommand event name, got "NoSuchEvent"
```

## Errors

- `opts.dismiss_on.event: expected an autocommand event name, got "NoSuchEvent"`.
- `opts.poll_ms: only for a dismiss_on function`.
- `opts.keys: keys need focusable = true`.

## Feature flag

- `ui.features.dismiss_on`, `ui.features.levels`, `ui.features.keys_all`.
