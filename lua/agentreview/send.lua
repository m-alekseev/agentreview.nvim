local export = require("agentreview.export")
local storage = require("agentreview.storage")
local target = require("agentreview.target")

local M = {}

function M.send(opts, done)
  target.get(opts.transport, { repo_root = opts.repo_root }, function(t, terr)
    if not t then
      return done(false, terr)
    end
    local path, err = storage.write(export.render(opts.comments, opts.scope), opts.config or {})
    if not path then
      return done(false, err)
    end
    local prompt = opts.template:gsub("{path}", function()
      return path
    end)
    local called, ok, reason = pcall(opts.transport.send, t, prompt)
    if called and ok then
      return done(true)
    end
    if not called then
      reason = ok
    end
    local code = type(reason) == "table" and reason.code
    if code == "blocked" or code == "not_sent" then
      vim.uv.fs_unlink(path)
    end
    if code == "blocked" then
      return done(false, "agent is blocked; comments kept", "blocked")
    end
    done(false, type(reason) == "table" and reason.message or tostring(reason))
  end)
end

return M
