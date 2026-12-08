-- The service host and the client never block, never touch the UI, and never ask with rpcrequest.
-- (The reachable core code is linted by core_lint_spec; this covers the new files.)
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:gsub("^@", ""), ":p:h:h:h")

local HOST_FILES = { "host.lua", "boot.lua", "rundir.lua", "build.lua" }
local ALL_FILES = { "host.lua", "boot.lua", "rundir.lua", "build.lua", "client.lua", "init.lua" }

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

local function lines_of(name)
  return vim.fn.readfile(root .. "/lua/devdocs/svc/" .. name)
end

local function scan(files, forbidden)
  local found = {}
  for _, name in ipairs(files) do
    for i, line in ipairs(lines_of(name)) do
      if not line:match "^%s*%-%-" then
        for _, f in ipairs(forbidden) do
          if line:find(f[1], 1, true) then
            found[#found + 1] = ("svc/%s:%d uses %s"):format(name, i, f[2])
          end
        end
      end
    end
  end
  return found
end

describe("svc code never blocks", function()
  it("the host has no blocking call and no UI call", function()
    eq({}, scan(HOST_FILES, FORBIDDEN))
  end)

  it("nothing in svc/ calls rpcrequest or blocks the loop", function()
    eq(
      {},
      scan(ALL_FILES, {
        { "rpcrequest", "rpcrequest (a blocking call over the socket)" },
        { ":wait(", "a blocking :wait()" },
        { "vim.wait(", "vim.wait" },
        { "uv.sleep", "uv.sleep" },
        { "vim.fn.system", "a blocking system()" },
      })
    )
  end)

  it("the scan itself sees a violation (the lint is live)", function()
    local hit = scan({ "host.lua" }, { { "local core", "the word local core" } })
    ok(#hit > 0, "the scanner finds what it is told to find")
  end)
end)
