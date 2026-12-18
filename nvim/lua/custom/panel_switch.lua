local M = {}

local shortcuts = {
  files = "<D-S-O>",
  grep = "<D-S-F>",
  yazi = "<D-e>",
  lazydb = "<D-d>",
  igit = "<D-g>",
}

local labels = {
  files = "Files",
  grep = "Find in Files",
  yazi = "Yazi",
  lazydb = "LazyDB",
  igit = "IGit",
}

local function is_yazi_context(context)
  return type(context) == "table"
    and context.origin == "yazi"
    and type(context.yazi_buffer) == "number"
end

local function confirm_handler(context)
  if is_yazi_context(context) then
    return function(picker, item, action)
      require("custom.yazi_search").confirm_result(context.yazi_buffer, picker, item, action)
    end
  end
end

local function focus_yazi(context)
  if not is_yazi_context(context) or not vim.api.nvim_buf_is_valid(context.yazi_buffer) then
    return false
  end
  for _, win in ipairs(vim.fn.win_findbuf(context.yazi_buffer)) do
    if vim.api.nvim_win_is_valid(win) and not vim.api.nvim_win_get_config(win).hide then
      if vim.api.nvim_get_current_win() ~= win then
        pcall(vim.api.nvim_set_current_win, win)
      end
      return true
    end
  end
  return false
end

local function context_picker_options(context)
  if not is_yazi_context(context) then
    return {}
  end
  return {
    win = {
      input = {
        keys = {
          ["<Esc>"] = { "cancel", mode = { "n", "i" } },
        },
      },
    },
    actions = {
      cancel = function(picker)
        picker:norm(function()
          if picker.closed then
            return
          end
          picker:close()
          vim.schedule(function()
            focus_yazi(context)
          end)
        end)
      end,
    },
  }
end

local function hide_terminal(app, buffer)
  if app == "yazi" then
    return require("custom.yazi_search").hide(buffer)
  elseif app == "lazydb" then
    return require("lazydb").hide()
  elseif app == "igit" then
    return require("igit").close()
  end
  return false
end

local function current_terminal()
  local buffer = vim.api.nvim_get_current_buf()
  if vim.bo[buffer].buftype ~= "terminal" then
    return nil
  end
  local filetype = vim.bo[buffer].filetype
  if shortcuts[filetype] and filetype ~= "files" and filetype ~= "grep" then
    return filetype, buffer
  end
end

local function active_picker()
  local pickers = require("snacks").picker.get()
  for _, picker in ipairs(pickers) do
    if not picker.closed and (picker.opts.source == "files" or picker.opts.source == "grep") then
      return picker
    end
  end
end

---Open a panel without switching away from the current window.
---@param target "files"|"grep"|"yazi"|"lazydb"|"igit"
---@param options? { query?: string, cwd?: string, context?: table, win?: table, actions?: table, confirm?: fun(picker: snacks.Picker, item?: snacks.picker.Item, action?: table) }
function M.open(target, options)
  options = options or {}
  local context_options = context_picker_options(options.context)
  local win = options.win or context_options.win
  local actions = options.actions or context_options.actions
  if target == "files" then
    return require("custom.file_picker").open({
      query = options.query,
      cwd = options.cwd,
      context = options.context,
      win = win,
      actions = actions,
      confirm = options.confirm,
    })
  elseif target == "grep" then
    local opts = {
      cwd = options.cwd,
      win = win,
      actions = actions,
      _panel_switch_context = options.context,
    }
    if type(options.query) == "string" then
      opts.search = options.query
    end
    if options.context and options.context.scope then
      opts.dirs = { options.context.scope }
    end
    opts.confirm = options.confirm
    return require("custom.project_search").open(opts)
  elseif target == "yazi" then
    return require("custom.yazi_search").toggle()
  elseif target == "lazydb" then
    return require("lazydb").open()
  elseif target == "igit" then
    return require("igit").open()
  end
end

local function switch_picker(picker, target)
  local source = picker.opts.source
  if source ~= "files" and source ~= "grep" then
    return
  end
  if target == source then
    if vim.api.nvim_get_current_win() ~= picker.input.win.win then
      picker:focus("input")
    end
    return
  end

  local query = picker.input:get()
  local cwd = picker:cwd()
  local context = picker.opts._panel_switch_context
  if target == "yazi" and is_yazi_context(context) then
    picker:action("cancel")
    return
  end

  picker:norm(function()
    if picker.closed then
      return
    end
    picker:close()
    vim.schedule(function()
      if is_yazi_context(context) and (target == "lazydb" or target == "igit") then
        require("custom.yazi_search").hide(context.yazi_buffer)
      end
      M.open(target, {
        query = query,
        cwd = cwd,
        context = context,
        confirm = confirm_handler(context),
      })
    end)
  end)
end

local function switch_terminal(app, buffer, target)
  if app == target then
    if app == "yazi" then
      require("custom.yazi_search").toggle()
      return
    end
    pcall(vim.cmd.stopinsert)
    hide_terminal(app, buffer)
    return
  end

  if target ~= "yazi" and target ~= "lazydb" and target ~= "igit" then
    pcall(vim.cmd.stopinsert)
  end
  if app == "yazi" and target == "files" then
    local context = { origin = "yazi", yazi_buffer = buffer }
    return M.open("files", {
      context = context,
      confirm = confirm_handler(context),
    })
  end
  hide_terminal(app, buffer)
  M.open(target)
end

---Switch from the current panel to another panel.
---@param target "files"|"grep"|"yazi"|"lazydb"|"igit"
---@param options? { picker?: snacks.Picker, app?: string, buffer?: integer }
function M.switch(target, options)
  options = options or {}
  if not shortcuts[target] then
    return
  end

  local picker = options.picker
  if not picker and not options.app then
    picker = active_picker()
  end
  if picker then
    return switch_picker(picker, target)
  end

  local app, buffer = options.app, options.buffer
  if not app then
    app, buffer = current_terminal()
  end
  if app then
    return switch_terminal(app, buffer, target)
  end

  return M.open(target)
end

---Add panel shortcuts to a Snacks search source.
---@param config table
---@param source "files"|"grep"
---@return table
function M.configure_picker(config, source)
  assert(source == "files" or source == "grep", "panel shortcuts are only configured for search pickers")
  config = vim.deepcopy(config or {})
  config.actions = config.actions or {}
  config.win = config.win or {}

  for _, section in ipairs({ "input", "list", "preview" }) do
    config.win[section] = config.win[section] or {}
    local keys = vim.deepcopy(config.win[section].keys or {})
    for target, lhs in pairs(shortcuts) do
      local action = "panel_switch_" .. target
      config.actions[action] = config.actions[action] or function(picker)
        M.switch(target, { picker = picker })
      end
      keys[lhs] = {
        action,
        mode = section == "input" and { "i", "n" } or "n",
      }
    end
    config.win[section].keys = keys
  end

  return config
end

---Register buffer-local shortcuts for LazyDB and IGit terminals.
---@param buffer integer
---@param app "lazydb"|"igit"
function M.attach_terminal(buffer, app)
  assert(app == "lazydb" or app == "igit", "expected a LazyDB or IGit terminal")
  for target, lhs in pairs(shortcuts) do
    local desc
    if target == app then
      desc = "Hide " .. labels[app]
    else
      desc = "Switch to " .. labels[target]
    end
    for _, mode in ipairs({ "n", "t" }) do
      vim.keymap.set(mode, lhs, function()
        M.switch(target, { app = app, buffer = buffer })
      end, {
        buffer = buffer,
        nowait = true,
        desc = desc,
      })
    end
  end
end

---Register buffer-local shortcuts for Yazi. Search keeps its scoped DDS binding.
---@param buffer integer
function M.attach_yazi(buffer)
  for target, lhs in pairs(shortcuts) do
    if target ~= "grep" then
      if target == "yazi" then
        vim.keymap.set("t", lhs, "<C-e>", {
          buffer = buffer,
          nowait = true,
          desc = "Close Yazi",
        })
        vim.keymap.set("n", lhs, function()
          M.switch("yazi", { app = "yazi", buffer = buffer })
        end, {
          buffer = buffer,
          nowait = true,
          desc = "Close Yazi",
        })
      else
        for _, mode in ipairs({ "n", "t" }) do
          vim.keymap.set(mode, lhs, function()
            M.switch(target, { app = "yazi", buffer = buffer })
          end, {
            buffer = buffer,
            nowait = true,
            desc = "Switch to " .. labels[target],
          })
        end
      end
    end
  end
end

M.keys = vim.deepcopy(shortcuts)

return M
