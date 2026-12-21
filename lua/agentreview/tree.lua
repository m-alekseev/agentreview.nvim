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
  for index, file in ipairs(parsed.files) do
    local co = file.checkout
    local path = co and file.path:sub(#co.prefix + 1) or file.path
    local parent
    if co and not searching then
      parent = folder("repo:" .. co.repo, co.repo, nil, nil, co.repo)
      if parent.open then
        parent = folder("checkout:" .. co.path, co.path, parent, co, co.branch)
      end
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
          change = file.status, search = searching,
        })
      end
    end
  end
  return result
end

function M.attach(review, parsed, open, select_file, root)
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
    local co = item and item.checkout
    if not co then
      return
    end
    parsed.selected[co] = not parsed.selected[co] or nil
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
      refresh(p, "checkout:" .. co.path)
    end
  end

  local function confirm(p, item)
    if not item then
      return
    end
    if item.dir then
      if item.label_text and item.checkout and next(parsed.selected) and not parsed.selected[item.checkout] then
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
    picker = snacks.picker.pick({
      source = "agentreview",
      title = ("Changes (%d)"):format(#parsed.files),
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
        if item.label_text then
          local parts = fmt.tree(item, p)
          local checked = co and parsed.selected[co]
          local hidden = co and next(parsed.selected) and not checked
          local icon = item.open and not hidden and "▾ " or "▸ "
          table.insert(parts, { icon .. (checked and "✓ " or ""), "SnacksPickerDirectory" })
          table.insert(parts, { item.label_text, hidden and "Comment" or "Title" })
          if co then
            table.insert(parts, { co.linked and "  worktree" or "  local", "Comment" })
          end
          return parts
        end
        local parts = fmt.file(item, p)
        if item.change then
          local groups = { A = "DiffAdd", D = "DiffDelete", R = "Special" }
          table.insert(parts, { " " .. item.change, groups[item.change] or "Changed" })
        end
        if item.search and co then
          table.insert(parts, { "  " .. (parsed.selected[co] and "✓ " or "") .. co.branch, "Special" })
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
        list = { keys = { l = "confirm", h = "collapse", ["<Tab>"] = "mark_checkout", ["<leader>e"] = "close" } },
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
      close(event.event == "QuitPre")
    end,
  })
  if open then
    toggle()
  end
  return sync
end

return M
