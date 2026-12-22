local storage = require("agentreview.storage")
local send = require("agentreview.send")
local target = require("agentreview.target")
local uv = vim.uv

describe("review export lifetime", function()
  local stdpath = vim.fn.stdpath
  local root, dir

  before_each(function()
    root = vim.fn.tempname()
    vim.fn.mkdir(root, "p")
    dir = root .. "/agentreview/exports"
    vim.fn.stdpath = function(key)
      return key == "cache" and root or stdpath(key)
    end
    target.reset()
  end)

  after_each(function()
    target.reset()
    vim.fn.stdpath = stdpath
    vim.fn.delete(root, "rf")
  end)

  it("uses private unique files and never evicts fresh exports at capacity", function()
    assert.equals(0, storage.cleanup({}))
    assert.is_nil(uv.fs_stat(dir))
    local opts = { export_max_files = 2 }
    local a = assert(storage.write("first", opts))
    local b = assert(storage.write("second", opts))
    assert.are_not.equal(a, b)
    assert.equals(448, uv.fs_stat(dir).mode % 512)
    assert.equals(384, uv.fs_stat(a).mode % 512)
    local file, err = storage.write("third", opts)
    assert.is_nil(file)
    assert.matches("limit", err)
    assert.same({ "first" }, vim.fn.readfile(a))
    assert.same({ "second" }, vim.fn.readfile(b))
  end)

  it("expires only matching old regular files and leaves links, directories and legacy files", function()
    local fresh = assert(storage.write("new", {}))
    local old = ("%s/review-%d-%s.md"):format(dir, os.time() - 8 * 86400, ("a"):rep(32))
    local link = old:gsub("a%.md$", "b.md")
    local folder = old:gsub("a%.md$", "c.md")
    local unrelated = dir .. "/review-personal.md"
    local legacy = root .. "/agentreview/old.md"
    for _, path in ipairs({ old, unrelated, legacy }) do
      vim.fn.writefile({ "keep" }, path)
    end
    assert(uv.fs_symlink(unrelated, link))
    vim.fn.mkdir(folder)
    assert.equals(2, storage.cleanup({ export_retention_days = 9 }))
    assert.equals(1, storage.cleanup({}))
    assert.is_nil(uv.fs_stat(old))
    for _, path in ipairs({ fresh, link, folder, unrelated, legacy }) do
      assert.is_truthy(uv.fs_lstat(path))
    end
  end)

  it("refuses a symlinked export directory", function()
    vim.fn.mkdir(root .. "/agentreview")
    assert(uv.fs_symlink(root, dir))
    assert.is_nil((storage.write("draft", {})))
    assert.is_nil((storage.cleanup({})))
  end)

  it("creates nothing on cancellation, removes blocked sends and retains uncertain deliveries", function()
    local opts = {
      repo_root = root, comments = {}, template = "{path}",
      transport = {
        name = "mock",
        list_targets = function() return {} end,
        resolve = function(id) return { id = id } end,
        send = function() return false, { code = "blocked" } end,
      },
    }
    local function failed(ok)
      assert.is_false(ok)
    end
    send.send(opts, failed)
    assert.is_nil(uv.fs_stat(dir))
    opts.transport.list_targets = function() return { { id = "agent" } } end
    send.send(opts, failed)
    assert.equals(0, storage.cleanup({}))
    opts.transport.send = function() error("unknown delivery") end
    send.send(opts, failed)
    assert.equals(1, storage.cleanup({}))
  end)
end)
