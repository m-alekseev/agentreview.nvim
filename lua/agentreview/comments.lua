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

function M.attach(buf, select_file, review, changed)
  M.changed = changed or function() end
  M.review = review
  M.buf, M.select_file, M.items = buf, select_file, {}
  M.index = nil
end

function M.display(index, parsed)
  M.index, M.parsed = index, parsed
  vim.api.nvim_buf_clear_namespace(M.buf, ns, 0, -1)
  for _, c in ipairs(M.items) do
    if index and c.index == index then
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
  M.changed()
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

local function anchor(sel)
  local range, err = diff.range(M.parsed, sel.first, sel.last)
  if not range then
    vim.notify("agentreview: " .. err, vim.log.levels.ERROR)
    return
  end
  local file = M.review.files[M.index]
  local lines = vim.api.nvim_buf_get_lines(M.buf, 0, -1, false)
  return {
    index = M.index,
    key = file.key,
    checkout = file.checkout,
    feature = M.review.options.feature,
    path = range.path,
    start = range.start,
    ["end"] = range["end"],
    snippet = vim.list_slice(lines, sel.first, sel.last),
    fingerprint = vim.fn.sha256(table.concat(lines, "\n")),
    first = sel.first,
    last = sel.last,
    selected = sel.selected,
    charwise = sel.charwise,
    sc = sel.sc,
    ec = sel.ec,
  }
end

local function locate(c, lines, file, stop)
  if not file.fingerprint then
    file.fingerprint = vim.fn.sha256(table.concat(lines, "\n", file.line, stop))
  end
  if file.fingerprint == c.fingerprint then
    return file.line + c.first - 1
  end
  local match
  for i = file.line, stop - #c.snippet + 1 do
    if lines[i] == c.snippet[1] and vim.deep_equal(c.snippet, vim.list_slice(lines, i, i + #c.snippet - 1)) then
      if match then
        return nil
      end
      match = i
    end
  end
  return match
end

function M.reconcile(review, lines)
  for _, c in ipairs(M.items) do
    local i = review.by_key[c.key] or review.renamed[c.key]
    local file = review.files[i]
    local co = c.checkout and review.by_id[c.checkout.id]
    local relative = co and c.path:sub(#c.checkout.prefix + 1)
    local hidden = co and ((not review.options.untracked and co.untracked[co.prefix .. relative])
      or c.feature ~= review.options.feature)
    c.index, c.mark, c.vmark = nil, nil, nil
    if file and (not co or co.branch == c.checkout.branch) then
      local stop = review.files[i + 1] and review.files[i + 1].line - 1 or #lines
      local found = locate(c, lines, file, stop)
      if found then
        local last = found + #c.snippet - 1
        local range = diff.range(review, found, last)
        if range then
          c.first, c.last = found - file.line + 1, last - file.line + 1
          c.start, c["end"] = range.start, range["end"]
          c.path, c.key, c.index, c.checkout = file.path, file.key, i, file.checkout
          c.fingerprint = file.fingerprint
          c.feature = review.options.feature
        end
      end
    end
    c.outdated = not c.index and (c.outdated or not hidden)
  end
  M.review, M.index = review, nil
end

function M.add(sel)
  local c = anchor(sel)
  if not c then
    return
  end
  input("", function(text)
    c.text = text
    M.items[#M.items + 1] = c
    if c.index == M.index then
      render(c)
    end
    M.changed()
  end)
end

function M.outdated()
  return vim.tbl_filter(function(c)
    return c.outdated
  end, M.items)
end

local function describe(c)
  return ("%s:%d-%d %s"):format(c.checkout and (c.checkout.branch .. " " .. c.path) or c.path,
    c.start, c["end"], c.text:gsub("\n", " "))
end

function M.reattach(sel)
  local stale = M.outdated()
  if #stale == 0 then
    return vim.notify("agentreview: no outdated comments")
  end
  local replacement = anchor(sel)
  if not replacement then
    return
  end
  vim.ui.select(stale, { prompt = "Reattach comment", format_item = describe }, function(choice)
    if choice then
      for i, c in ipairs(M.items) do
        if c == choice then
          replacement.text = c.text
          M.items[i] = replacement
          render(replacement)
          M.changed()
          break
        end
      end
    end
  end)
end

function M.inspect(c)
  local message = table.concat({ describe(c), c.checkout and c.checkout.path or "", table.concat(c.snippet, "\n"),
    "", "Select lines in the diff and press gc to reattach." }, "\n")
  if vim.fn.confirm(message, "&Keep\n&Delete", 1) == 2 then
    M.delete(c)
  end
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
  if c.index and c.index == M.index then
    vim.api.nvim_buf_del_extmark(M.buf, ns, c.mark)
    vim.api.nvim_buf_del_extmark(M.buf, ns, c.vmark)
  end
  for i, item in ipairs(M.items) do
    if item == c then
      table.remove(M.items, i)
      M.changed()
      break
    end
  end
end

function M.jump(forward)
  if not M.index then
    return
  end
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
  local sorted = vim.list_extend(M.sorted(), M.outdated())
  for _, c in ipairs(sorted) do
    items[#items + 1] = {
      bufnr = M.buf,
      lnum = c.first,
      text = (c.outdated and "[outdated] " or "") .. describe(c),
    }
  end
  vim.fn.setqflist({}, " ", { title = "Agent review comments", items = items })
  vim.cmd.copen()
  vim.keymap.set("n", "<CR>", function()
    local c = sorted[vim.fn.line(".")]
    local win = vim.fn.bufwinid(M.buf)
    if c and c.outdated then
      return M.inspect(c)
    end
    if c and win ~= -1 and c.index then
      vim.api.nvim_set_current_win(win)
      M.select_file(c.index, c.first)
    end
  end, { buffer = true })
end

return M
