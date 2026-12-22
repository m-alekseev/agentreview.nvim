local git = require("agentreview.git")

local M = {}

function M.parse(lines, owners)
  local files, hunks, map, file_of = {}, {}, {}, {}
  local file, in_hunk, old_n, new_n

  local checkout
  for lnum, line in ipairs(lines) do
    checkout = (owners and owners[lnum]) or checkout
    local gb = line:match("^diff %-%-git a/.* b/(.*)$")
    if gb then
      file = { path = gb, line = lnum, binary = false, checkout = checkout, status = "M" }
      files[#files + 1] = file
      in_hunk = false
    elseif file and not in_hunk and line:match("^rename from ") then
      file.old_path = line:sub(13)
    elseif file and not in_hunk and line:match("^rename to ") then
      file.path = line:sub(11)
      file.status = "R"
    elseif file and not in_hunk and line:match("^new file mode ") then
      file.status = "A"
    elseif file and not in_hunk and line:match("^deleted file mode ") then
      file.status = "D"
    elseif file and not in_hunk and line:match("^%+%+%+ b/") then
      file.path = vim.trim(line:sub(7))
    elseif file and not in_hunk and line:match("^Binary files ") then
      file.binary = true
    elseif file and line:match("^@@ ") then
      local a, c = line:match("^@@ %-(%d+),?%d* %+(%d+),?%d* @@")
      if a then
        old_n, new_n, in_hunk = tonumber(a), tonumber(c), true
        hunks[#hunks + 1] = { line = lnum, file = #files }
      end
    elseif in_hunk then
      local ch = line:sub(1, 1)
      if ch == "+" then
        map[lnum] = { kind = "add", side = "new", num = new_n }
        new_n = new_n + 1
      elseif ch == "-" then
        map[lnum] = { kind = "del", side = "old", num = old_n }
        old_n = old_n + 1
      elseif ch == " " or line == "" then
        map[lnum] = { kind = "ctx", side = "new", num = new_n }
        old_n, new_n = old_n + 1, new_n + 1
      end
    end
    if file then
      file_of[lnum] = #files
    end
  end

  return { files = files, hunks = hunks, map = map, file_of = file_of }
end

function M.range(parsed, s, e)
  local first = parsed.file_of[s]
  if not first then
    return nil, "selection is outside the diff"
  end
  local start_num, end_num
  for l = s, e do
    if parsed.file_of[l] ~= first then
      return nil, "selection crosses a file boundary"
    end
    local m = parsed.map[l]
    if m then
      start_num = start_num or m.num
      end_num = m.num
    end
  end
  if not start_num then
    return nil, "selection has no diff lines"
  end
  return { path = parsed.files[first].path, start = start_num, ["end"] = end_num }
end

local function default_base(root)
  if git.run({ "rev-parse", "--verify", "-q", "HEAD" }, root) then
    return "HEAD"
  end
  local tree = git.run({ "hash-object", "-t", "tree", "/dev/null" }, root)
  return tree and vim.trim(tree) or "HEAD"
end

local function collect(base, co, commit, excludes, options)
  local root, prefix = co.path, co.prefix
  local args = { "diff", "--no-color", "--no-ext-diff", base or co.merge_base or default_base(root), "--" }
  if commit then
    args = { "show", "--format=", "--no-color", "--no-ext-diff", "--diff-merges=first-parent", commit, "--" }
  end
  if not base and not commit then
    table.insert(args, 2, "--ignore-submodules=untracked")
  end
  local src, dst = "--src-prefix=a/" .. prefix, "--dst-prefix=b/" .. prefix
  table.insert(args, 2, src)
  table.insert(args, 3, dst)
  local out, err = git.run(args, root)
  if not out then
    return nil, err
  end
  if prefix ~= "" then
    out = out:gsub("\n(rename [^ ]+ )", "\n%1" .. prefix:gsub("%%", "%%%%"))
  end
  local chunks = { out }
  if not base and not commit then
    local list = { "ls-files", "-z", "--others", "--exclude-standard" }
    for _, pattern in ipairs(excludes or {}) do
      if pattern ~= "*" then
        table.insert(list, "--exclude=" .. pattern)
      end
    end
    local untracked, list_err = git.run(list, root)
    if not untracked then
      return nil, list_err
    end
    for path in vim.gsplit(untracked, "\0", { plain = true, trimempty = true }) do
      if not vim.endswith(path, "/") then
        co.untracked[prefix .. path] = true
        if options.untracked then
          local d, diff_err = git.run({
            "diff", src, dst, "--no-color", "--no-index", "--", "/dev/null", path,
          }, root, { 1 })
          if not d then
            return nil, diff_err
          end
          chunks[#chunks + 1] = d
        end
      end
    end
  end
  return table.concat(chunks)
end

function M.commits(root)
  local out, err = git.run({ "log", "-n", "50", "--format=%h%x09%s%x09%ar" }, root)
  if not out then
    return nil, err
  end
  local list = {}
  for line in vim.gsplit(out, "\n", { plain = true, trimempty = true }) do
    local rev, subject, age = line:match("^([^\t]+)\t(.*)\t([^\t]*)$")
    if rev then
      list[#list + 1] = { rev = rev, label = ("%s %s (%s)"):format(rev, subject, age) }
    end
  end
  return list
end

function M.build(base, root, commit, excludes, options)
  options = options or { untracked = not vim.tbl_contains(excludes or {}, "*") }
  local checkouts, err
  if base or commit then
    checkouts = { { path = root, prefix = "" } }
  else
    checkouts, err = git.checkouts(root)
  end
  if not checkouts then
    return nil, err
  end
  if #checkouts == 0 then
    return nil, "no Git repositories found in " .. root
  end
  local lines, owners, count = {}, {}, 0
  for _, checkout in ipairs(checkouts) do
    checkout.untracked = {}
    if options.feature and not base and not commit then
      git.feature_base(checkout, (options.overrides or {})[checkout.id])
    end
    local text, failure = collect(base, checkout, commit, excludes, options)
    count = count + vim.tbl_count(checkout.untracked)
    if not text then
      return nil, checkout.path .. ": " .. failure
    end
    if text ~= "" then
      if checkout.branch then
        owners[#lines + 1] = checkout
      end
      local chunk = vim.split(text, "\n", { plain = true })
      if chunk[#chunk] == "" then
        chunk[#chunk] = nil
      end
      vim.list_extend(lines, chunk)
    end
  end
  local parsed = M.parse(lines, owners)
  if #lines > 0 and #parsed.files == 0 then
    return nil, "could not identify files in the diff"
  end
  parsed.checkouts, parsed.options, parsed.count = checkouts, options, count
  parsed.selected = options.selected or {}
  parsed.by_key, parsed.renamed, parsed.by_id = {}, {}, {}
  for _, co in ipairs(checkouts) do
    if co.id then
      parsed.by_id[co.id] = co
    end
  end
  for i, file in ipairs(parsed.files) do
    local co = file.checkout
    local prefix = co and co.prefix or ""
    local id = (co and co.id or root) .. "\0"
    file.key = id .. file.path:sub(#prefix + 1)
    parsed.by_key[file.key] = i
    if file.old_path then
      parsed.renamed[id .. file.old_path:sub(#prefix + 1)] = i
    end
    if co and co.untracked[file.path] then
      file.status = "?"
    end
  end
  function parsed:included(index)
    local file = self.files[index]
    return file and (not next(self.selected) or self.selected[file.checkout.id])
  end
  return lines, parsed, #checkouts > 1 or checkouts[1].prefix ~= ""
end

function M.next_hunk(parsed, forward)
  local list = parsed.hunks
  local cur = vim.api.nvim_win_get_cursor(0)[1]
  local target
  if forward then
    for _, item in ipairs(list) do
      if item.line > cur then
        target = item.line
        break
      end
    end
  else
    for i = #list, 1, -1 do
      if list[i].line < cur then
        target = list[i].line
        break
      end
    end
  end
  if target then
    vim.api.nvim_win_set_cursor(0, { target, 0 })
  end
end

return M
