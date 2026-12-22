local comments = require("agentreview.comments")
local api = vim.api
local M = {}

local function items(parsed, closed, searching)
  local result, dirs, last = {}, {}, {}
  local function add(item)
    local parent = item.parent
    if parent then
      if last[parent] then
        last[parent].last = false
      end
      last[parent] = item
    end
    item.last = true
    result[#result + 1] = item
    return item
  end
  local function folder(key, path, parent, checkout, label)
    if not dirs[key] then
      dirs[key] = add({
        key = key, text = path, file = path, parent = parent, checkout = checkout,
        dir = true, open = not closed[key], label_text = label,
      })
    end
    return dirs[key]
  end
  local function checkout_folder(co)
    local repo = folder("repo:" .. co.repo, co.repo, nil, nil, co.repo)
    if not repo.open then
      return repo
    end
    return folder("checkout:" .. co.path, co.path, repo, co, co.branch)
  end
  for index, file in ipairs(parsed.files) do
    local co = file.checkout
    local path = co and file.path:sub(#co.prefix + 1) or file.path
    local parent
    if co and not searching then
      parent = checkout_folder(co)
    end
    if (searching or parsed:included(index)) and (not parent or parent.open) then
      local dir = ""
      if not searching then
        for name in path:gmatch("([^/]+)/") do
          dir = dir .. name .. "/"
          parent = folder("dir:" .. (co and co.path or "") .. "/" .. dir, dir:sub(1, -2), parent, co)
          if not parent.open then
            break
          end
        end
      end
      if not parent or parent.open then
        add({
          text = file.path .. (co and (" " .. co.branch) or ""),
          file = co and (co.path .. "/" .. path) or path,
          parent = parent, checkout = co, review_index = index,
          change = file.status, search = searching, count = file.comments,
        })
      end
    end
  end
  if not searching then
    for _, co in ipairs(parsed.checkouts) do
      if co.warning or (co.id and parsed.selected[co.id]) then
        checkout_folder(co)
      end
    end
    for id in pairs(parsed.selected) do
      if not parsed.by_id[id] then
        add({ text = "Missing checkout · Tab to deselect", missing = id })
      end
    end
    local stale = comments.outdated()
    if #stale > 0 then
      local group = folder("outdated", "Outdated", nil, nil, ("Outdated comments (%d)"):format(#stale))
      if group.open then
        for _, c in ipairs(stale) do
          add({ text = c.path, file = c.path, parent = group, stale = c })
        end
      end
    end
    if #result == 0 then
      add({ text = "No visible changes", empty = true })
    end
  end
  return result
end

function M.attach(review, parsed, open, select_file, root, actions)
  actions = actions or {}
  local picker
  local current, closed = 1, {}

  local selecting = false
  local function focus(p, key)
    if p.closed then
      return
    end
    for item, row in p:iter() do
      if (item.review_index or item.key) == key then
        p.list:view(row)
        return
      end
    end
  end

  local function refresh(p, key)
    p:find({ on_done = function()
      focus(p, key)
    end })
  end

  local function sync(index)
    current = index
    local file = parsed.files[index]
    if not file then
      return
    end
    local co = file.checkout
    local path = "dir:" .. (co and co.path or "") .. "/" .. (co and file.path:sub(#co.prefix + 1) or file.path)
    local changed = false
    for key in pairs(closed) do
      if vim.startswith(path, key) or (co and (key == "repo:" .. co.repo or key == "checkout:" .. co.path)) then
        closed[key], changed = nil, true
      end
    end
    if selecting or not picker or picker.closed then
      return
    end
    if not picker.input.filter:is_empty() then
      picker.input:set("", "")
      changed = true
    end
    if changed then
      refresh(picker, index)
    else
      focus(picker, index)
    end
  end

  local function mark(p, item)
    if item and item.missing then
      parsed.selected[item.missing] = nil
    end
    local co = item and item.checkout
    if co then
      parsed.selected[co.id] = not parsed.selected[co.id] or nil
    elseif not item or not item.missing then
      return
    end
    if not parsed:included(current) then
      local win = vim.fn.bufwinid(review)
      for i in ipairs(parsed.files) do
        if win ~= -1 and parsed:included(i) then
          selecting = true
          api.nvim_win_call(win, function()
            select_file(i)
          end)
          selecting = false
          break
        end
      end
    end
    if item.search then
      p.list:update({ force = true })
    else
      refresh(p, co and ("checkout:" .. co.path) or current)
    end
  end

  local function confirm(p, item)
    if not item then
      return
    end
    if item.empty or item.missing then
      return
    end
    if item.stale then
      return comments.inspect(item.stale)
    end
    if item.dir then
      if item.label_text and item.checkout and next(parsed.selected) and not parsed.selected[item.checkout.id] then
        return vim.notify("agentreview: press Tab to include this checkout")
      end
      closed[item.key] = item.open or nil
      refresh(p, item.key)
      return
    end
    if not parsed:included(item.review_index) then
      return vim.notify("agentreview: press Tab to include this checkout")
    end
    local win = vim.fn.bufwinid(review)
    if win ~= -1 then
      api.nvim_set_current_win(win)
      select_file(item.review_index)
    end
  end

  local function collapse(p, item)
    if item and not item.open then
      item = item.parent
    end
    if item then
      confirm(p, item)
    end
  end

  local function close(immediate)
    if picker and not picker.closed then
      picker:close()
      if immediate then
        picker.layout:close()
      end
    end
  end

  local function toggle()
    if picker and not picker.closed then
      close(true)
      return
    end
    local ok, snacks = pcall(require, "snacks")
    if not ok then
      vim.notify("agentreview: install snacks.nvim for the changed-file tree", vim.log.levels.WARN)
      return
    end
    sync(current)
    local searching = false
    local keys = { l = "confirm", h = "collapse", ["<Tab>"] = "mark_checkout", ["<leader>e"] = "close" }
    for key, action in pairs(actions) do
      keys[key] = function(p, item)
        action(item and item.checkout)
      end
    end
    picker = snacks.picker.pick({
      source = "agentreview",
      title = parsed.title or ("Changes (%d)"):format(#parsed.files),
      show_empty = true,
      cwd = root,
      filter = {
        transform = function(p, filter)
          local active = not filter:is_empty()
          if active ~= searching then
            searching = active
            p.opts.formatters.file.filename_only = not active
            return true
          end
        end,
      },
      finder = function()
        return items(parsed, closed, searching)
      end,
      format = function(item, p)
        local fmt = snacks.picker.format
        local co = item.checkout
        if item.empty or item.missing then
          return { { item.text, "Comment" } }
        end
        if item.stale then
          local parts = fmt.tree(item, p)
          table.insert(parts, { "! " .. item.stale.path .. ":" .. item.stale.start, "WarningMsg" })
          return parts
        end
        if item.label_text then
          local parts = fmt.tree(item, p)
          local checked = co and parsed.selected[co.id]
          local hidden = co and next(parsed.selected) and not checked
          local icon = item.open and not hidden and "▾ " or "▸ "
          table.insert(parts, { icon .. (checked and "✓ " or ""), "SnacksPickerDirectory" })
          table.insert(parts, { item.label_text, hidden and "Comment" or "Title" })
          if co then
            if co.base then
              table.insert(parts, { " ← " .. co.base, "Special" })
            elseif co.warning then
              table.insert(parts, { " ! " .. co.warning, "WarningMsg" })
            end
            table.insert(parts, { co.linked and "  worktree" or "  local", "Comment" })
          end
          return parts
        end
        local parts = fmt.file(item, p)
        if item.change then
          local groups = { A = "DiffAdd", D = "DiffDelete", R = "Special" }
          table.insert(parts, { " " .. item.change, groups[item.change] or "Changed" })
        end
        if item.count then
          table.insert(parts, { "  " .. item.count, "DiagnosticInfo" })
        end
        if item.search and co then
          table.insert(parts, { "  " .. (parsed.selected[co.id] and "✓ " or "") .. co.branch, "Special" })
        end
        return parts
      end,
      formatters = { file = { filename_only = true } },
      layout = { preset = "sidebar", preview = false },
      matcher = { sort_empty = false },
      focus = "list",
      enter = false,
      auto_close = false,
      confirm = confirm,
      actions = { collapse = collapse, mark_checkout = mark },
      win = {
        list = { keys = keys },
        input = { keys = { ["<Tab>"] = { "mark_checkout", mode = { "i", "n" } } } },
      },
      on_show = function(p)
        focus(p, current)
      end,
    })
  end

  vim.keymap.set("n", "<leader>e", toggle, { buffer = review, desc = "Toggle changed files" })
  api.nvim_create_autocmd({ "QuitPre", "BufWinLeave" }, {
    buffer = review,
    callback = function(event)
      if event.event ~= "QuitPre" or not vim.bo[review].modified then
        close(event.event == "QuitPre")
      end
    end,
  })
  if open then
    toggle()
  end
  local function update(snapshot, index)
    parsed, current = snapshot, index
    if picker and not picker.closed then
      picker.title = parsed.title
      local item = picker:current()
      local key = item and item.key or current
      refresh(picker, key)
    end
  end
  return sync, update
end

return M
