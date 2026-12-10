vim.keymap.set("n", "<leader>mp", "<cmd>Mddog toggle<cr>", { buffer = true, desc = "Toggle mddog preview" })
vim.b.undo_ftplugin = (vim.b.undo_ftplugin or "") .. "\nsilent! nunmap <buffer> <leader>mp"
