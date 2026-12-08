-- What the shared service can reach never blocks, and never touches the UI.
--
-- The service-reachable set is the closure of `require "devdocs.x"` calls from core, backend, backend.local
-- and presence. A line ending in `-- client-only` is the one place a synchronous wrapper reaches its blocking
-- helper (devdocs.sync); it is not followed. Run-time proof (every method with the blocking calls trapped)
-- is tests/integration/core_nonblocking_spec.lua.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:gsub("^@", ""), ":p:h:h:h")

local ROOTS = { "devdocs.core", "devdocs.backend", "devdocs.backend.local", "devdocs.presence" }

--- Files of the closure: module name -> lines.
local function closure()
  local seen, queue = {}, vim.list_slice(ROOTS)
  while #queue > 0 do
    local mod = table.remove(queue)
    if not seen[mod] then
      local rel = mod:gsub("%.", "/")
      local file = root .. "/lua/" .. rel .. ".lua"
      if not vim.uv.fs_stat(file) then
        file = root .. "/lua/" .. rel .. "/init.lua"
      end
      local lines = vim.fn.readfile(file)
      seen[mod] = lines
      for _, line in ipairs(lines) do
        if not line:find("-- client-only", 1, true) and not line:match "^%s*%-%-" then
          for dep in line:gmatch "require%s*%(?%s*[\"'](devdocs%.[%w_%.]+)[\"']" do
            queue[#queue + 1] = dep
          end
        end
      end
    end
  end
  return seen
end

local FORBIDDEN = {
  { ":wait(", "a blocking :wait()" },
  { "vim.wait(", "vim.wait" },
  { "uv.sleep", "uv.sleep" },
  { "lock.wait", "a synchronous lock wait" },
  { "vim.fn.input", "vim.fn.input" },
  { "nvim_buf", "a buffer API call" },
  { "nvim_win", "a window API call" },
  { "nvim_open_win", "a window API call" },
  { "jobstart({ term", "a terminal job" },
  { "termopen", "a terminal job" },
}

describe("service-reachable code", function()
  local mods = closure()

  it("really covers the data layer and nothing of the UI", function()
    for _, m in ipairs { "devdocs.store", "devdocs.index", "devdocs.search", "devdocs.rank", "devdocs.installer" } do
      ok(mods[m], m .. " should be reachable from core")
    end
    for m in pairs(mods) do
      ok(not m:find("devdocs.ui", 1, true), m .. " is UI code and must not be reachable from the service")
      ok(m ~= "devdocs.sync", "devdocs.sync (blocking helpers) must only be required on `-- client-only` lines")
      ok(m ~= "devdocs.detect" and m ~= "devdocs.lookup" and m ~= "devdocs.mirror", m .. " is client code")
    end
  end)

  it("never blocks and never opens a window", function()
    local bad = {}
    for mod, lines in pairs(mods) do
      for n, line in ipairs(lines) do
        local code = line:gsub("%-%-.*$", "")
        if not line:find("-- client-only", 1, true) then
          for _, f in ipairs(FORBIDDEN) do
            if code:find(f[1], 1, true) then
              bad[#bad + 1] = ("%s:%d: %s"):format(mod, n, f[2])
            end
          end
        end
      end
    end
    table.sort(bad)
    eq({}, bad)
  end)
end)
