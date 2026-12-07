-- Help text shows keys as icons (⏎ ⌫ ⇥), never as <CR>/<BS>/<Tab> notation.
local hints = require "devdocs.ui.hints"

describe("key notation in help text", function()
  for _, name in ipairs { "devdocs.ui.render", "devdocs.ui.glossary_render", "devdocs.ui.viewer" } do
    it(name .. " help has no <...> key notation", function()
      local m = require(name)
      local lines = hints.help(m.HELP, { width = 100 })
      for _, l in ipairs(lines) do
        local text = type(l) == "table" and l[1] or l
        if tostring(text):match "<[%w%-]+>" then
          error("key notation: " .. tostring(text))
        end
      end
    end)
  end
end)
