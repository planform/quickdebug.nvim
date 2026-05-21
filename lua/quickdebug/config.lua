local M = {}

-- Walk upward from `start` looking for a directory that contains .nvim/debug.json.
local function search_upward(start)
  local dir = start
  while true do
    if vim.uv.fs_stat(dir .. "/.nvim/debug.json") then
      return dir, dir .. "/.nvim"
    end
    local parent = vim.fs.dirname(dir)
    if parent == dir then return nil, nil end
    dir = parent
  end
end

-- Try each candidate in order; return the first that contains .nvim/debug.json.
-- Candidates: current buffer directory → hint → cwd.
-- Duplicates and empty strings are skipped so no path is searched twice.
function M.find_project_dir(hint)
  local seen = {}
  local candidates = {
    vim.fn.expand("%:p:h"),
    hint or "",
    vim.fn.getcwd(),
  }
  for _, candidate in ipairs(candidates) do
    if candidate ~= "" and not seen[candidate] then
      seen[candidate] = true
      local root, nvim_dir = search_upward(candidate)
      if root then return root, nvim_dir end
    end
  end
  return nil, nil
end

function M.load(hint)
  local project_root, nvim_dir = M.find_project_dir(hint)
  if not project_root then
    vim.notify(
      "[quickdebug] .nvim/debug.json not found (searched from buffer, hint, and cwd)",
      vim.log.levels.WARN
    )
    return nil
  end

  local cfg_path = nvim_dir .. "/debug.json"

  local ok, lines = pcall(vim.fn.readfile, cfg_path)
  if not ok then
    vim.notify("[quickdebug] Failed to read: " .. cfg_path, vim.log.levels.ERROR)
    return nil
  end

  local ok2, cfg = pcall(vim.fn.json_decode, table.concat(lines, "\n"))
  if not ok2 then
    vim.notify("[quickdebug] JSON parse error: " .. tostring(cfg), vim.log.levels.ERROR)
    return nil
  end

  cfg._root = project_root
  return cfg
end

function M.resolve_binary(cfg)
  local bin = cfg.binary
  if not bin or bin == "" then
    vim.notify("[quickdebug] Config missing 'binary' field", vim.log.levels.ERROR)
    return nil
  end
  return (bin:sub(1, 1) == "/") and bin or (cfg._root .. "/" .. bin)
end

function M.validate_remote(cfg)
  local r = cfg.remote
  for _, key in ipairs({ "host", "user", "remote_path" }) do
    if not r[key] or r[key] == "" then
      return "remote." .. key .. " is missing or empty"
    end
  end
  if type(r.debug_port) ~= "number" or r.debug_port <= 0 then
    return "remote.debug_port must be a positive number"
  end
  return nil
end

function M.gdb_path(cfg)
  if cfg.gdb_path and cfg.gdb_path ~= "" then return cfg.gdb_path end
  local p = vim.fn.exepath("gdb")
  return (p ~= "") and p or "/usr/bin/gdb"
end

return M
