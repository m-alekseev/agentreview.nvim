local api = vim.api
local review = require("agentreview")
local comments = require("agentreview.comments")
local git = require("agentreview.git")
local export = require("agentreview.export")

local function press(key)
  vim.fn.maparg(key, "n", false, true).callback()
end

local function comment(row)
  comments.add({ first = row, last = row })
  api.nvim_buf_set_lines(0, 0, -1, false, { "check this" })
  press("<CR>")
end

local function patch(path, body)
  return ("diff --git a/%s b/%s\n@@ -0,0 +1,3 @@\n%s\n"):format(path, path, body)
end

describe("review session", function()
  local original = {
    run = git.run, root = git.root, checkouts = git.checkouts,
    select = vim.ui.select, notify = vim.notify, confirm = vim.fn.confirm, stdpath = vim.fn.stdpath,
  }
  local root, tracked, untracked, feature, missing, fail, generated, warning, merge_ref
  before_each(function()
    root = vim.fn.tempname()
    vim.fn.mkdir(root, "p")
    vim.fn.stdpath = function(key) return key == "cache" and root or original.stdpath(key) end
    git.root = function() return root end
    git.checkouts = function()
      return { { path = root, id = root, prefix = "", repo = "app", branch = "feature" } }
    end
    tracked, untracked, feature = "", "", ""
    generated, missing, fail, warning = 0, false, false, nil
    vim.notify = function(msg) warning = msg end
    git.run = function(args)
      local cmd = args[1]
      if cmd == "symbolic-ref" then
        if not missing then return "refs/remotes/origin/develop\n" end
      elseif cmd == "merge-base" then
        merge_ref = args[3]
        return "12345678\n"
      elseif cmd == "for-each-ref" then
        return "refs/heads/stack\n"
      elseif cmd == "rev-parse" then
        return "HEAD"
      elseif cmd == "ls-files" then
        assert.is_true(vim.tbl_contains(args, "--exclude=.venv/"))
        assert.is_true(vim.tbl_contains(args, "--exclude=*.key"))
        return untracked
      elseif cmd == "diff" then
        if fail then return nil, "mock failure" end
        if vim.tbl_contains(args, "--no-index") then
          generated = generated + 1
          return patch(args[#args], "+new")
        end
        return vim.tbl_contains(args, "12345678") and feature or tracked
      end
    end
    review.setup({ transport = "clipboard", show_untracked = false, untracked_excludes = { ".venv/", "*.key" } })
  end)

  after_each(function()
    git.run, git.root, git.checkouts = original.run, original.root, original.checkouts
    vim.ui.select, vim.notify = original.select, original.notify
    vim.fn.confirm, vim.fn.stdpath = original.confirm, original.stdpath
    if comments.buf and api.nvim_buf_is_valid(comments.buf) then
      comments.clear()
      api.nvim_buf_delete(comments.buf, { force = true })
    end
    vim.wait(40)
    vim.fn.delete(root, "rf")
  end)

  it("counts hidden files without generating a diff and restores drafts when toggled", function()
    untracked = "new file.txt\0"
    review.open("")
    assert.is_nil(comments.index)
    assert.equals(1, comments.review.count)
    assert.equals(0, generated)
    press("U")
    assert.equals("?", comments.review.files[1].status)
    comment(3)
    press("U")
    assert.equals(0, #comments.sorted())
    assert.equals(0, #comments.outdated())
    press("U")
    assert.equals(1, #comments.sorted())
    untracked = ""
    tracked = patch("new file.txt", "+new")
    press("R")
    assert.equals(1, #comments.sorted())
    assert.equals(2, generated)
  end)

  it("shows feature-only files and uses per-checkout base overrides and automatic reset", function()
    feature = patch("a", "+added")
    review.open("")
    press("B")
    assert.equals("refs/remotes/origin/develop", merge_ref)
    assert.equals("origin/develop", comments.review.files[1].checkout.base)
    comment(3)
    assert.is_truthy(export.render(comments.sorted()):find("12345678"))
    vim.ui.select = function(list, _, cb) cb(list[2], 2) end
    press("gB")
    assert.equals("refs/heads/stack", merge_ref)
    press("R")
    assert.equals("refs/heads/stack", merge_ref)
    vim.ui.select = function(list, _, cb) cb(list[1], 1) end
    press("gB")
    assert.equals("refs/remotes/origin/develop", merge_ref)
    press("B")
    assert.equals(0, #comments.outdated())
    press("B")
    assert.equals(1, #comments.sorted())
  end)

  it("shows pending edits and warns when no base is available", function()
    missing, tracked = true, patch("a", "+edit")
    review.open("")
    press("B")
    assert.matches("pending only", comments.review.files[1].checkout.warning)
    assert.equals("+edit", vim.fn.getline(3))
  end)

  it("follows a moved line through a rename, never guesses between duplicates", function()
    tracked = patch("old", "+one\n+two")
    review.open("")
    comment(4)
    tracked = "diff --git a/old b/new\nrename from old\nrename to new\n@@ -0,0 +1,3 @@\n+zero\n+one\n+two\n"
    press("R")
    local c = comments.sorted()[1]
    assert.equals("new", c.path)
    assert.equals(3, c.start)
    assert.equals(7, c.first)
    tracked = patch("new", "+two\n+two")
    press("R")
    assert.equals(1, #comments.outdated())
    assert.equals(0, #comments.sorted())
    vim.ui.select = function(list, _, cb) cb(list[1], 1) end
    comments.reattach({ first = 3, last = 3 })
    assert.equals("check this", comments.at(3).text)
    tracked = ""
    press("R")
    assert.equals(1, #comments.outdated())
    vim.fn.confirm = function() return 2 end
    comments.inspect(comments.items[1])
    assert.equals(0, #comments.items)
  end)

  it("preserves selection, cursor and old snapshot after failure and protects unsent work", function()
    tracked = patch("a", "+one\n+two")
    review.open("")
    comment(4)
    local buf = comments.buf
    vim.fn.confirm = function() return 1 end
    review.open("")
    assert.equals(buf, comments.buf)
    local old = comments.review
    old.selected[root] = true
    fail = true
    press("R")
    assert.matches("mock failure", warning)
    assert.is_true(comments.review == old)
    fail = false
    api.nvim_win_set_cursor(0, { 4, 1 })
    tracked = patch("before", "+another") .. tracked
    press("R")
    assert.is_true(comments.review.selected[root])
    assert.equals(2, comments.index)
    assert.same({ 4, 1 }, api.nvim_win_get_cursor(0))
    assert.equals(1, #comments.sorted())
    tracked = patch("a", "+changed")
    press("R")
    assert.equals(1, #comments.outdated())
    assert.equals(0, #comments.sorted())
  end)

  it("keeps comments on repeated lines when the entire diff stays unchanged", function()
    tracked = patch("a", "+one\n+one")
    review.open("")
    comment(4)
    press("R")
    assert.equals("check this", comments.at(4).text)
    assert.is_nil(comments.at(3))
    assert.is_true(vim.bo.modified)
    vim.fn.confirm = function() return 1 end
    assert.is_false((pcall(vim.cmd.quit)))
    assert.equals("check this", comments.at(4).text)
  end)

  it("does not apply workspace comparisons to explicit bases or commits", function()
    tracked = patch("a", "+tracked")
    review.open("HEAD~1")
    assert.is_nil(vim.fn.maparg("B", "n", false, true).callback)
    assert.is_nil(comments.review.files[1].checkout)
    press("R")
    assert.equals("HEAD~1", comments.review.options.base)
    local run = git.run
    git.run = function(args, cwd)
      if args[1] == "show" then
        return args[2] == "-s" and "1234 subject" or tracked
      end
      return run(args, cwd)
    end
    review.open_commit("HEAD")
    press("R")
    assert.equals("commit 1234 subject", review.scope)
    assert.is_nil(vim.fn.maparg("U", "n", false, true).callback)
  end)

  it("keeps a single picker and review buffer through repeated sidebar refreshes", function()
    tracked = patch("a", "+one") .. patch("b", "+two")
    review.open("")
    vim.wait(100)
    vim.cmd("wincmd h")
    local wins, bufs = #api.nvim_list_wins(), #api.nvim_list_bufs()
    local function autocmds() return #api.nvim_get_autocmds({ buffer = comments.buf }) end
    local count = autocmds()
    for _ = 1, 4 do
      api.nvim_feedkeys("R", "x", false)
      vim.wait(50)
    end
    assert.equals("snacks_picker_list", vim.bo.filetype)
    assert.equals(wins, #api.nvim_list_wins())
    assert.equals(bufs, #api.nvim_list_bufs())
    assert.equals(count, autocmds())
    assert.equals(1, #Snacks.picker.get({ source = "agentreview" }))
  end)
end)
