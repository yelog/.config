local root = vim.fs.dirname(vim.fs.dirname(vim.fs.normalize(debug.getinfo(1, "S").source:sub(2))))
vim.opt.rtp:prepend(root)

local calls
local active_pickers
local yazi_state
local lazydb_state
local igit_state

local function reset_calls()
  calls = { files = {}, grep = {} }
  yazi_state = { hidden = {}, toggled = 0, confirmed = {} }
  lazydb_state = { opened = 0, hidden = 0 }
  igit_state = { opened = 0, closed = 0 }
  active_pickers = {}
end

reset_calls()

package.loaded["snacks"] = {
  picker = {
    get = function()
      return active_pickers
    end,
  },
}

package.loaded["custom.yazi_search"] = {
  hide = function(buffer)
    yazi_state.hidden[#yazi_state.hidden + 1] = buffer
    return true
  end,
  toggle = function()
    yazi_state.toggled = yazi_state.toggled + 1
  end,
  confirm_result = function(buffer, picker, item, action)
    yazi_state.confirmed[#yazi_state.confirmed + 1] = {
      buffer = buffer,
      picker = picker,
      item = item,
      action = action,
    }
  end,
}

package.loaded["custom.file_picker"] = {
  open = function(options)
    calls.files[#calls.files + 1] = options
    return "files-picker"
  end,
}

package.loaded["custom.project_search"] = {
  open = function(options)
    calls.grep[#calls.grep + 1] = options
    return "grep-picker"
  end,
}

package.loaded["lazydb"] = {
  open = function()
    lazydb_state.opened = lazydb_state.opened + 1
    return "lazydb"
  end,
  hide = function()
    lazydb_state.hidden = lazydb_state.hidden + 1
    return true
  end,
}

package.loaded["igit"] = {
  open = function()
    igit_state.opened = igit_state.opened + 1
    return "igit"
  end,
  close = function()
    igit_state.closed = igit_state.closed + 1
    return true
  end,
}

local panel_switch = require("custom.panel_switch")

local function new_picker(source, spec)
  spec = spec or {}
  return {
    opts = spec.opts or { source = source, _panel_switch_context = spec.context },
    closed = false,
    focused = {},
    actions = {},
    input = {
      win = { win = spec.input_win or 100 },
      get = function()
        return spec.text or ""
      end,
    },
    close = function(self)
      self.closed = true
      self.close_count = (self.close_count or 0) + 1
    end,
    focus = function(self, name)
      self.focused[#self.focused + 1] = name
    end,
    norm = function(self, callback)
      callback()
    end,
    action = function(self, name)
      self.actions[#self.actions + 1] = name
      local action = self.opts.actions and self.opts.actions[name]
      if action then
        action(self)
      end
    end,
    cwd = function()
      return spec.cwd or "/project"
    end,
  }
end

local function wait_for(predicate, message)
  assert(vim.wait(1000, predicate, 5), message)
end

local function find_map(buffer, mode, lhs)
  for _, entry in ipairs(vim.api.nvim_buf_get_keymap(buffer, mode)) do
    if vim.keycode(entry.lhs) == vim.keycode(lhs) then
      return entry
    end
  end
end

local function assert_panel_maps(configured, target, lhs)
  local action = "panel_switch_" .. target
  assert(type(configured.actions[action]) == "function", "missing action for " .. target)
  local input = configured.win.input.keys[lhs]
  assert(input and input[1] == action, "missing input mapping for " .. lhs)
  assert(vim.deep_equal(input.mode, { "i", "n" }), "input mapping should work in insert and normal mode")
  for _, section in ipairs({ "list", "preview" }) do
    local mapping = configured.win[section].keys[lhs]
    assert(mapping and mapping[1] == action, "missing " .. section .. " mapping for " .. lhs)
    assert(mapping.mode == "n", section .. " mapping should be normal mode only")
  end
end

-- Picker source configuration keeps existing keys and does not mutate the source.
local custom_action = function() end
local source = {
  actions = { custom = custom_action },
  win = {
    input = { keys = { ["<A-x>"] = { "custom", mode = { "i", "n" } } } },
    list = { keys = { ["<C-x>"] = "custom" } },
  },
  layout = { width = 0.8 },
}
local configured = panel_switch.configure_picker(source, "files")
assert(configured ~= source, "configure_picker should return an isolated copy")
assert(source.win.input.keys["<D-S-O>"] == nil, "configure_picker must not mutate its input")
assert(source.actions.panel_switch_files == nil, "configure_picker must not mutate input actions")
assert(configured.actions.custom == custom_action, "existing actions should be preserved")
assert(configured.win.input.keys["<A-x>"][1] == "custom", "existing input keys should be preserved")
assert(configured.win.list.keys["<C-x>"] == "custom", "existing list keys should be preserved")
for target, lhs in pairs(panel_switch.keys) do
  assert_panel_maps(configured, target, lhs)
end

reset_calls()
local configured_picker = new_picker("files", { text = "configured" })
configured.actions.panel_switch_grep(configured_picker)
assert(configured_picker.closed, "configured picker action should close the source picker")
wait_for(function()
  return #calls.grep == 1
end, "configured picker action should open grep")
assert(calls.grep[1].search == "configured")

-- Files <-> Find in Files uses the live input text, cwd, and Yazi context.
reset_calls()
local yazi_context = { origin = "yazi", yazi_buffer = 77, scope = "/project/src" }
local files_picker = new_picker("files", {
  text = "  mail_job  中文 ",
  cwd = "/project",
  context = yazi_context,
})
files_picker.input.filter = { pattern = "stale", search = "stale" }
panel_switch.switch("grep", { picker = files_picker })
assert(files_picker.closed)
wait_for(function()
  return #calls.grep == 1
end, "files picker should open grep")
local grep_options = calls.grep[1]
assert(grep_options.search == "  mail_job  中文 ", "switching should preserve exact input text")
assert(grep_options.cwd == "/project", "switching should preserve the picker cwd")
assert(grep_options._panel_switch_context == yazi_context, "switching should preserve Yazi context")
assert(vim.deep_equal(grep_options.dirs, { "/project/src" }), "Yazi scope should reach grep")
assert(grep_options.win.input.keys["<Esc>"][1] == "cancel", "Yazi searches should return to Yazi on Esc")
assert(type(grep_options.actions.cancel) == "function", "Yazi searches need the custom cancel action")
assert(type(grep_options.confirm) == "function", "Yazi searches need the Yazi confirm handler")

local confirmed_item = { file = "/project/src/a.txt" }
grep_options.confirm(grep_options, confirmed_item, { name = "confirm" })
assert(#yazi_state.confirmed == 1 and yazi_state.confirmed[1].buffer == 77)
assert(yazi_state.confirmed[1].item == confirmed_item)

reset_calls()
local grep_picker = new_picker("grep", {
  text = "alpha  ",
  cwd = "/project",
  context = yazi_context,
  opts = { source = "grep", _panel_switch_context = yazi_context },
})
panel_switch.switch("files", { picker = grep_picker })
assert(grep_picker.closed)
wait_for(function()
  return #calls.files == 1
end, "grep picker should open files")
local files_options = calls.files[1]
assert(files_options.query == "alpha  ", "switching should preserve exact query text")
assert(files_options.cwd == "/project", "switching should preserve the grep cwd")
assert(files_options.context == yazi_context, "switching should preserve Yazi context")
assert(files_options.win.input.keys["<Esc>"][1] == "cancel")
assert(type(files_options.actions.cancel) == "function")

-- Project searches without a Yazi context should not inherit Yazi options.
reset_calls()
local plain_picker = new_picker("files", { text = "needle", cwd = "/other" })
panel_switch.switch("grep", { picker = plain_picker })
wait_for(function()
  return #calls.grep == 1
end, "plain files picker should open grep")
assert(calls.grep[1].search == "needle")
assert(calls.grep[1].cwd == "/other")
assert(calls.grep[1].dirs == nil and calls.grep[1]._panel_switch_context == nil)
assert(calls.grep[1].confirm == nil and calls.grep[1].win == nil and calls.grep[1].actions == nil)

-- Repeating the current panel shortcut focuses the search input instead of reopening.
reset_calls()
local current_win = vim.api.nvim_get_current_win()
local same_picker = new_picker("files", { input_win = current_win })
panel_switch.switch("files", { picker = same_picker })
assert(not same_picker.closed and #same_picker.focused == 0, "focused input should be left alone")
assert(#calls.files == 0)
same_picker.input.win.win = current_win + 1000
panel_switch.switch("files", { picker = same_picker })
assert(not same_picker.closed and vim.deep_equal(same_picker.focused, { "input" }),
  "a non-input picker window should focus the input")
assert(#calls.files == 0)

-- Active pickers are discovered when no picker is supplied.
reset_calls()
local active_files = new_picker("files", { text = "from-active" })
active_pickers = { active_files }
panel_switch.switch("grep")
assert(active_files.closed)
wait_for(function()
  return #calls.grep == 1
end, "active picker should be discovered")
assert(calls.grep[1].search == "from-active")

-- Opening without a current panel reads live query/cwd/context transparently.
active_pickers = {}
reset_calls()
panel_switch.open("files", { query = "query", cwd = "/custom", context = yazi_context })
assert(#calls.files == 1)
assert(calls.files[1].query == "query" and calls.files[1].cwd == "/custom")
assert(calls.files[1].context == yazi_context)
assert(calls.files[1].win.input.keys["<Esc>"][1] == "cancel")
panel_switch.open("grep", {
  query = "",
  cwd = "/custom",
  context = { origin = "yazi", yazi_buffer = 88, scope = "/custom/src" },
})
assert(#calls.grep == 1)
assert(calls.grep[1].search == "" and calls.grep[1].cwd == "/custom")
assert(vim.deep_equal(calls.grep[1].dirs, { "/custom/src" }))
panel_switch.open("yazi")
panel_switch.open("lazydb")
panel_switch.open("igit")
assert(yazi_state.toggled == 1 and lazydb_state.opened == 1 and igit_state.opened == 1)

-- Yazi context cancel returns to the same Yazi window.
reset_calls()
local editor_window = vim.api.nvim_get_current_win()
local yazi_buffer = vim.api.nvim_create_buf(false, true)
local yazi_window = vim.api.nvim_open_win(yazi_buffer, false, {
  relative = "editor",
  row = 0,
  col = 0,
  width = 20,
  height = 5,
})
panel_switch.switch("files", { app = "yazi", buffer = yazi_buffer })
assert(#calls.files == 1, "Yazi should open file search")
assert(#yazi_state.hidden == 0, "file search opened from Yazi should stay above Yazi")
local yazi_files_options = calls.files[1]
assert(yazi_files_options.context.origin == "yazi")
assert(yazi_files_options.context.yazi_buffer == yazi_buffer)
assert(type(yazi_files_options.confirm) == "function")

local yazi_picker = new_picker("files", {
  input_win = vim.api.nvim_get_current_win(),
  context = yazi_files_options.context,
  opts = {
    source = "files",
    _panel_switch_context = yazi_files_options.context,
    actions = yazi_files_options.actions,
  },
})
vim.api.nvim_set_current_win(editor_window)
panel_switch.switch("yazi", { picker = yazi_picker })
assert(vim.deep_equal(yazi_picker.actions, { "cancel" }), "Cmd+E from Yazi search should cancel it")
assert(yazi_picker.closed)
wait_for(function()
  return vim.api.nvim_get_current_win() == yazi_window
end, "Yazi cancel should return to the same Yazi window")

local cancel_picker = new_picker("grep", { context = yazi_files_options.context })
cancel_picker.opts.actions = yazi_files_options.actions
vim.api.nvim_set_current_win(editor_window)
yazi_files_options.actions.cancel(cancel_picker)
assert(cancel_picker.closed)
wait_for(function()
  return vim.api.nvim_get_current_win() == yazi_window
end, "cancel action should focus Yazi")
vim.api.nvim_win_close(yazi_window, true)
vim.api.nvim_buf_delete(yazi_buffer, { force = true })

-- Switching from a Yazi-scoped picker to a terminal panel hides Yazi first.
reset_calls()
local scoped_context = { origin = "yazi", yazi_buffer = 99, scope = "/project/src" }
local scoped_picker = new_picker("grep", { text = "alpha", context = scoped_context })
panel_switch.switch("lazydb", { picker = scoped_picker })
assert(scoped_picker.closed)
wait_for(function()
  return lazydb_state.opened == 1
end, "scoped search should open LazyDB")
assert(vim.deep_equal(yazi_state.hidden, { 99 }), "LazyDB should hide the originating Yazi")

reset_calls()
local scoped_picker_igit = new_picker("files", { text = "beta", context = scoped_context })
panel_switch.switch("igit", { picker = scoped_picker_igit })
wait_for(function()
  return igit_state.opened == 1
end, "scoped search should open IGit")
assert(vim.deep_equal(yazi_state.hidden, { 99 }), "IGit should hide the originating Yazi")

-- Terminal panel switching hides the current panel and preserves its session.
reset_calls()
panel_switch.switch("lazydb", { app = "yazi", buffer = 42 })
assert(vim.deep_equal(yazi_state.hidden, { 42 }) and lazydb_state.opened == 1)
reset_calls()
panel_switch.switch("igit", { app = "yazi", buffer = 42 })
assert(vim.deep_equal(yazi_state.hidden, { 42 }) and igit_state.opened == 1)
reset_calls()
panel_switch.switch("yazi", { app = "yazi", buffer = 42 })
assert(yazi_state.toggled == 1 and #yazi_state.hidden == 0)
reset_calls()
panel_switch.switch("files", { app = "lazydb", buffer = 43 })
assert(lazydb_state.hidden == 1 and #calls.files == 1)
assert(calls.files[1].query == nil)
reset_calls()
panel_switch.switch("grep", { app = "igit", buffer = 44 })
assert(igit_state.closed == 1 and #calls.grep == 1)
assert(calls.grep[1].search == nil)

-- Buffer-local terminal maps cover every panel in terminal and normal modes.
for _, app in ipairs({ "lazydb", "igit" }) do
  local buffer = vim.api.nvim_create_buf(false, true)
  vim.bo[buffer].filetype = app
  panel_switch.attach_terminal(buffer, app)
  for target, lhs in pairs(panel_switch.keys) do
    for _, mode in ipairs({ "n", "t" }) do
      local mapping = find_map(buffer, mode, lhs)
      assert(mapping and type(mapping.callback) == "function", ("%s %s map missing in %s"):format(app, target, mode))
      assert(mapping.buffer == buffer and mapping.nowait == 1, "terminal maps should be buffer-local and immediate")
    end
  end
  reset_calls()
  find_map(buffer, "t", panel_switch.keys[app]).callback()
  assert(#calls.files == 0 and #calls.grep == 0, "same-panel shortcut should not open a search picker")
  if app == "lazydb" then
    assert(lazydb_state.hidden == 1 and lazydb_state.opened == 0)
  else
    assert(igit_state.closed == 1 and igit_state.opened == 0)
  end
  reset_calls()
  find_map(buffer, "n", panel_switch.keys.files).callback()
  assert(#calls.files == 1 and calls.files[1].query == nil)
  if app == "lazydb" then
    assert(lazydb_state.hidden == 1)
  else
    assert(igit_state.closed == 1)
  end
  vim.api.nvim_buf_delete(buffer, { force = true })
end

-- Current terminal detection works without explicit switch options.
reset_calls()
local channel = vim.fn.jobstart({ "/bin/sh", "-c", "exec cat" }, { term = true })
assert(channel > 0)
local terminal_buffer = vim.api.nvim_get_current_buf()
vim.bo[terminal_buffer].filetype = "lazydb"
panel_switch.switch("igit")
assert(lazydb_state.hidden == 1 and igit_state.opened == 1)
vim.fn.jobstop(channel)
vim.fn.jobwait({ channel }, 1000)
vim.api.nvim_buf_delete(terminal_buffer, { force = true })

-- Yazi maps leave scoped Cmd+Shift+F to yazi_search and keep Cmd+E close behavior.
local attached_yazi = vim.api.nvim_create_buf(false, true)
vim.bo[attached_yazi].filetype = "yazi"
panel_switch.attach_yazi(attached_yazi)
assert(find_map(attached_yazi, "n", "<D-S-F>") == nil, "Yazi owns its scoped search mapping")
assert(find_map(attached_yazi, "t", "<D-S-F>") == nil, "Yazi owns its scoped search mapping")
for target, lhs in pairs(panel_switch.keys) do
  if target ~= "grep" then
    for _, mode in ipairs({ "n", "t" }) do
      assert(find_map(attached_yazi, mode, lhs), ("Yazi %s map missing in %s"):format(target, mode))
    end
  end
end
local close_mapping = find_map(attached_yazi, "t", panel_switch.keys.yazi)
assert(close_mapping.callback == nil and vim.keycode(close_mapping.rhs) == vim.keycode("<C-e>"),
  "Yazi terminal Cmd+E should keep closing Yazi")
reset_calls()
find_map(attached_yazi, "n", panel_switch.keys.yazi).callback()
assert(yazi_state.toggled == 1)
reset_calls()
find_map(attached_yazi, "n", panel_switch.keys.files).callback()
assert(#calls.files == 1 and #yazi_state.hidden == 0)
assert(calls.files[1].context.origin == "yazi" and calls.files[1].context.yazi_buffer == attached_yazi)
reset_calls()
find_map(attached_yazi, "t", panel_switch.keys.lazydb).callback()
assert(vim.deep_equal(yazi_state.hidden, { attached_yazi }) and lazydb_state.opened == 1)
reset_calls()
find_map(attached_yazi, "n", panel_switch.keys.igit).callback()
assert(vim.deep_equal(yazi_state.hidden, { attached_yazi }) and igit_state.opened == 1)
vim.api.nvim_buf_delete(attached_yazi, { force = true })

print("panel-switch-tests: ok")
