local model = require "devdocs.ui.manager_model"

local function doc(slug, name, version, extra)
  return vim.tbl_extend(
    "force",
    { slug = slug, name = name, version = version, release = version .. ".1", mtime = 100, db_size = 2e6 },
    extra or {}
  )
end

local function data(extra)
  return vim.tbl_extend("force", {
    docs = {
      doc("python~3.12", "Python", "3.12"),
      doc("python~3.9", "Python", "3.9"),
      doc("lua~5.4", "Lua", "5.4"),
      doc("react", "React", "", { release = "19.0" }),
      doc("bash", "Bash", ""),
    },
    installed = {},
    jobs = {},
    disabled = {},
    suggested = {},
    release_dates = {},
  }, extra or {})
end

local function by_id(rows)
  local out = {}
  for _, r in ipairs(rows) do
    out[r.id] = r
  end
  return out
end

describe("manager_model", function()
  describe("manager keys and range marks", function()
    it("leaves V, v and the mark keys to the core so a range can be marked", function()
      for _, k in ipairs(require("devdocs.ui.manager_model").keys()) do
        ok(k.key ~= "V" and k.key ~= "v" and k.key ~= " ", "the manager binds " .. k.key)
      end
    end)
  end)

  it("one row per doc, by name, the newest version first inside a name", function()
    local rows = model.rows(data { suggested = { bash = true } })
    eq(
      { "bash", "lua~5.4", "python~3.12", "python~3.9", "react" },
      vim.tbl_map(function(r)
        return r.id
      end, rows)
    )
  end)

  it("installed and busy docs come before the suggested and the rest", function()
    local rows = model.rows(data {
      installed = { ["python~3.9"] = { name = "Python", mtime = 100, db_size = 3e6, release = "3.9.1" } },
      suggested = { react = true },
      jobs = { ["lua~5.4"] = { slug = "lua~5.4", stage = "download", progress = 0.5 } },
    })
    eq(
      { "lua~5.4", "python~3.9", "react", "bash", "python~3.12" },
      vim.tbl_map(function(r)
        return r.id
      end, rows)
    )
  end)

  it("fills the cells from the manifest, the meta and the state", function()
    local rows = by_id(model.rows(data {
      installed = {
        ["python~3.9"] = { name = "Python", mtime = 50, db_size = 3e6, release = "3.9.1" },
        ["lua~5.4"] = { name = "Lua", mtime = 100, db_size = 1.2e6, release = "5.4.1" },
      },
      suggested = { bash = true },
      jobs = { ["python~3.12"] = { slug = "python~3.12", stage = "download", progress = 0.62 } },
      release_dates = { ["lua~5.4"] = { date = "2024-06-01", exact = true } },
    }))
    eq("installed", rows["lua~5.4"].cells.state)
    eq("ok", rows["lua~5.4"].hl)
    eq("1.2 MB", rows["lua~5.4"].cells.size)
    eq("2024-06-01", rows["lua~5.4"].cells.released)
    eq("update available", rows["python~3.9"].cells.state)
    eq("warn", rows["python~3.9"].hl)
    eq("3.9", rows["python~3.9"].cells.version)
    eq("installing 62%", rows["python~3.12"].cells.state)
    eq("info", rows["python~3.12"].hl)
    eq("not installed · suggested", rows["bash"].cells.state)
    eq("", rows["react"].cells.state)
    eq(nil, rows["react"].hl)
    eq("current 19.0", rows["react"].cells.version)
    eq("≈1970-01-01", rows["react"].cells.released)
  end)

  it("names the releases when an update is waiting", function()
    local rows = by_id(model.rows(data {
      docs = { doc("lua~5.4", "Lua", "5.4", { release = "5.4.7", mtime = 300 }) },
      installed = { ["lua~5.4"] = { name = "Lua", mtime = 100, release = "5.4.1", db_size = 1 } },
    }))
    eq("5.4.1 → 5.4.7", rows["lua~5.4"].cells.version)
  end)

  it("shows a failed install with its reason, a disabled doc dimmed", function()
    local rows = by_id(model.rows(data {
      jobs = {
        react = {
          slug = "react",
          stage = "error",
          progress = 0,
          err = "already installing react (locked by another Neovim (pid 7))",
        },
      },
      installed = { bash = { name = "Bash", mtime = 100, db_size = 1 } },
      disabled = { bash = true },
    }))
    eq("failed: already installing", rows.react.cells.state)
    eq("danger", rows.react.hl)
    eq("disabled", rows.bash.cells.state)
    eq("dim", rows.bash.hl)
  end)

  it("lists an installed doc the manifest dropped", function()
    local rows =
      by_id(model.rows(data { installed = { ["old~1"] = { name = "Old", doc_version = "1", db_size = 5e5 } } }))
    eq("Old", rows["old~1"].cells.name)
    eq("1", rows["old~1"].cells.version)
    eq("installed", rows["old~1"].cells.state)
  end)

  it("a finished job of a doc that is gone does not make a row", function()
    local rows = by_id(model.rows(data { jobs = { gone = { slug = "gone", stage = "done", progress = 1 } } }))
    eq(nil, rows.gone)
  end)

  it("sort values are comparable: versions padded, sizes numeric", function()
    local rows = by_id(model.rows(data()))
    ok(rows["python~3.9"].sort.version < rows["python~3.12"].sort.version, "3.9 sorts before 3.12")
    eq("number", type(rows["lua~5.4"].sort.size))
  end)

  it("acts on the marked docs, else on the cursor row", function()
    eq({ "a", "b" }, model.targets { row = { id = "c" }, marked = { "a", "b" } })
    eq({ "c" }, model.targets { row = { id = "c" }, marked = {} })
    eq({}, model.targets {})
  end)

  it("splits slugs into installed, missing and busy", function()
    local parts = model.split({ "a", "b", "c" }, {
      installed = { a = {}, b = {} },
      jobs = { b = { stage = "download" }, c = { stage = "done" } },
    })
    eq({ installed = { "a" }, missing = { "c" }, busy = { "b" } }, parts)
  end)

  it("the busy line names running and queued installs, nothing when idle", function()
    eq(nil, model.busy_text {})
    eq(nil, model.busy_text { a = { slug = "a", stage = "done", progress = 1 } })
    eq(
      "Installing: lua~5.4 extract 30%, 1 queued",
      model.busy_text {
        ["lua~5.4"] = { slug = "lua~5.4", stage = "extract", progress = 0.3 },
        b = { slug = "b", stage = "queued", progress = 0 },
      }
    )
  end)

  it("keys: unique, described, remove and install all are the danger keys and confirms by itself", function()
    local seen, danger = {}, {}
    for _, k in ipairs(model.keys()) do
      ok(not seen[k.key], "key bound twice: " .. k.key)
      seen[k.key] = true
      ok(k.desc ~= "" and k.action ~= "")
      if k.danger then
        danger[#danger + 1] = k.action
        eq(false, k.confirm)
      end
    end
    table.sort(danger)
    eq({ "install_all", "remove" }, danger)
    local has_core, keys = pcall(require, "opentui.keys")
    if has_core then
      for _, k in ipairs(model.keys()) do
        ok(not keys.is_reserved_in(k.key, { kind = "table", multi = true }), k.key .. " is a core key")
      end
    end
  end)

  describe("version rows (table tree)", function()
    local function installed_py()
      return {
        ["python~3.12"] = { name = "Python", mtime = 100, db_size = 3e6, release = "3.12.1" },
        ["python~3.9"] = { name = "Python", mtime = 100, db_size = 2e6, release = "3.9.1" },
        ["lua~5.4"] = { name = "Lua", mtime = 100, db_size = 1e6, release = "5.4.1" },
      }
    end

    it("without the tree option every doc is one flat row, as before", function()
      local rows = model.rows(data { installed = installed_py() })
      for _, r in ipairs(rows) do
        eq(nil, r.children)
      end
    end)

    it("a doc with two or more installed versions is a parent whose children are its versions", function()
      local rows = model.rows(data { installed = installed_py() }, { tree = true })
      local ids = vim.tbl_map(function(r)
        return r.id
      end, rows)
      eq({ "lua~5.4", "group:python", "bash", "react" }, ids)
      local parent = by_id(rows)["group:python"]
      eq(true, parent.expanded)
      eq("Python", parent.cells.name)
      eq("2 installed", parent.cells.state)
      eq("5.0 MB", parent.cells.size)
      eq(
        { "python~3.12", "python~3.9" },
        vim.tbl_map(function(r)
          return r.id
        end, parent.children)
      )
      eq("installed", parent.children[1].cells.state)
    end)

    it("an uninstalled version of the doc is a child too, so install is per version", function()
      local inst = installed_py()
      inst["python~3.9"] = nil
      inst["python~3.8"] = { name = "Python", mtime = 100, db_size = 2e6, release = "3.8.1" }
      local d = data { installed = inst }
      table.insert(d.docs, doc("python~3.8", "Python", "3.8"))
      local parent = by_id(model.rows(d, { tree = true }))["group:python"]
      eq(
        { "python~3.12", "python~3.9", "python~3.8" },
        vim.tbl_map(function(r)
          return r.id
        end, parent.children)
      )
      eq("", parent.children[2].cells.state)
    end)

    it("a parent takes the most urgent child's state colour; a running install shows in the parent", function()
      local d = data {
        installed = installed_py(),
        jobs = { ["python~3.9"] = { slug = "python~3.9", stage = "download", progress = 0.5 } },
      }
      local parent = by_id(model.rows(d, { tree = true }))["group:python"]
      eq("info", parent.hl)
      eq("installing", parent.kind)
    end)

    it("targets: a parent stands for its versions, marks dedupe, a plain row is itself", function()
      local d = data { installed = installed_py() }
      eq({ "python~3.12", "python~3.9" }, model.targets({ row = { id = "group:python" } }, d, { tree = true }))
      eq({ "python~3.9" }, model.targets({ row = { id = "python~3.9" } }, d, { tree = true }))
      eq(
        { "python~3.12", "python~3.9", "lua~5.4" },
        model.targets({ marked = { "group:python", "python~3.9", "lua~5.4" } }, d, { tree = true })
      )
    end)
  end)

  describe("install all", function()
    it("plans every listed doc that is not installed or running, with the bytes it will take", function()
      local d = data {
        installed = { ["lua~5.4"] = { name = "Lua", db_size = 1e6 } },
        jobs = { react = { slug = "react", stage = "download", progress = 0.1 } },
      }
      local plan = model.install_all_plan(d)
      eq({ "bash", "python~3.12", "python~3.9" }, plan.slugs)
      eq(6e6, plan.bytes)
    end)

    it("the question names the count and the size and says how to refuse", function()
      local text = model.install_all_text { slugs = { "a", "b", "c" }, bytes = 2.5e9 }
      ok(text:find("3 docs", 1, true), text)
      ok(text:find("2.5 GB", 1, true), text)
      eq("Install 1 doc (12.0 MB)?", model.install_all_text({ slugs = { "a" }, bytes = 12e6 }):match "^[^\n]+")
    end)

    it("nothing to install gives an empty plan", function()
      local d =
        data { installed = { ["lua~5.4"] = {}, ["python~3.12"] = {}, ["python~3.9"] = {}, react = {}, bash = {} } }
      eq({}, model.install_all_plan(d).slugs)
    end)
  end)
end)
