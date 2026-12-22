local comments = require("agentreview.comments")
local diff = require("agentreview.diff")
local git = require("agentreview.git")
local highlight = require("agentreview.highlight")
local storage = require("agentreview.storage")
local send = require("agentreview.send")
local target = require("agentreview.target")
local transports = require("agentreview.transport")

local M = {}

local defaults = {
  transport = "herdr",
  send_mode = "submit",
  prompt_template = "Review comments are in {path}",
  clear_on_send = true,
  export_retention_days = 7,
  export_max_files = 100,
}

M.config = vim.deepcopy(defaults)

local function notify(msg, level)
  vim.notify("agentreview: " .. msg, level or vim.log.levels.INFO)
end

local function repo_root()
  local root, err = git.root(vim.fn.getcwd())
  if not root then
    notify(err, vim.log.levels.ERROR)
  end
  return root
end

local function get_transport()
  local t, err = transports.get(M.config.transport)
  if not t then
    notify(err, vim.log.levels.ERROR)
  end
  return t
end

function M.setup(opts)
  local config = vim.tbl_deep_extend("force", vim.deepcopy(defaults), opts or {})
  for _, key in ipairs({ "export_retention_days", "export_max_files" }) do
    local n = config[key]
    assert(type(n) == "number" and n >= 1 and n % 1 == 0, key .. " must be a positive integer")
  end
  M.config = config
end

local function visual_selection()
  local mode = vim.fn.mode()
  local p1, p2 = vim.fn.getpos("v"), vim.fn.getpos(".")
  if p1[2] > p2[2] or (p1[2] == p2[2] and p1[3] > p2[3]) then
    p1, p2 = p2, p1
  end
  local sel = { first = p1[2], last = p2[2] }
  if mode == "v" then
    local line = vim.fn.getline(p2[2])
    local ch = vim.fn.strcharpart(line:sub(p2[3]), 0, 1)
    sel.charwise = true
    sel.selected = table.concat(vim.fn.getregion(p1, p2, { type = "v" }), "\n")
    sel.sc = p1[3] - 1
    sel.ec = math.min(#line, p2[3] - 1 + #ch)
  end
  vim.cmd("normal! \27")
  return sel
end

local function ensure_review_buf()
  if vim.api.nvim_get_current_buf() ~= comments.buf then
    notify("not in the review buffer", vim.log.levels.ERROR)
    return false
  end
  return true
end

local function hotkey_for(command)
  for _, m in ipairs(vim.api.nvim_get_keymap("n")) do
    if m.rhs then
      local rhs = m.rhs:lower():gsub("^<cmd>", ""):gsub("^:", ""):gsub("<cr>$", "")
      if rhs == command:lower() then
        local lhs = m.lhs:gsub("^<Space>", " ")
        local leader = vim.g.mapleader or "\\"
        if vim.startswith(lhs, leader) then
          lhs = "<leader>" .. lhs:sub(#leader + 1)
        end
        return lhs
      end
    end
  end
end

local function show_help()
  local entries = {
    { "<leader>e", "toggle changed files" },
    { "]h [h", "next / previous hunk" },
    { "]f [f", "next / previous file" },
    { "c", "comment (visual) / edit comment" },
    { "dc", "delete comment" },
    { "]r [r", "next / previous comment" },
    { "gl", "list comments including outdated drafts" },
    { "gc", "reattach an outdated comment (visual)" },
    { "R", "refresh and keep drafts" },
    { "U", "toggle untracked files" },
    { "B", "toggle feature comparison" },
    { "gB", "choose checkout base" },
    { "g?", "this help" },
  }
  for _, g in ipairs({
    { "AgentReview", "start review" },
    { "AgentReviewCommit", "review a commit" },
    { "AgentReviewTarget", "choose target" },
    { "AgentReviewSend", "send comments" },
  }) do
    local key = hotkey_for(g[1])
    if key then
      entries[#entries + 1] = { key, g[2] }
    end
  end

  local key_width, width = 0, 0
  for _, e in ipairs(entries) do
    key_width = math.max(key_width, vim.fn.strdisplaywidth(e[1]))
  end
  local lines = {}
  for _, e in ipairs(entries) do
    local line = " " .. e[1] .. string.rep(" ", key_width - vim.fn.strdisplaywidth(e[1])) .. "  " .. e[2] .. " "
    lines[#lines + 1] = line
    width = math.max(width, vim.fn.strdisplaywidth(line))
  end

  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].bufhidden = "wipe"
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    row = math.max(0, math.floor((vim.o.lines - #lines) / 2) - 1),
    col = math.floor((vim.o.columns - width) / 2),
    width = width,
    height = math.min(#lines, vim.o.lines - 4),
    style = "minimal",
    border = "rounded",
    title = " Agent review ",
    title_pos = "center",
  })
  local function close()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end
  for _, lhs in ipairs({ "q", "<Esc>", "<CR>", "g?" }) do
    vim.keymap.set("n", lhs, close, { buffer = buf, nowait = true })
  end
  vim.api.nvim_create_autocmd("BufLeave", { buffer = buf, once = true, callback = close })
end

local function set_keymaps(buf)
  local function map(mode, lhs, fn)
    vim.keymap.set(mode, lhs, fn, { buffer = buf, silent = true })
  end
  map("n", "]h", function()
    diff.next_hunk(comments.parsed, true)
  end)
  map("n", "[h", function()
    diff.next_hunk(comments.parsed, false)
  end)
  local function step(delta)
    if not comments.index then return end
    local index = comments.index + delta
    while comments.review.files[index] do
      if comments.review:included(index) then
        return comments.select_file(index)
      end
      index = index + delta
    end
  end
  map("n", "]f", function()
    step(1)
  end)
  map("n", "[f", function()
    step(-1)
  end)
  map("x", "gc", function()
    comments.reattach(visual_selection())
  end)
  map("x", "c", function()
    comments.add(visual_selection())
  end)
  map("n", "c", function()
    local c = comments.at(vim.api.nvim_win_get_cursor(0)[1])
    if c then
      comments.edit(c)
    end
  end)
  map("n", "dc", function()
    local c = comments.at(vim.api.nvim_win_get_cursor(0)[1])
    if c then
      comments.delete(c)
    end
  end)
  map("n", "]r", function()
    comments.jump(true)
  end)
  map("n", "[r", function()
    comments.jump(false)
  end)
  map("n", "gl", comments.list)
  map("n", "g?", show_help)
end

local function refresh_winbar()
  if not (comments.buf and vim.api.nvim_buf_is_valid(comments.buf)) then
    return
  end
  local win = vim.fn.bufwinid(comments.buf)
  local transport = transports.get(M.config.transport)
  if win == -1 or not transport or not M.root then
    return
  end
  local t, reason = target.peek(transport, { repo_root = M.root })
  local text
  if t then
    text = "→ " .. t.label
  elseif reason == "none" then
    text = "→ no agent running"
  elseif reason == "ambiguous" then
    local hotkey = hotkey_for("AgentReviewTarget")
    text = "→ no agent here · " .. (hotkey and ("press " .. hotkey) or "run :AgentReviewTarget") .. " to choose"
  else
    text = "→ agent lookup failed"
  end
  vim.wo[win].winbar = " %{b:agentreview_file} · %{b:agentreview_mode} %= " .. text:gsub("%%", "%%%%")
end

local function discard()
  if #comments.items == 0 then
    return true
  end
  local prompt = ("Discard %d unsent review comment(s)?"):format(#comments.items)
  return vim.fn.confirm(prompt, "&Cancel\n&Discard", 1) == 2
end

local function snapshot(root, opts)
  local lines, parsed, workspace = diff.build(opts.base, root, opts.commit, M.config.untracked_excludes, opts)
  if not lines then
    return nil, parsed
  end
  local scope
  if opts.commit then
    local out, err = git.run({ "show", "-s", "--format=%H %s", opts.commit }, root)
    if not out then
      return nil, err
    end
    scope = "commit " .. vim.trim(out)
  elseif opts.base then
    scope = "all changes since " .. opts.base .. " (tracked files only)"
  else
    scope = opts.feature and "feature changes since each merge base" or "changes not committed yet"
    scope = scope .. (opts.untracked and " (including eligible untracked files)" or " (tracked files only)")
  end
  return { lines = lines, parsed = parsed, workspace = workspace, scope = scope }
end

local function choose_base(co, apply)
  local refs, err = git.branches(co.path)
  if not refs then
    return notify(err, vim.log.levels.ERROR)
  end
  table.insert(refs, 1, "Automatic (origin/HEAD)")
  vim.ui.select(refs, { prompt = "Base for " .. co.repo .. " · " .. co.branch }, function(ref, index)
    if ref then
      apply(co.id, index ~= 1 and ref or nil)
    end
  end)
end

local function show(root, opts)
  if not discard() then
    return
  end
  local _, cleanup_err = storage.cleanup(M.config)
  if cleanup_err then
    notify(cleanup_err, vim.log.levels.WARN)
  end
  local initial, err = snapshot(root, opts)
  if not initial then
    return notify(err, vim.log.levels.ERROR)
  end
  if comments.buf and vim.api.nvim_buf_is_valid(comments.buf) then
    vim.api.nvim_buf_delete(comments.buf, { force = true })
  end

  local cur = vim.api.nvim_get_current_buf()
  local empty = vim.api.nvim_buf_get_name(cur) == ""
    and not vim.bo[cur].modified
    and vim.api.nvim_buf_line_count(cur) == 1
    and vim.api.nvim_buf_get_lines(cur, 0, 1, false)[1] == ""
  local buf
  if empty then
    buf = vim.api.nvim_create_buf(true, true)
    vim.api.nvim_win_set_buf(0, buf)
    vim.api.nvim_buf_delete(cur, { force = true })
  else
    vim.cmd("tabnew")
    buf = vim.api.nvim_get_current_buf()
  end
  vim.bo[buf].buftype = "acwrite"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].undofile = false
  vim.bo[buf].undolevels = -1
  vim.bo[buf].filetype = "diff"
  vim.api.nvim_buf_set_name(buf, "agentreview://diff")
  vim.wo.number = true
  vim.wo.signcolumn = "yes:1"
  vim.wo.statuscolumn = "%=%l%s"
  vim.wo.conceallevel = 2
  vim.wo.concealcursor = "nvic"

  M.root, M.scope = root, initial.scope
  local parsed, lines = initial.parsed, initial.lines
  local multi = not opts.base and not opts.commit
  local sync, update_tree, refreshing
  local function changed()
    if not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    for _, file in ipairs(parsed.files) do
      file.comments = nil
    end
    for _, c in ipairs(comments.items) do
      local file = parsed.files[c.index]
      if file then
        file.comments = (file.comments or 0) + 1
      end
    end
    local title = opts.commit and "Commit" or opts.base or (opts.feature and "Feature" or "Pending")
    if multi then
      title = title .. (opts.untracked and " · U on" or (" · %d new hidden"):format(parsed.count))
    end
    parsed.title = ("%s · %d files"):format(title, #parsed.files)
    vim.b[buf].agentreview_mode = ("%s · %d comments"):format(title, #comments.items)
    vim.bo[buf].modified = #comments.items > 0
    if update_tree then
      update_tree(parsed, comments.index)
    end
  end

  local function select_file(index, row, restoring)
    local file = parsed.files[index]
    if index and not parsed:included(index) then
      return
    end
    if not index or comments.index ~= index then
      local slice
      if file then
        local following = parsed.files[index + 1]
        slice = vim.list_slice(lines, file.line, following and following.line - 1 or #lines)
      else
        slice = { "No visible changes", "", multi and "U  New files    B  Feature changes    gB  Base    R  Refresh" or "R  Refresh" }
      end
      local current = diff.parse(slice)
      vim.bo[buf].modifiable = true
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, slice)
      vim.bo[buf].modifiable = false
      vim.bo[buf].modified = #comments.items > 0
      highlight.apply(buf, slice, current)
      comments.display(index, current)
      local label = file and file.path or "No visible changes"
      local co = file and file.checkout
      if co then
        label = co.branch .. "  " .. label
        if co.linked then
          label = label .. "  ·  " .. co.path
        end
        if co.base or co.warning then
          label = label .. "  ← " .. (co.base or co.warning)
        end
      end
      vim.b[buf].agentreview_file = ("%d/%d  %s"):format(index or 0, #parsed.files, label)
    end
    vim.api.nvim_win_set_cursor(0, { row or 1, 0 })
    vim.cmd("normal! zt")
    if not restoring and sync then
      sync(index)
    end
  end

  local function refresh(key, id, ref)
    local win = vim.fn.bufwinid(buf)
    if refreshing or win == -1 or comments.buf ~= buf then
      return
    end
    refreshing = true
    local next_opts = vim.deepcopy(opts)
    if key == "U" then
      next_opts.untracked = not opts.untracked
    elseif key == "B" then
      next_opts.feature = not opts.feature
    elseif id then
      next_opts.overrides[id] = ref
      next_opts.feature = true
    end
    local ok, next_view, failure = pcall(snapshot, root, next_opts)
    refreshing = false
    if not ok or not next_view then
      return notify(failure or next_view, vim.log.levels.ERROR)
    end
    if comments.buf ~= buf or not vim.api.nvim_win_is_valid(win) then
      return
    end
    local old = parsed.files[comments.index]
    local view = vim.api.nvim_win_call(win, vim.fn.winsaveview)
    local fresh = next_view.parsed
    local index = old and (fresh.by_key[old.key] or fresh.renamed[old.key])
    local restore = index and fresh:included(index)
    if not restore then
      index = nil
      for i in ipairs(fresh.files) do
        if fresh:included(i) then
          index = i
          break
        end
      end
    end
    comments.reconcile(fresh, next_view.lines)
    parsed, lines, opts, M.scope = fresh, next_view.lines, next_opts, next_view.scope
    vim.api.nvim_win_call(win, function()
      select_file(index, 1, true)
      if restore then
        vim.fn.winrestview(view)
      end
    end)
    changed()
  end

  local actions = { R = function() refresh("R") end }
  if multi then
    actions.U = function() refresh("U") end
    actions.B = function() refresh("B") end
    actions.gB = function(co)
      local file = parsed.files[comments.index]
      co = co or (file and file.checkout)
      local function pick(choice)
        if choice then
          choose_base(choice, function(id, ref) refresh("gB", id, ref) end)
        end
      end
      if co then
        pick(co)
      else
        vim.ui.select(parsed.checkouts, {
          prompt = "Choose checkout",
          format_item = function(c) return c.repo .. " · " .. c.branch end,
        }, pick)
      end
    end
  end
  comments.attach(buf, select_file, parsed, changed)
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    callback = function()
      if comments.buf == buf then
        comments.attach(nil, nil, nil)
        comments.parsed = nil
      end
    end,
  })
  set_keymaps(buf)
  for key, action in pairs(actions) do
    vim.keymap.set("n", key, action, { buffer = buf, silent = true })
  end
  vim.api.nvim_create_autocmd("QuitPre", {
    buffer = buf,
    callback = function()
      if discard() then
        vim.bo[buf].modified = false
      end
    end,
  })
  changed()
  sync, update_tree = require("agentreview.tree").attach(buf, parsed, initial.workspace or #parsed.files > 1, select_file, root, actions)
  select_file(parsed.files[1] and 1 or nil)
  refresh_winbar()
end

function M.open(base)
  base = base ~= "" and base or nil
  local cwd = vim.fn.getcwd()
  local root
  if base then
    root = repo_root()
  else
    root = git.root(cwd) or cwd
  end
  if root then
    local visible = M.config.show_untracked
    if visible == nil then
      visible = not vim.tbl_contains(M.config.untracked_excludes or {}, "*")
    end
    show(root, { base = base, feature = false, untracked = visible, overrides = {}, selected = {} })
  end
end

local function open_rev(root, rev)
  show(root, { commit = rev, selected = {} })
end

function M.open_commit(rev)
  local root = repo_root()
  if not root then
    return
  end
  if rev ~= "" then
    return open_rev(root, rev)
  end
  local list, err = diff.commits(root)
  if not list then
    notify(err, vim.log.levels.ERROR)
    return
  end
  if #list == 0 then
    notify("no commits", vim.log.levels.ERROR)
    return
  end
  vim.ui.select(list, {
    prompt = "Select commit",
    format_item = function(c)
      return c.label
    end,
  }, function(choice)
    if choice then
      open_rev(root, choice.rev)
    end
  end)
end

function M.comment(o)
  if not ensure_review_buf() then
    return
  end
  if o.range == 0 then
    notify("select a block first", vim.log.levels.ERROR)
    return
  end
  comments.add({ first = o.line1, last = o.line2 })
end

function M.send()
  local pending = comments.sorted()
  local retained = #comments.items - #pending
  if retained > 0 then
    notify(("%d hidden or outdated comments excluded"):format(retained), vim.log.levels.WARN)
  end
  if #pending == 0 then
    notify("no comments to send", vim.log.levels.ERROR)
    return
  end
  local transport = get_transport()
  local root = M.root or repo_root()
  if not transport or not root then
    return
  end
  send.send({
    comments = pending,
    config = M.config,
    scope = M.scope,
    transport = transport,
    repo_root = root,
    template = M.config.prompt_template,
  }, function(ok, err)
    if not ok then
      notify(err, vim.log.levels.ERROR)
      return
    end
    if M.config.clear_on_send then
      comments.clear(pending)
    end
    refresh_winbar()
  end)
end

function M.target()
  local transport = get_transport()
  local root = M.root or repo_root()
  if not transport or not root then
    return
  end
  target.pick(transport, { repo_root = root }, function(t, err)
    if not t then
      notify(err, vim.log.levels.ERROR)
      return
    end
    refresh_winbar()
  end)
end

return M
