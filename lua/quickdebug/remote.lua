local M = {}

local function notify(msg, level)
  vim.notify("[quickdebug] " .. msg, level or vim.log.levels.INFO)
end

-- Wraps s in single quotes and escapes any embedded single quotes.
-- Safe to use as a value in a remote shell command string.
local function rsh_quote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

-- Build a pkill -f pattern that matches the gdbserver process started for this config.
-- Uses the configured executable (which may be a full path) so custom gdbserver names
-- are killed correctly, not just processes whose command line contains "gdbserver".
local function gdbserver_pkill_pattern(remote)
  local exe = remote.gdbserver or "gdbserver"
  return rsh_quote(exe .. " :" .. tostring(remote.debug_port))
end

-- Returns a {sshpass, -p, pwd} prefix list, {} if no password, or nil if
-- sshpass is required but not installed.
local function password_argv(remote)
  local pwd = remote.password
  if not pwd or pwd == "" then return {} end
  if vim.fn.exepath("sshpass") == "" then
    notify("password is set but sshpass not found. Install it: sudo apt install sshpass", vim.log.levels.ERROR)
    return nil
  end
  return { "sshpass", "-p", pwd }
end

local SSH_OPTS = {
  "-o", "StrictHostKeyChecking=no",
  "-o", "UserKnownHostsFile=/dev/null",
  "-o", "LogLevel=ERROR",
}

-- Build a base SSH argv list. Returns nil if password setup fails.
local function ssh_argv(remote)
  local prefix = password_argv(remote)
  if not prefix then return nil end
  local argv = {}
  vim.list_extend(argv, prefix)
  vim.list_extend(argv, { "ssh", "-T" })
  vim.list_extend(argv, SSH_OPTS)
  if remote.ssh_port and remote.ssh_port ~= 22 then
    vim.list_extend(argv, { "-p", tostring(remote.ssh_port) })
  end
  return argv
end

-- Build a base SCP argv list. Returns nil if password setup fails.
local function scp_argv(remote)
  local prefix = password_argv(remote)
  if not prefix then return nil end
  local argv = {}
  vim.list_extend(argv, prefix)
  vim.list_extend(argv, { "scp" })
  vim.list_extend(argv, SSH_OPTS)
  if remote.ssh_port and remote.ssh_port ~= 22 then
    vim.list_extend(argv, { "-P", tostring(remote.ssh_port) })
  end
  return argv
end

function M.scp(cfg, on_success)
  local c = require("quickdebug.config")
  local binary = c.resolve_binary(cfg)
  if not binary then return end

  if not vim.uv.fs_stat(binary) then
    notify("Binary not found: " .. binary .. " (did you build?)", vim.log.levels.ERROR)
    return
  end

  local remote = cfg.remote
  local user_host = remote.user .. "@" .. remote.host

  -- Kill any running gdbserver and remove the old binary before SCP to avoid ETXTBSY.
  local rm_argv = ssh_argv(remote)
  if not rm_argv then return end
  vim.list_extend(rm_argv, {
    user_host,
    string.format(
      "pkill -f %s 2>/dev/null; rm -f %s 2>/dev/null; exit 0",
      gdbserver_pkill_pattern(remote),
      rsh_quote(remote.remote_path)
    ),
  })

  notify("Deploying to " .. user_host .. ":" .. remote.remote_path .. " ...")
  local errs = {}
  vim.fn.jobstart(rm_argv, {
    on_stderr = function(_, data)
      for _, l in ipairs(data) do
        if l ~= "" then table.insert(errs, l) end
      end
    end,
    on_exit = function(_, code)
      -- Cleanup is best-effort: warn on failure but always proceed to SCP.
      -- If the remote is truly unreachable, SCP will fail with a clear error.
      if code ~= 0 then
        notify("SSH pre-clean failed (exit " .. code .. "), attempting SCP anyway"
          .. (#errs > 0 and (": " .. table.concat(errs, " ")) or ""), vim.log.levels.WARN)
      end
      errs = {}
      local scp_av = scp_argv(remote)
      if not scp_av then return end
      -- SCP passes the remote path to the remote shell (scp -t <path>), so the path
      -- must be shell-quoted even though local jobstart uses an argv list.
      vim.list_extend(scp_av, { binary, user_host .. ":" .. rsh_quote(remote.remote_path) })
      vim.fn.jobstart(scp_av, {
        on_stderr = function(_, data)
          for _, l in ipairs(data) do
            if l ~= "" then table.insert(errs, l) end
          end
        end,
        on_exit = function(_, code)
          if code ~= 0 then
            notify("SCP failed (exit " .. code .. "): " .. table.concat(errs, " "), vim.log.levels.ERROR)
            return
          end
          notify("Deploy complete.")
          if on_success then on_success() end
        end,
      })
    end,
  })
end

function M.start_gdbserver(cfg, on_success)
  local remote = cfg.remote
  local user_host = remote.user .. "@" .. remote.host
  local gdbserver = remote.gdbserver or "gdbserver"
  local port = remote.debug_port

  local quoted_args = {}
  for _, a in ipairs(cfg.args or {}) do
    table.insert(quoted_args, rsh_quote(a))
  end
  local args_str = #quoted_args > 0 and (" " .. table.concat(quoted_args, " ")) or ""

  -- Start gdbserver in the background, capture its PID, then wait 300 ms and check
  -- whether the process is still alive. An immediate exit means a configuration error
  -- (bad binary path, wrong permissions, etc.); in that case the log is sent to stderr
  -- so the on_stderr / on_exit handlers below can surface a useful error message.
  local remote_cmd = string.format(
    "nohup %s :%d %s%s >/tmp/gdbserver_%d.log 2>&1 &\n"
    .. "GSPID=$!; sleep 0.3\n"
    .. "kill -0 \"$GSPID\" 2>/dev/null && exit 0 || { cat /tmp/gdbserver_%d.log >&2; exit 1; }",
    rsh_quote(gdbserver), port, rsh_quote(remote.remote_path), args_str, port, port
  )

  local argv = ssh_argv(remote)
  if not argv then return end
  vim.list_extend(argv, { user_host, remote_cmd })

  notify("Starting gdbserver on " .. user_host .. ":" .. port .. " ...")
  local errs = {}
  vim.fn.jobstart(argv, {
    on_stderr = function(_, data)
      for _, l in ipairs(data) do
        if l ~= "" then table.insert(errs, l) end
      end
    end,
    on_exit = function(_, code)
      if code ~= 0 then
        notify("SSH failed to start gdbserver: " .. table.concat(errs, " "), vim.log.levels.ERROR)
        return
      end
      if on_success then on_success() end
    end,
  })
end


function M.kill_gdbserver(cfg)
  local remote = cfg.remote
  local user_host = remote.user .. "@" .. remote.host

  local argv = ssh_argv(remote)
  if not argv then return end
  vim.list_extend(argv, {
    user_host,
    "pkill -f " .. gdbserver_pkill_pattern(remote),
  })

  local errs = {}
  vim.fn.jobstart(argv, {
    on_stderr = function(_, data)
      for _, l in ipairs(data) do
        if l ~= "" then table.insert(errs, l) end
      end
    end,
    on_exit = function(_, code)
      if code == 0 then
        notify("Remote gdbserver terminated.")
      elseif code == 1 then
        -- pkill exit 1: no matching process found (gdbserver was not running).
        notify("No running gdbserver found.")
      else
        -- SSH-level failure (e.g. unreachable, auth error) or unexpected pkill error.
        local detail = #errs > 0 and (": " .. table.concat(errs, " ")) or ""
        notify("SSH error (exit " .. code .. ")" .. detail, vim.log.levels.ERROR)
      end
    end,
  })
end

return M
