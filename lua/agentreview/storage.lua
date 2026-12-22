local uv = vim.uv
local M = {}

local function directory(create)
  local dir = vim.fn.stdpath("cache")
  if create and not uv.fs_stat(dir) then
    vim.fn.mkdir(dir, "p", 448)
  end
  for _, name in ipairs({ "agentreview", "exports" }) do
    dir = dir .. "/" .. name
    local stat, err, code = uv.fs_lstat(dir)
    if not stat and code == "ENOENT" then
      if not create then
        return nil
      end
      uv.fs_mkdir(dir, 448)
      stat, err = uv.fs_lstat(dir)
    end
    if not stat or stat.type ~= "directory" then
      return nil, err or ("unsafe export directory " .. dir)
    end
  end
  return dir
end

function M.cleanup(config)
  local dir, err = directory(false)
  if not dir then
    if err then
      return nil, err
    end
    return 0
  end
  local cutoff = os.time() - (config.export_retention_days or 7) * 86400
  local scan, failure = uv.fs_scandir(dir)
  if not scan then
    return nil, failure
  end
  local count = 0
  while true do
    local name = uv.fs_scandir_next(scan)
    if not name then
      break
    end
    local timestamp, id = name:match("^review%-(%d+)%-([a-f0-9]+)%.md$")
    if id and #id == 32 then
      local path = dir .. "/" .. name
      local stat = uv.fs_lstat(path)
      if stat and stat.type == "file" then
        if tonumber(timestamp) <= cutoff then
          local ok, why, code = uv.fs_unlink(path)
          if not ok and code ~= "ENOENT" then
            return nil, why
          end
        else
          count = count + 1
        end
      end
    end
  end
  return count
end

function M.write(text, config)
  local count, err = M.cleanup(config)
  if not count then
    return nil, err
  end
  local dir, failure = directory(true)
  if not dir then
    return nil, failure
  end
  local limit = config.export_max_files or 100
  local full = "export limit reached; review old files in " .. dir .. " or increase export_max_files"
  if count >= limit then
    return nil, full
  end
  local id = uv.random(16):gsub(".", function(c)
    return ("%02x"):format(c:byte())
  end)
  local path = ("%s/review-%d-%s.md"):format(dir, os.time(), id)
  local flags = uv.constants
  local fd, reason = uv.fs_open(path, flags.O_WRONLY + flags.O_CREAT + flags.O_EXCL, 384)
  if not fd then
    return nil, reason
  end
  local n, write_err = uv.fs_write(fd, text, 0)
  local ok, close_err = uv.fs_close(fd)
  -- A second Neovim process may have reserved the last slot concurrently.
  local total, scan_err = M.cleanup(config)
  if n ~= #text or not ok or not total or total > limit then
    uv.fs_unlink(path)
    return nil, write_err or close_err or scan_err or (n ~= #text and "incomplete export" or full)
  end
  return path
end

return M
