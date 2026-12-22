local M = {}

function M.run(args, cwd, ok_codes)
  local cmd = { "git", "-c", "core.quotepath=false" }
  vim.list_extend(cmd, args)
  local res = vim.system(cmd, { text = true, cwd = cwd }):wait()
  local ok = res.code == 0
  for _, code in ipairs(ok_codes or {}) do
    if res.code == code then
      ok = true
    end
  end
  if not ok then
    return nil, vim.trim(res.stderr or "")
  end
  return res.stdout
end

function M.root(cwd)
  local out, err = M.run({ "rev-parse", "--show-toplevel" }, cwd)
  if not out then
    return nil, err ~= "" and err or "not a git repository"
  end
  return vim.trim(out)
end

local skip = {
  [".git"] = true,
  [".venv"] = true,
  [".cache"] = true,
  node_modules = true,
  venv = true,
  dist = true,
  build = true,
  target = true,
  vendor = true,
}

function M.has_git_marker(path)
  local marker = vim.uv.fs_lstat(path .. "/.git")
  return marker and (marker.type == "directory" or marker.type == "file")
end

function M.discover(root)
  local prefixes = M.has_git_marker(root) and { "" } or {}
  local function scan(prefix, depth)
    for name, kind in vim.fs.dir(root .. "/" .. prefix) do
      if kind == "directory" and not skip[name] then
        local child = prefix .. name
        if M.has_git_marker(root .. "/" .. child) then
          prefixes[#prefixes + 1] = child .. "/"
        elseif depth < 2 then
          scan(child .. "/", depth + 1)
        end
      end
    end
  end
  scan("", 1)
  table.sort(prefixes)
  return prefixes
end

local function common_dir(path)
  local out = M.run({ "rev-parse", "--path-format=absolute", "--git-common-dir" }, path)
  return out and vim.uv.fs_realpath(vim.trim(out))
end

local function worktrees(path)
  local out, err = M.run({ "worktree", "list", "--porcelain", "-z" }, path)
  if not out then
    return nil, err
  end
  local records = {}
  for block in vim.gsplit(out, "\0\0", { plain = true, trimempty = true }) do
    local entry = {}
    for field in vim.gsplit(block, "\0", { plain = true }) do
      local key, value = field:match("^(%S+)%s?(.*)$")
      entry[key] = value
    end
    records[#records + 1] = entry
  end
  return records
end

function M.checkouts(root)
  local result, seen, local_paths = {}, {}, {}
  local prefixes = M.discover(root)
  for _, prefix in ipairs(prefixes) do
    local path = vim.uv.fs_realpath(root .. "/" .. prefix)
    if path then
      local_paths[path] = prefix
    end
  end
  for _, prefix in ipairs(prefixes) do
    local path = vim.uv.fs_realpath(root .. "/" .. prefix)
    if path and not seen[path] then
      local entries, err = worktrees(path)
      if not entries then
        return nil, path .. ": " .. err
      end
      local main = entries[1]
      local main_path = vim.uv.fs_realpath(main.worktree)
      local repo_prefix = local_paths[main_path] or prefix
      local repo = repo_prefix == "" and vim.fs.basename(root) or repo_prefix:sub(1, -2)
      local common
      for _, entry in ipairs(entries) do
        local dir = vim.uv.fs_realpath(entry.worktree)
        if entry == main and main_path and not M.has_git_marker(main_path) and not entry.bare
          and main_path == M.git_dir(path) then
          -- Submodules can report their administrative directory as the main worktree.
          dir = path
        end
        if dir and not seen[dir] and not entry.bare and not entry.prunable and M.has_git_marker(dir) then
          if dir ~= path then
            common = common or common_dir(path)
          end
          if dir == path or (common and common_dir(dir) == common) then
            seen[dir] = true
            local branch = entry.branch and entry.branch:gsub("^refs/heads/", "")
            result[#result + 1] = {
              path = dir,
              id = (common_dir(dir) or dir) .. "\0" .. dir,
              prefix = repo_prefix,
              repo = repo,
              branch = branch or ("detached " .. entry.HEAD:sub(1, 8)),
              linked = entry ~= main,
            }
          end
        end
      end
    end
  end
  return result
end

function M.branches(cwd)
  local out, err = M.run({ "for-each-ref", "--format=%(refname)", "refs/heads", "refs/remotes" }, cwd)
  if not out then
    return nil, err
  end
  return vim.split(out, "\n", { plain = true, trimempty = true })
end

function M.feature_base(co, override)
  local ref = override or M.run({ "symbolic-ref", "-q", "refs/remotes/origin/HEAD" }, co.path)
  ref = ref and vim.trim(ref)
  local base = ref and M.run({ "merge-base", "HEAD", ref }, co.path)
  if not base or vim.trim(base) == "" then
    co.warning = "no merge base" .. (ref and (" for " .. ref) or "") .. " · pending only · gB"
    return
  end
  co.base = ref:gsub("^refs/remotes/", ""):gsub("^refs/heads/", "")
  co.merge_base = vim.trim(base)
end

function M.git_dir(cwd)
  local out, err = M.run({ "rev-parse", "--absolute-git-dir" }, cwd)
  if not out then
    return nil, err
  end
  return vim.trim(out)
end

return M
