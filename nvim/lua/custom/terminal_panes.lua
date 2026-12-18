local M = {}

local apps = {
  igit = { name = "IGit", maximize = "\27[102;13u" }, -- Cmd+Ctrl+F
  lazydb = { name = "LazyDB", maximize = "\27[24;7~" }, -- Ctrl+Alt+F12 in settings.toml
}

local function terminal_app(buf)
  if vim.bo[buf].buftype == "terminal" then
    return apps[vim.bo[buf].filetype]
  end
end

-- Kitty asks the focused Neovim before toggling its layout. Both TUIs
-- synchronize Kitty themselves, so consume the shortcut even if sending fails.
function M.toggle_maximize()
  local buf = vim.api.nvim_get_current_buf()
  local app = terminal_app(buf)
  if not app then return false end

  local channel = vim.bo[buf].channel
  if channel <= 0 or vim.fn.jobwait({ channel }, 0)[1] ~= -1 then
    vim.notify(app.name .. " terminal has exited. Reopen " .. app.name .. ".", vim.log.levels.WARN)
    return true
  end

  local sent, err = pcall(vim.api.nvim_chan_send, channel, app.maximize)
  if not sent then
    vim.notify("Cannot send the " .. app.name .. " pane shortcut: " .. tostring(err), vim.log.levels.ERROR)
  end
  return true
end

function M.attach(buf)
  local app = terminal_app(buf)
  if not app then return end

  require("custom.panel_switch").attach_terminal(buf, vim.bo[buf].filetype)
  vim.keymap.set("t", "<D-C-f>", M.toggle_maximize,
    { buffer = buf, desc = "Toggle " .. app.name .. " pane maximize" })
  local channel = vim.bo[buf].channel
  for _, key in ipairs({ "h", "j", "k", "l" }) do
    for _, shift in ipairs({ false, true }) do
      local lhs = ("<D-C-%s%s>"):format(shift and "S-" or "", key)
      -- CSI u encodes modifiers as 1 + Super (8) + Ctrl (4) + optional Shift (1).
      local bytes = ("\27[%d;%du"):format(key:byte(), shift and 14 or 13)
      vim.keymap.set("t", lhs, function()
        if channel > 0 then pcall(vim.api.nvim_chan_send, channel, bytes) end
      end, { buffer = buf, desc = "Send pane key to " .. app.name })
    end
  end
end

return M
