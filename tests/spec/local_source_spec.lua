local config = require "devdocs.config"
local local_source = require "devdocs.local_source"
local paths = require "devdocs.paths"
local store = require "devdocs.store"

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
local FIXTURE = root .. "/fixtures/localdocs/api"

local function setup(sources, extra)
  config.resolve(vim.tbl_extend("force", { data_dir = tmpdir(), notify = false, sources = sources }, extra or {}))
  store.invalidate()
end

describe("local source", function()
  it("is a doc named <name>~local that every store function sees", function()
    setup { { name = "opentui", path = FIXTURE } }
    eq({ "opentui~local" }, store.installed())
    ok(store.is_installed "opentui~local")
    ok(store.is_local "opentui~local")
    ok(paths.valid_slug "opentui~local")
    local meta = store.meta "opentui~local"
    eq("opentui", meta.name)
    eq("local", meta.doc_version)
    ok(meta.size == nil and meta.db_size > 0)
    eq(4, #store.entries "opentui~local")
    eq("ui.notice", store.entries("opentui~local")[4].path)
    eq("function", store.entries("opentui~local")[4].type)
  end)

  it("accepts a plugin root that has docs/api/index.json", function()
    local plugin = tmpdir()
    vim.fn.mkdir(plugin .. "/docs", "p")
    vim.uv.fs_symlink(FIXTURE, plugin .. "/docs/api")
    setup { { name = "My Plugin", path = plugin } }
    eq({ "my-plugin~local" }, store.installed())
  end)

  it("reads pages from the folder, and grep results map back to the slug and page", function()
    setup { { name = "opentui", path = FIXTURE } }
    eq(FIXTURE .. "/ui.notice.md", paths.page_file("opentui~local", "ui.notice#x"))
    eq(FIXTURE, paths.pages_dir "opentui~local")
    eq({ "opentui~local", "levels" }, { paths.page_from_file(FIXTURE .. "/levels.md") })
    local lines = require("devdocs.index").page("opentui~local", "levels")
    eq("# levels", lines[1])
    eq({ "css", "x" }, { paths.page_from_file(config.get().data_dir .. "/docs/css/pages/x.md") })
    eq(nil, (paths.page_from_file "/somewhere/else/levels.md"))
  end)

  it("refuses a page path that leaves the folder", function()
    setup { { name = "opentui", path = FIXTURE } }
    ok(not pcall(paths.page_file, "opentui~local", "../secret"))
    eq(nil, local_source.page_file("opentui~local", "/etc/passwd"))
  end)

  it("search ranks its entries like any doc's", function()
    setup { { name = "opentui", path = FIXTURE } }
    local hits = require("devdocs.search").entries("notice", { "opentui~local" })
    eq("ui.notice", hits[1].entry.name)
  end)

  it("is never installed, updated or removed", function()
    setup { { name = "opentui", path = FIXTURE } }
    local installer = require "devdocs.installer"
    local done, err
    installer.install("opentui~local", nil, function(_, e)
      done, err = true, e
    end)
    ok(done and err:find("local source", 1, true), tostring(err))
    local removed, why = installer.uninstall "opentui~local"
    eq(false, removed)
    ok(why:find("devdocs never deletes", 1, true), why)
    eq({}, store.managed())
    ok(vim.uv.fs_stat(FIXTURE .. "/index.json"))
  end)

  it("reloads when index.json changes, and ignores a source without one", function()
    local dir = tmpdir()
    vim.fn.writefile(
      { vim.json.encode { entries = { { name = "a", path = "a.md", type = "t" } } } },
      dir .. "/index.json"
    )
    vim.fn.writefile({ "# a" }, dir .. "/a.md")
    setup { { name = "mine", path = dir }, { name = "gone", path = dir .. "/nope" } }
    local warned
    local notify = vim.notify
    vim.notify = function(msg)
      warned = msg
    end
    eq({ "mine~local" }, store.installed())
    ok(warned and warned:find("no index.json", 1, true), tostring(warned))
    vim.fn.writefile(
      { vim.json.encode { entries = { { name = "a", path = "a.md" }, { name = "b", path = "b.md" } } } },
      dir .. "/index.json"
    )
    vim.uv.fs_utime(dir .. "/index.json", os.time() + 5, os.time() + 5)
    store.invalidate()
    eq(2, #store.entries "mine~local")
    vim.notify = notify
  end)

  it("skips entries whose path leaves the folder", function()
    local dir = tmpdir()
    vim.fn.writefile({
      vim.json.encode {
        entries = {
          { name = "ok", path = "ok.md" },
          { name = "bad", path = "../x.md" },
          { name = "abs", path = "/etc/x.md" },
        },
      },
    }, dir .. "/index.json")
    setup { { name = "mine", path = dir } }
    eq(
      { "ok" },
      vim.tbl_map(function(e)
        return e.name
      end, store.entries "mine~local")
    )
  end)

  it("detect_local_docs adds plugins on the runtimepath that ship docs/api/index.json", function()
    local plugin = tmpdir() .. "/shiny.nvim"
    vim.fn.mkdir(plugin .. "/docs", "p")
    vim.uv.fs_symlink(FIXTURE, plugin .. "/docs/api")
    local rtp = vim.o.runtimepath
    vim.opt.runtimepath:append(plugin)
    setup({}, { detect_local_docs = false })
    eq({}, store.installed())
    setup({}, { detect_local_docs = true })
    ok(vim.tbl_contains(store.installed(), "shiny~local"), vim.inspect(store.installed()))
    vim.o.runtimepath = rtp
    store.invalidate()
  end)

  it("rejects a malformed sources list", function()
    ok(not pcall(config.resolve, { sources = { { name = "x" } } }))
    ok(not pcall(config.resolve, { sources = "nope" }))
    config.resolve { data_dir = tmpdir() }
  end)

  describe("links", function()
    setup { { name = "opentui", path = FIXTURE } }
    local function link(from, href)
      return local_source.resolve_link("opentui~local", from, href)
    end

    it("follows a relative page link, with or without .md and a fragment", function()
      eq({ kind = "page", slug = "opentui~local", path = "levels" }, link("ui.notice", "levels.md"))
      eq({ kind = "page", slug = "opentui~local", path = "keys#x" }, link("ui.notice#a", "./keys.md#x"))
    end)

    it("an anchor stays on the page", function()
      eq({ kind = "page", slug = "opentui~local", path = "ui.notice#fields" }, link("ui.notice", "#fields"))
    end)

    it("a link to a page that is not there says which", function()
      eq({ kind = "missing", reason = "no page nope" }, link("ui.notice", "nope.md"))
      eq("link leaves the folder: ../x.md", link("ui.notice", "../x.md").reason)
    end)

    it("urls go to the opener and devdocs:// to the other doc", function()
      eq({ kind = "external", url = "https://x.test/a" }, link("keys", "https://x.test/a"))
      eq({ kind = "page", slug = "css", path = "grid#a" }, link("keys", "devdocs://css/grid#a"))
    end)
  end)
end)

describe("viewer code blocks", function()
  it("finds the examples of an API page, whatever follows the language, and skips their output", function()
    local lines = vim.split(
      "```lua value\nreturn 1\n```\n\n```output\n1\n```\n\n```tsx frame size=40x7 keys=a\nx()\n```\n",
      "\n",
      { plain = true }
    )
    local blocks = require("devdocs.ui.app_viewer").code_blocks(lines)
    eq(2, #blocks)
    eq({ "lua", { "return 1" } }, { blocks[1].lang, blocks[1].lines })
    eq({ "tsx", { "x()" } }, { blocks[2].lang, blocks[2].lines })
  end)
end)
