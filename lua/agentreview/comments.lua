local diff = require("agentreview.diff")

local M = { items = {} }

local ns = vim.api.nvim_create_namespace("agentreview")

vim.api.nvim_set_hl(0, "AgentReviewRange", { link = "Visual", default = true })
vim.api.nvim_set_hl(0, "AgentReviewComment", { link = "DiagnosticInfo", default = true })

local function render(c)
  local opts = { id = c.mark, hl_group = "AgentReviewRange" }
  if c.charwise then
    opts.end_row, opts.end_col = c.last - 1, c.ec
  else
    opts.end_row, opts.end_col, opts.hl_eol = c.last, 0, true
  end
  c.mark = vim.api.nvim_buf_set_extmark(M.buf, ns, c.first - 1, c.charwise and c.sc or 0, opts)

  local virt = {}
  for _, line in ipairs(vim.split(c.text, "\n", { plain = true })) do
    virt[#virt + 1] = { { "▎ " .. line, "AgentReviewComment" } }
  end
  c.vmark = vim.api.nvim_buf_set_extmark(M.buf, ns, c.first - 1, 0, { id = c.vmark, virt_lines = virt, virt_lines_above = true })
end

local function input(initial, cb)
  local b = vim.api.nvim_create_buf(false, true)
  vim.bo[b].bufhidden = "wipe"
  if initial ~= "" then
    vim.api.nvim_buf_set_lines(b, 0, -1, false, vim.split(initial, "\n", { plain = true }))
  end
  local win = vim.api.nvim_open_win(b, true, {
    relative = "cursor",
    row = 1,
    col = 0,
    width = 60,
    height = 5,
    style = "minimal",
    border = "rounded",
    title = " Comment ",
    title_pos = "left",
  })
  vim.wo[win].wrap = true

  local function close()
    vim.cmd.stopinsert()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end
  local function save()
    local text = vim.trim(table.concat(vim.api.nvim_buf_get_lines(b, 0, -1, false), "\n"))
    close()
    if text ~= "" then
      cb(text)
    end
  end

  vim.keymap.set({ "i", "n" }, "<CR>", save, { buffer = b })
  vim.keymap.set({ "i", "n" }, "<Esc>", close, { buffer = b })
  vim.keymap.set("i", "<S-CR>", function()
    local row, col = unpack(vim.api.nvim_win_get_cursor(0))
    local line = vim.api.nvim_get_current_line()
    vim.api.nvim_buf_set_lines(b, row - 1, row, false, { line:sub(1, col), line:sub(col + 1) })
    vim.api.nvim_win_set_cursor(0, { row + 1, 0 })
  end, { buffer = b })

  vim.cmd.startinsert({ bang = true })
end

function M.attach(buf, select_file, review)
  M.review = review
  M.buf, M.select_file, M.items = buf, select_file, {}
  M.index = nil
end

function M.display(index, parsed)
  M.index, M.parsed = index, parsed
  vim.api.nvim_buf_clear_namespace(M.buf, ns, 0, -1)
  for _, c in ipairs(M.items) do
    if c.index == index then
      render(c)
    end
  end
end

function M.clear(sent)
  if M.buf and vim.api.nvim_buf_is_valid(M.buf) then
    vim.api.nvim_buf_clear_namespace(M.buf, ns, 0, -1)
  end
  M.items = sent and vim.tbl_filter(function(c)
    return not vim.tbl_contains(sent, c)
  end, M.items) or {}
end

function M.sorted()
  local list = vim.tbl_filter(function(c)
    return M.review:included(c.index)
  end, M.items)
  table.sort(list, function(a, b)
    if a.index ~= b.index then
      return a.index < b.index
    end
    return a.first < b.first
  end)
  return list
end

function M.at(lnum)
  for _, c in ipairs(M.sorted()) do
    if c.index == M.index and c.first <= lnum and lnum <= c.last then
      return c
    end
  end
end

function M.add(sel)
  local range, err = diff.range(M.parsed, sel.first, sel.last)
  if not range then
    vim.notify("agentreview: " .. err, vim.log.levels.ERROR)
    return
  end
  local snippet = vim.api.nvim_buf_get_lines(M.buf, sel.first - 1, sel.last, false)
  local index = M.index
  input("", function(text)
    local c = {
      index = index,
      checkout = M.review.files[index].checkout,
      path = range.path,
      start = range.start,
      ["end"] = range["end"],
      snippet = snippet,
      selected = sel.charwise and sel.selected or nil,
      text = text,
      first = sel.first,
      last = sel.last,
      charwise = sel.charwise,
      sc = sel.sc,
      ec = sel.ec,
    }
    M.items[#M.items + 1] = c
    if c.index == M.index then
      render(c)
    end
  end)
end

function M.edit(c)
  input(c.text, function(text)
    c.text = text
    if c.index == M.index then
      render(c)
    end
  end)
end

function M.delete(c)
  vim.api.nvim_buf_del_extmark(M.buf, ns, c.mark)
  vim.api.nvim_buf_del_extmark(M.buf, ns, c.vmark)
  for i, item in ipairs(M.items) do
    if item == c then
      table.remove(M.items, i)
      break
    end
  end
end

function M.jump(forward)
  local cur = vim.api.nvim_win_get_cursor(0)[1]
  local list = M.sorted()
  for i = 1, #list do
    local c = list[forward and i or #list - i + 1]
    local delta = c.index == M.index and c.first - cur or c.index - M.index
    if (forward and delta > 0) or (not forward and delta < 0) then
      M.select_file(c.index, c.first)
      return
    end
  end
end

function M.list()
  local items = {}
  local sorted = M.sorted()
  for _, c in ipairs(sorted) do
    items[#items + 1] = {
      bufnr = M.buf,
      lnum = c.first,
      text = ("%s:%d-%d %s"):format(c.checkout and (c.checkout.branch .. " " .. c.path) or c.path, c.start, c["end"], c.text:gsub("\n", " ")),
    }
  end
  vim.fn.setqflist({}, " ", { title = "Agent review comments", items = items })
  vim.cmd.copen()
  vim.keymap.set("n", "<CR>", function()
    local c = sorted[vim.fn.line(".")]
    local win = vim.fn.bufwinid(M.buf)
    if c and win ~= -1 then
      vim.api.nvim_set_current_win(win)
      M.select_file(c.index, c.first)
    end
  end, { buffer = true })
end

return M
