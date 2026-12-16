if vim.bo.buftype ~= "terminal" then return end

local buf = vim.api.nvim_get_current_buf()
-- Keep the resumable terminal out of the editor's buffer list.
vim.bo[buf].buflisted = false

require("custom.terminal_panes").attach(buf)
