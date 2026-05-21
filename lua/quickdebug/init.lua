local M = {}

-- Namespace for vim.on_key so setup() is idempotent on reload.
local _mouse_ns = vim.api.nvim_create_namespace("quickdebug_mouse")

local function notify(msg, level)
  vim.notify("[quickdebug] " .. msg, level or vim.log.levels.INFO)
end

-- Run a shell hook command in the project root.
-- Calls on_done() on success, shows an error and stops on failure.
local function run_hook(cmd, cwd, on_done)
  if not cmd or cmd == "" then on_done(); return end
  notify("Hook: " .. cmd)
  vim.fn.jobstart(cmd, {
    cwd = cwd,
    on_exit = function(_, code)
      if code ~= 0 then
        notify("Hook failed (exit " .. code .. "): " .. cmd, vim.log.levels.ERROR)
        return
      end
      on_done()
    end,
  })
end

-- ── Public API ────────────────────────────────────────────────────────────────

--- Build the project using build_cmd from .nvim/debug.json.
function M.build()
  local cfg = require("quickdebug.config").load(M._current_cfg and M._current_cfg._root)
  if not cfg then return end
  if not cfg.build_cmd or cfg.build_cmd == "" then
    notify("No build_cmd defined in debug config.", vim.log.levels.WARN)
    return
  end
  notify("Building: " .. cfg.build_cmd)
  vim.cmd("botright split")
  vim.fn.termopen(cfg.build_cmd, { cwd = cfg._root })
end

--- Auto-detect local vs remote from config and launch the appropriate session.
--- Uses debug_remote() when a "remote" section is present, debug_local() otherwise.
function M.debug()
  local cfg = require("quickdebug.config").load(M._current_cfg and M._current_cfg._root)
  if not cfg then return end
  if cfg.remote then
    M.debug_remote()
  else
    M.debug_local()
  end
end

--- Start a local GDB debug session via nvim-dap + cppdbg.
function M.debug_local()
  local ok, dap = pcall(require, "dap")
  if not ok then notify("nvim-dap is not installed.", vim.log.levels.ERROR) return end

  local c = require("quickdebug.config")
  local cfg = c.load(M._current_cfg and M._current_cfg._root)
  if not cfg then return end

  local binary = c.resolve_binary(cfg)
  if not binary then return end

  if not vim.uv.fs_stat(binary) then
    notify("Binary not found: " .. binary .. " (did you build?)", vim.log.levels.ERROR)
    return
  end

  M._current_cfg = cfg
  run_hook(cfg.pre_debug, cfg._root, function()
    M._session_owned = true
    local ok2, err = pcall(dap.run, {
      type            = "cppdbg",
      request         = "launch",
      name            = "quickdebug: local",
      program         = binary,
      cwd             = cfg._root,
      args            = cfg.args or {},
      stopAtEntry     = true,
      MIMode          = "gdb",
      miDebuggerPath  = c.gdb_path(cfg),
      externalConsole = false,
    })
    if not ok2 then
      M._session_owned = false
      if M._close_debug_tab then M._close_debug_tab() end
      notify("DAP failed to start: " .. tostring(err), vim.log.levels.ERROR)
    end
  end)
end

--- SCP binary to remote host without starting a debug session.
function M.deploy()
  local c = require("quickdebug.config")
  local cfg = c.load(M._current_cfg and M._current_cfg._root)
  if not cfg then return end
  if not cfg.remote then
    notify("No 'remote' section in debug config.", vim.log.levels.WARN)
    return
  end
  local err = c.validate_remote(cfg)
  if err then notify(err, vim.log.levels.ERROR) return end
  require("quickdebug.remote").scp(cfg, nil)
end

--- Deploy binary, start remote gdbserver, then attach via nvim-dap.
function M.debug_remote()
  local ok, dap = pcall(require, "dap")
  if not ok then notify("nvim-dap is not installed.", vim.log.levels.ERROR) return end

  local c = require("quickdebug.config")
  local cfg = c.load(M._current_cfg and M._current_cfg._root)
  if not cfg then return end
  if not cfg.remote then
    notify("No 'remote' section in debug config.", vim.log.levels.WARN)
    return
  end

  local err = c.validate_remote(cfg)
  if err then notify(err, vim.log.levels.ERROR) return end

  local binary = c.resolve_binary(cfg)
  if not binary then return end
  local remote = cfg.remote

  local timeout_s = math.max(1, cfg.connect_timeout or 4)

  M._current_cfg = cfg
  run_hook(cfg.pre_debug, cfg._root, function()
    -- Step 1: SCP binary to remote
    require("quickdebug.remote").scp(cfg, function()
      -- Step 2: Start gdbserver on remote (background via nohup)
      require("quickdebug.remote").start_gdbserver(cfg, function()
        -- Step 3: GDB's tcp auto-retry handles waiting for gdbserver to become ready.
        M._session_owned = true
        notify("Attaching to gdbserver @ " .. remote.host .. ":" .. remote.debug_port)
        local ok2, err = pcall(dap.run, {
          type                    = "cppdbg",
          request                 = "launch",
          name                    = "quickdebug: remote",
          program                 = binary,
          cwd                     = cfg._root,
          stopAtEntry             = true,
          MIMode                  = "gdb",
          miDebuggerPath          = c.gdb_path(cfg),
          miDebuggerServerAddress = remote.host .. ":" .. remote.debug_port,
          setupCommands = {
            { text = "set tcp auto-retry on",                   ignoreFailures = false },
            { text = "set tcp connect-timeout " .. timeout_s,  ignoreFailures = false },
          },
        })
        if not ok2 then
          M._session_owned = false
          if M._close_debug_tab then M._close_debug_tab() end
          notify("DAP failed to start: " .. tostring(err), vim.log.levels.ERROR)
        end
      end)
    end)
  end)
end

-- Set to true immediately before dap.run() and cleared when the session ends.
-- Guards all DAP listeners so they ignore sessions started by other plugins.
M._session_owned = false

-- Position saved by vim.on_key at the moment <RightMouse> fires.
-- By the time the popup menu item executes, getmousepos() returns the menu
-- click position (not the original right-click), so we must snapshot early.
M._popup_pos = nil

local function is_source_win(winid)
  local buf = vim.api.nvim_win_get_buf(winid)
  return vim.bo[buf].buftype == ""
end

local function bp_apply_saved_pos()
  local pos = M._popup_pos
  if pos and pos.winid ~= 0 then
    pcall(vim.api.nvim_win_set_cursor, pos.winid, { pos.line, 0 })
  end
end

function M._bp_toggle_mouse()
  local pos = M._popup_pos
  if not pos or pos.winid == 0 or not is_source_win(pos.winid) then return end
  bp_apply_saved_pos()
  require("dap").toggle_breakpoint()
end

function M._bp_cond_mouse()
  local pos = M._popup_pos
  if not pos or pos.winid == 0 or not is_source_win(pos.winid) then return end
  bp_apply_saved_pos()
  require("dap").set_breakpoint(vim.fn.input("Condition: "))
end

--- Manually close the debug session and UI (use this as your <leader>dq binding).
--- Works whether the process is still running or has already exited.
function M.quit_debug()
  if M._close_debug_tab then
    M._close_debug_tab()
  end
  pcall(function() require("dap").terminate() end)
  vim.defer_fn(function() vim.cmd("echo ''") end, 100)
end

--- Kill the gdbserver process running on the remote host.
function M.kill_gdbserver()
  local cfg = require("quickdebug.config").load(M._current_cfg and M._current_cfg._root)
  if not cfg or not cfg.remote then return end
  require("quickdebug.remote").kill_gdbserver(cfg)
end

-- ── Setup ─────────────────────────────────────────────────────────────────────

function M.setup(opts)
  opts = opts or {}

  local ok, dap = pcall(require, "dap")
  if not ok then
    notify("nvim-dap not found. quickdebug requires nvim-dap.", vim.log.levels.ERROR)
    return
  end

  local ok2, dapui = pcall(require, "dapui")
  if not ok2 then
    notify("nvim-dap-ui not found. quickdebug requires nvim-dap-ui.", vim.log.levels.ERROR)
    return
  end

  local adapter_cmd = opts.adapter_path or vim.fn.exepath("OpenDebugAD7")
  if not adapter_cmd or adapter_cmd == "" then
    adapter_cmd = vim.fn.stdpath("data")
      .. "/mason/packages/cpptools/extension/debugAdapters/bin/OpenDebugAD7"
  end

  dap.adapters.cppdbg = {
    type    = "executable",
    command = adapter_cmd,
    id      = "cppdbg",
  }

  -- ── Breakpoint signs ─────────────────────────────────────────────────────────
  vim.fn.sign_define("DapBreakpoint",          { text = "●", texthl = "DiagnosticError" })
  vim.fn.sign_define("DapBreakpointCondition", { text = "◆", texthl = "DiagnosticWarn"  })
  vim.fn.sign_define("DapBreakpointRejected",  { text = "○", texthl = "DiagnosticHint"  })
  vim.fn.sign_define("DapLogPoint",            { text = "◎", texthl = "DiagnosticInfo"  })
  vim.fn.sign_define("DapStopped",             { text = "▶", texthl = "DiagnosticWarn", linehl = "CursorLine" })

  -- ── Right-click context menu ─────────────────────────────────────────────────
  vim.o.mousemodel = "popup_setpos"
  vim.cmd([[
    anoremenu 900.10 PopUp.-QuickdebugSep-    :
    anoremenu 900.20 PopUp.Toggle\ Breakpoint <Cmd>lua require('quickdebug')._bp_toggle_mouse()<CR>
    anoremenu 900.30 PopUp.Conditional\ BP    <Cmd>lua require('quickdebug')._bp_cond_mouse()<CR>
  ]])

  -- Capture right-click position before the popup menu opens; by the time
  -- the menu item fires, getmousepos() returns the menu-click position instead.
  -- Clear any previous registration so repeated setup() calls don't accumulate callbacks.
  vim.on_key(nil, _mouse_ns)
  vim.on_key(function(key)
    if key == vim.keycode("<RightMouse>") then
      M._popup_pos = vim.fn.getmousepos()
    end
  end, _mouse_ns)

  -- ── dapui ────────────────────────────────────────────────────────────────────
  dapui.setup(vim.tbl_deep_extend("force", {
    render = {
      max_type_length = 40,
      max_value_lines = 1,
    },
  }, opts.dapui or {}))

  local _tab_closed = false

  local dapui_panel_names = {
    "dapui_scopes", "dapui_watches",
    "dapui_breakpoints", "dapui_stacks", "dapui_console", "dap-repl",
  }

  local dapui_titles = {
    dapui_scopes      = "Locals",
    dapui_watches     = "Expressions",
    dapui_breakpoints = "Breakpoints",
    dapui_stacks      = "Call Stack",
    dapui_console     = "Console",
    ["dap-repl"]      = "REPL",
  }

  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = vim.api.nvim_create_augroup("quickdebug_dapui_wrap", { clear = true }),
    pattern = dapui_panel_names,
    callback = function()
      vim.wo.wrap      = true
      vim.wo.linebreak = true
    end,
  })

  local function apply_dapui_winbars()
    vim.defer_fn(function()
      for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        local buf = vim.api.nvim_win_get_buf(win)
        local ft  = vim.bo[buf].filetype
        local title = dapui_titles[ft]
        if title then
          vim.wo[win].winbar = " " .. title
        end
      end
    end, 200)
  end

  local _debug_tabpage = nil

  local function open_debug_tab()
    _tab_closed = false
    vim.cmd("tabnew")
    _debug_tabpage = vim.api.nvim_get_current_tabpage()
    dapui.open()
    apply_dapui_winbars()
  end

  local function close_debug_tab()
    if _tab_closed then return end
    _tab_closed = true
    dapui.close()
    vim.schedule(function()
      if _debug_tabpage and vim.api.nvim_tabpage_is_valid(_debug_tabpage) then
        pcall(vim.cmd, "tabclose " .. vim.api.nvim_tabpage_get_number(_debug_tabpage))
      end
      _debug_tabpage = nil
    end)
  end

  dap.listeners.before.attach.quickdebug = function()
    if not M._session_owned then return end
    open_debug_tab()
  end
  dap.listeners.before.launch.quickdebug = function()
    if not M._session_owned then return end
    open_debug_tab()
  end

  dap.listeners.before.event_exited.quickdebug = function()
    if not M._session_owned then return end
    M._session_owned = false
    notify("Process finished. Press <leader>dq to close the debug session.")
    local cfg = M._current_cfg
    if cfg then
      run_hook(cfg.post_debug, cfg._root, function() end)
    end
  end

  dap.listeners.before.event_terminated.quickdebug = function()
    if not M._session_owned then return end
    M._session_owned = false
    local cfg = M._current_cfg
    if cfg then
      run_hook(cfg.post_debug, cfg._root, function() end)
    end
    close_debug_tab()
  end

  M._close_debug_tab = close_debug_tab

  local ok3, vtext = pcall(require, "nvim-dap-virtual-text")
  if ok3 then
    vtext.setup(opts.virtual_text or { highlight_changed_variables = true })
  end
end

return M
