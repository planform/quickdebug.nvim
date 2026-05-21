# quickdebug.nvim

One-key GDB/gdbserver debugging for Neovim. Reads project config from `.nvim/debug.json`, supports local GDB sessions and remote gdbserver (with SCP auto-deploy), and provides a full debug UI via nvim-dap-ui.

## Features

- **Local GDB** — launch a debug session for the local binary
- **Remote gdbserver** — auto SCP deploy → SSH start gdbserver → DAP attach, all in one keypress
- **Deploy only** — push binary to remote without starting a session
- **SSH password auth** — supports `sshpass` for environments without key-based auth
- **Full debug UI** — variables, scopes, threads, watches, breakpoints via nvim-dap-ui
- **Inline values** — variable values shown in source code via nvim-dap-virtual-text
- **JSON config** — per-project `.nvim/debug.json`, no executable Lua in your project

## Requirements

- **Neovim >= 0.10**
- [nvim-dap](https://github.com/mfussenegger/nvim-dap)
- [nvim-dap-ui](https://github.com/rcarriga/nvim-dap-ui) + [nvim-nio](https://github.com/nvim-neotest/nvim-nio)
- `cppdbg` adapter — install via `:MasonInstall cpptools`
- `gdb` on your local machine
- `sshpass` on your local machine (only if using password auth): `sudo apt install sshpass`

Optional:
- [nvim-dap-virtual-text](https://github.com/theHamsta/nvim-dap-virtual-text)
- [mason-nvim-dap.nvim](https://github.com/jay-babu/mason-nvim-dap.nvim) — auto-install cppdbg

## Installation

```lua
-- lazy.nvim
{
  "planform/quickdebug.nvim",
  dependencies = {
    { "mfussenegger/nvim-dap" },
    { "rcarriga/nvim-dap-ui", dependencies = { "nvim-neotest/nvim-nio" } },
    { "theHamsta/nvim-dap-virtual-text" },
    { "jay-babu/mason-nvim-dap.nvim", dependencies = { "williamboman/mason.nvim" } },
  },
  config = function()
    require("mason-nvim-dap").setup({ ensure_installed = { "cppdbg" } })
    require("quickdebug").setup()
  end,
},
```

## Project Config

Create `.nvim/debug.json` in your project root:

```json
{
  "build_cmd": "cmake --build build --parallel 4",
  "binary": "build/my_program",
  "args": [],
  "gdb_path": "",
  "pre_debug": "",
  "post_debug": "",
  "connect_timeout": 4,
  "remote": {
    "host": "192.168.1.100",
    "user": "root",
    "password": "",
    "ssh_port": 22,
    "debug_port": 2345,
    "remote_path": "/tmp/my_program",
    "gdbserver": "gdbserver"
  }
}
```

`pre_debug` and `post_debug` are optional shell commands run in the project root before the
debug session starts and after it ends (either naturally or when terminated).

`connect_timeout` (seconds, default: 4) controls how long GDB retries connecting to gdbserver
before giving up. GDB retries at 1-second intervals. Increase this on slow networks or targets
with long startup times.

> **Security**: If `password` is set, add `.nvim/debug.json` to `.gitignore`.

Leave `password` empty or omit the field for key-based SSH authentication.

## Keymaps

quickdebug does not define any keymaps. Add them in your Neovim config:

```lua
local map = vim.keymap.set

-- DAP execution control
map("n", "<F5>",  function() require("dap").continue() end,   { desc = "dap: continue" })
map("n", "<F10>", function() require("dap").step_over() end,  { desc = "dap: step over" })
map("n", "<F11>", function() require("dap").step_into() end,  { desc = "dap: step into" })
map("n", "<F12>", function() require("dap").step_out() end,   { desc = "dap: step out" })

-- quickdebug operations
map("n", "<leader>db", function() require("quickdebug").build() end,          { desc = "debug: build" })
map("n", "<leader>dl", function() require("quickdebug").debug() end,          { desc = "debug: launch (auto local/remote)" })
map("n", "<leader>dr", function() require("quickdebug").debug_remote() end,   { desc = "debug: force remote gdbserver" })
map("n", "<leader>dd", function() require("quickdebug").deploy() end,         { desc = "debug: deploy only" })
map("n", "<leader>dk", function() require("quickdebug").kill_gdbserver() end, { desc = "debug: kill remote gdbserver" })

-- breakpoints
map("n", "<leader>dB", function()
  if vim.bo.buftype == "" then require("dap").toggle_breakpoint() end
end, { desc = "debug: toggle breakpoint" })
map("n", "<leader>dC", function()
  if vim.bo.buftype == "" then
    require("dap").set_breakpoint(vim.fn.input("Condition: "))
  end
end, { desc = "debug: conditional breakpoint" })

-- UI
map("n", "<leader>du", function() require("dapui").toggle() end,              { desc = "debug: toggle UI" })
map({ "n", "v" }, "<leader>de", function() require("dapui").eval() end,       { desc = "debug: evaluate expression" })
map("n", "<leader>dq", function() require("quickdebug").quit_debug() end,     { desc = "debug: quit session" })
```

## Commands

| Command | Description |
|---------|-------------|
| `:QuickdebugBuild` | Build project (split terminal in project root) |
| `:QuickdebugDebug` | Launch session — auto-detects local vs remote from config |
| `:QuickdebugLocal` | Force local GDB session |
| `:QuickdebugRemote` | Force remote: deploy + gdbserver + attach |
| `:QuickdebugDeploy` | SCP binary to remote only |
| `:QuickdebugKill` | Kill remote gdbserver |

## setup() Options

```lua
require("quickdebug").setup({
  adapter_path = "",   -- override path to OpenDebugAD7 (auto-detected if empty)
  dapui        = {},   -- forwarded to dapui.setup()
  virtual_text = { highlight_changed_variables = true },
})
```

> **Note**: `setup()` sets `vim.o.mousemodel = "popup_setpos"` globally to enable the
> right-click breakpoint menu. This overrides any prior `mousemodel` setting.

## Lua API

| Function | Description |
|----------|-------------|
| `require("quickdebug").build()` | Run `build_cmd` in a split terminal at the project root |
| `require("quickdebug").debug()` | Launch session — auto-detects local vs remote |
| `require("quickdebug").debug_local()` | Force local GDB session |
| `require("quickdebug").debug_remote()` | Force remote gdbserver session |
| `require("quickdebug").deploy()` | SCP binary to remote (no session) |
| `require("quickdebug").kill_gdbserver()` | Kill remote gdbserver |
| `require("quickdebug").quit_debug()` | Close debug tab and terminate session cleanly |

Use `quit_debug()` (not `dap.terminate()`) as your quit binding — it closes the dapui tab
and runs the `post_debug` hook.

## License

MIT
