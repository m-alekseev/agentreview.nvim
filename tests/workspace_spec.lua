local diff = require("agentreview.diff")
local git = require("agentreview.git")
local api = vim.api

local function sidebar()
  local picker = require("snacks").picker.get({ source = "agentreview" })[1]
  assert.is_true(vim.wait(1000, function()
    return picker and picker.shown and not picker:is_active()
  end))
  return picker
end

describe("workspace review", function()
  local original = git.run
  local root, trees
  local stdpath = vim.fn.stdpath

  before_each(function()
    trees = {}
    root = vim.fn.tempname()
    vim.fn.mkdir(root .. "/.git", "p")
    root = vim.uv.fs_realpath(root)
    vim.fn.stdpath = function(key)
      return key == "cache" and root or stdpath(key)
    end
    for _, name in ipairs({ "a", "b", "clean" }) do
      vim.fn.mkdir(root .. "/repos/" .. name .. "/.git", "p")
    end
    vim.fn.mkdir(root .. "/repos/not-a-repo", "p")
    git.run = function(args, cwd)
      if args[1] == "worktree" then
        return trees[cwd] or ("worktree " .. cwd .. "\0HEAD 12345678\0branch refs/heads/master\0\0")
      end
      if args[3] == "--git-common-dir" then
        return root .. "/.git"
      end
      cwd = cwd .. "/"
      if args[1] == "rev-parse" then
        return args[2] == "--show-toplevel" and root or "HEAD"
      end
      assert.is_nil(cwd:find("not-a-repo"))
      if args[1] == "ls-files" then
        assert.is_true(vim.tbl_contains(args, "--exclude=.venv/"))
        return vim.endswith(cwd, "/b/") and "same.txt\0" or ""
      end
      if vim.endswith(cwd, "/clean/") then
        return ""
      end
      local src, dst = args[2]:match("=(.*)"), args[3]:match("=(.*)")
      if vim.endswith(cwd, "/b/") and not vim.tbl_contains(args, "--no-index") then
        return ("diff --git %sold %snew\nrename from old\nrename to new\n"):format(src, dst)
      end
      return ("diff --git %ssame.txt %ssame.txt\n@@ -0,0 +1 @@\n+hello\n"):format(src, dst)
    end
  end)

  after_each(function()
    vim.fn.stdpath = stdpath
    git.run = original
    vim.fn.delete(root, "rf")
  end)

  it("discovers direct and grouped checkouts, stopping at Git boundaries and depth two", function()
    for _, path in ipairs({
      "api", "api/nested", "services/web", "one/two/three", "node_modules/pkg",
      ".venv/pkg", "dist/pkg", ".git/modules", "services/build",
    }) do
      vim.fn.mkdir(root .. "/" .. path .. "/.git", "p")
    end
    vim.fn.writefile({ "api/", "services/" }, root .. "/.gitignore")
    vim.fn.mkdir(root .. "/.team")
    vim.fn.writefile({ "gitdir: ../.git/modules/team" }, root .. "/.team/.git")
    assert.same({
      "", ".team/", "api/", "repos/a/", "repos/b/", "repos/clean/", "services/web/",
    }, git.discover(root))
  end)

  it("uses the current folder as a workspace outside Git, even with one checkout", function()
    local folder = root .. "/standalone"
    vim.fn.mkdir(folder .. "/group/web/.git", "p")
    local lines, parsed, workspace = diff.build(nil, folder, nil, { ".venv/" })
    assert.is_true(workspace)
    assert.equals(3, #lines)
    assert.equals("group/web/same.txt", parsed.files[1].path)
    local empty, err = diff.build(nil, root .. "/repos/not-a-repo")
    assert.is_nil(empty)
    assert.matches("no Git repositories", err)
  end)

  it("keeps the workspace as the agent target when exporting outside Git", function()
    local folder = root .. "/workspace"
    vim.fn.mkdir(folder .. "/web/.git", "p")
    local sent, target, ok
    local success, err = pcall(require("agentreview.send").send, {
      repo_root = folder,
      comments = {},
      template = "{path}",
      transport = {
        name = "test",
        list_targets = function(ctx)
          target = ctx.repo_root
          return { { id = "test" } }
        end,
        resolve = function(id)
          return { id = id }
        end,
        send = function(_, path)
          sent = path
          return true
        end,
      },
    }, function(result)
      ok = result
    end)
    assert.is_true(success, tostring(err))
    assert.is_true(ok)
    assert.equals(folder, target)
    assert.equals(root .. "/agentreview/exports", vim.fs.dirname(sent))
    assert.matches("^review%-%d+%-%x+%.md$", vim.fs.basename(sent))
    assert.equals(1, vim.fn.filereadable(sent))
  end)

  it("keeps paths unique for comments, including renames and untracked files", function()
    local lines, parsed, workspace = diff.build(nil, root, nil, { ".venv/" })
    assert.is_true(workspace)
    assert.equals(4, #parsed.files)
    assert.equals("same.txt", diff.range(parsed, 3, 3).path)
    assert.equals("repos/a/same.txt", diff.range(parsed, 6, 6).path)
    assert.equals("repos/b/new", parsed.files[3].path)
    assert.equals("repos/b/same.txt", diff.range(parsed, #lines, #lines).path)
    assert.is_nil(diff.range(parsed, 3, 6))
  end)

  it("groups live worktrees once and skips stale, bare and prunable entries", function()
    local main, linked = root .. "/repos/a", root .. "/.side tree"
    vim.fn.mkdir(linked)
    vim.fn.writefile({ "gitdir: fake" }, linked .. "/.git")
    local records = {
      "worktree " .. main .. "\0HEAD 12345678\0branch refs/heads/main",
      "worktree " .. linked .. "\0HEAD 9876543210\0detached",
      "worktree " .. root .. "/gone\0HEAD 12345678\0detached",
      "worktree " .. root .. "/.git\0bare",
      "worktree " .. root .. "/repos/clean\0HEAD 12345678\0prunable stale",
    }
    trees[main] = table.concat(records, "\0\0") .. "\0\0"
    trees[linked] = trees[main]
    local checkouts = git.checkouts(root)
    assert.equals(5, #checkouts)
    assert.equals("main", checkouts[2].branch)
    assert.equals("detached 98765432", checkouts[3].branch)
    assert.equals(linked, checkouts[3].path)
    assert.is_true(checkouts[3].linked)
    assert.equals("repos/a", checkouts[2].repo)
    assert.equals(checkouts[2].repo, checkouts[3].repo)
  end)

  it("filters parallel checkouts and preserves unsent comments on identical paths", function()
    local main = root .. "/repos/a"
    local linked = main .. "/outside tree"
    vim.fn.mkdir(linked .. "/.git", "p")
    trees[main] = "worktree " .. main .. "\0HEAD 12345678\0branch refs/heads/main\0\0"
      .. "worktree " .. linked .. "\0HEAD 87654321\0branch refs/heads/feat/dashboard\0\0"
    local review = require("agentreview")
    local comments = require("agentreview.comments")
    review.setup({ transport = "clipboard", untracked_excludes = { ".venv/" } })
    review.open("")
    local picker = sidebar()
    local function press(key)
      vim.fn.maparg(key, "n", false, true).callback()
    end
    local function comment(text)
      comments.add({ first = 3, last = 3 })
      api.nvim_buf_set_lines(0, 0, -1, false, { text })
      press("<CR>")
    end
    press("]f")
    comment("local")
    press("]f")
    comment("linked")
    assert.equals(comments.items[1].path, comments.items[2].path)
    vim.cmd("wincmd h")
    picker.input:set("dashboard", "")
    picker:find()
    assert.is_true(vim.wait(500, function()
      return #picker:items() == 1 and picker:current().review_index == 3
    end))
    api.nvim_feedkeys(vim.keycode("<Tab>"), "x", false)
    assert.is_true(vim.wait(500, function()
      return #comments.sorted() == 1
    end))
    api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
    assert.equals(comments.buf, api.nvim_get_current_buf())
    press("[f")
    assert.equals(3, comments.index)
    press("]f")
    assert.equals(3, comments.index)
    local pending = comments.sorted()
    local rendered = require("agentreview.export").render(pending)
    assert.is_truthy(rendered:find(linked .. "/same.txt", 1, true))
    assert.is_truthy(rendered:find("feat/dashboard", 1, true))
    comments.clear(pending)
    assert.equals(1, #comments.items)
    assert.equals("local", comments.items[1].text)
    comments.clear()
    api.nvim_buf_delete(comments.buf, { force = true })
    vim.wait(100)
  end)

  it("keeps explicit revisions local", function()
    local _, parsed, workspace = diff.build("HEAD~1", root)
    assert.is_false(workspace)
    assert.equals(1, #parsed.files)
  end)

  it("removes the sidebar when the review is the only other window", function()
    local lines, parsed = diff.build(nil, root, nil, { ".venv/" })
    local review = api.nvim_create_buf(false, true)
    api.nvim_win_set_buf(0, review)
    api.nvim_buf_set_lines(review, 0, -1, false, lines)
    require("agentreview.tree").attach(review, parsed, true)
    local picker = sidebar()
    vim.cmd("close")
    assert.is_true(picker.closed)
    assert.is_true(vim.wait(500, function()
      return #api.nvim_list_wins() == 1
    end))
    api.nvim_buf_delete(review, { force = true })
  end)

  it("shows one file at a time and keeps comments distinct across repositories", function()
    local review = require("agentreview")
    local comments = require("agentreview.comments")
    review.setup({ transport = "clipboard", untracked_excludes = { ".venv/" } })
    review.open("")
    local function press(key)
      vim.fn.maparg(key, "n", false, true).callback()
    end
    local function comment(text)
      comments.add({ first = 3, last = 3 })
      api.nvim_buf_set_lines(0, 0, -1, false, { text })
      press("<CR>")
    end
    local picker = sidebar()
    assert.equals(1, picker:current().review_index)
    assert.equals(3, vim.fn.line("$"))
    comment("first")
    press("]f")
    assert.equals(2, picker:current().review_index)
    assert.is_nil(comments.at(3))
    assert.matches("repos/a/same.txt", vim.fn.getline(1))
    comment("second")
    press("[f")
    assert.equals("first", comments.at(3).text)
    vim.cmd("wincmd h")
    assert.equals("snacks_picker_list", vim.bo.filetype)
    local function key(k)
      api.nvim_feedkeys(vim.keycode(k), "x", false)
    end
    key("G")
    key("h")
    assert.is_true(vim.wait(500, function()
      return picker:current().file == root .. "/repos/b" and not picker:current().open
    end))
    key("l")
    assert.is_true(vim.wait(500, function()
      return picker:current().open
    end))
    picker.input:set("repos/b/same", "")
    picker:find()
    assert.is_true(vim.wait(500, function()
      return #picker:items() == 1 and picker:current().review_index == 4
    end))
    key("<CR>")
    assert.is_true(picker.input.filter:is_empty())
    assert.equals(comments.buf, api.nvim_get_current_buf())
    assert.equals(3, vim.fn.line("$"))
    assert.matches("repos/b/same.txt", vim.fn.getline(1))
    assert.matches("4/4", vim.b.agentreview_file)
    press("[r")
    assert.equals("second", comments.at(3).text)
    assert.equals(3, vim.fn.line("."))
    press("[r")
    assert.equals("first", comments.at(3).text)
    press("]r")
    assert.equals("repos/a/same.txt", comments.at(3).path)
    assert.equals(2, #comments.sorted())
    press("gl")
    vim.cmd("normal! gg")
    press("<CR>")
    assert.equals(1, comments.index)
    vim.cmd("cclose")
    comments.clear()
    press("<leader>e")
    assert.is_true(picker.closed)
    press("<leader>e")
    picker = sidebar()
    vim.cmd("wincmd h")
    assert.equals(1, picker:current().review_index)
    key("q")
    assert.is_true(picker.closed)
    api.nvim_buf_delete(comments.buf, { force = true })
  end)
end)
