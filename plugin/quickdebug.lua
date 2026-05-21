if vim.g.loaded_quickdebug then
  return
end
vim.g.loaded_quickdebug = true

vim.api.nvim_create_user_command("QuickdebugBuild", function()
  require("quickdebug").build()
end, { desc = "Build project using .nvim/debug.json" })

vim.api.nvim_create_user_command("QuickdebugDebug", function()
  require("quickdebug").debug()
end, { desc = "Auto-detect local/remote and start debug session" })

vim.api.nvim_create_user_command("QuickdebugLocal", function()
  require("quickdebug").debug_local()
end, { desc = "Force local GDB debug session" })

vim.api.nvim_create_user_command("QuickdebugRemote", function()
  require("quickdebug").debug_remote()
end, { desc = "Force remote gdbserver debug session" })

vim.api.nvim_create_user_command("QuickdebugDeploy", function()
  require("quickdebug").deploy()
end, { desc = "SCP binary to remote host (no debug session)" })

vim.api.nvim_create_user_command("QuickdebugKill", function()
  require("quickdebug").kill_gdbserver()
end, { desc = "Kill remote gdbserver process" })
