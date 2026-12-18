local test_file = debug.getinfo(1, "S").source:gsub("^@", "")
local config_root = vim.fn.fnamemodify(vim.fs.dirname(vim.fs.dirname(test_file)), ":p"):gsub("/$", "")
package.path = table.concat({
  config_root .. "/lua/?.lua",
  config_root .. "/lua/?/init.lua",
  package.path,
}, ";")

local yazi_search = require("custom.yazi_search")

local original_cwd = vim.fn.getcwd()
local temporary = vim.fn.tempname()
vim.fn.mkdir(temporary, "p")
local root = assert(vim.uv.fs_realpath(temporary))
local folder = root .. "/folder"
local target = folder .. "/计划 [1] 'work'.properties"
local nested = folder .. "/子目录"
vim.fn.mkdir(nested, "p")
vim.fn.mkdir(root .. "/empty", "p")
vim.fn.mkdir(root .. "/$HOME", "p")
vim.fn.writefile({ "target=中文" }, target)
vim.fn.writefile({ "nested=中文" }, nested .. "/notes.txt")
vim.fn.writefile({ "env=中文" }, root .. "/$HOME/inside.txt")
local linked = root .. "/linked"
assert(vim.uv.fs_symlink(folder, linked))

local original_notify = vim.notify
local notifications = {}
vim.notify = function(message, level)
  notifications[#notifications + 1] = { message = message, level = level }
end

local opened = {}
package.loaded["custom.project_search"] = {
  open = function(options)
    opened[#opened + 1] = options
    return options
  end,
}

local history_opened = {}
local history_failure
local history_unavailable
package.loaded["igit"] = {
  open = function(panel, options)
    if history_failure then
      error(history_failure)
    end
    if history_unavailable then
      return nil, history_unavailable
    end
    history_opened[#history_opened + 1] = { panel = panel, options = options }
    return 9001
  end,
}

local jump
package.loaded["snacks.picker.actions"] = {
  jump = function(picker, item, action)
    if jump then
      jump(picker, item, action)
    end
  end,
}

local editor_win = vim.api.nvim_get_current_win()
local editor_buffer = vim.api.nvim_create_buf(true, false)
vim.api.nvim_win_set_buf(editor_win, editor_buffer)

local function reset_sessions()
  yazi_search.reset()
  for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
    if buffer ~= editor_buffer and vim.api.nvim_buf_is_valid(buffer) and vim.bo[buffer].filetype == "yazi" then
      pcall(vim.api.nvim_buf_delete, buffer, { force = true })
    end
  end
  vim.api.nvim_set_current_win(editor_win)
end

local function new_session(yazi_id, options)
  local buffer = vim.api.nvim_create_buf(false, true)
  vim.bo[buffer].filetype = "yazi"
  local window = vim.api.nvim_open_win(buffer, true, {
    relative = "editor",
    row = 1,
    col = 1,
    width = 30,
    height = 6,
  })
  local emitted = {}
  local api = {
    emit_to_yazi = function(_, args)
      emitted[#emitted + 1] = args
      return {}
    end,
  }
  yazi_search.attach(buffer, {
    api = api,
    ya_process = { yazi_id = yazi_id },
  }, options)
  return { buffer = buffer, window = window, yazi_id = yazi_id, emitted = emitted }
end

local function trigger(session, lhs)
  lhs = lhs or "<D-S-F>"
  local mapping
  for _, entry in ipairs(vim.api.nvim_buf_get_keymap(session.buffer, "t")) do
    if entry.callback and vim.keycode(entry.lhs) == vim.keycode(lhs) then
      mapping = entry
      break
    end
  end
  assert(mapping, "missing buffer-local Yazi mapping: " .. lhs)
  mapping.callback()
end

local function last_request(session)
  local args = session.emitted[#session.emitted]
  assert(args and args[1] == "shell" and args[2] == "--", "unexpected Yazi request")
  local command = args[3]
  local prefix = "ya pub-to 0 " .. yazi_search.event_kind .. " --list "
  assert(vim.startswith(command, prefix), "unexpected DDS command: " .. command)
  assert(vim.endswith(command, ' "$YAZI_NVIM_ID" %h'), "DDS command must ask Yazi for the live hovered path")
  local request_id = command:sub(#prefix + 1):match("^(%S+) ")
  assert(request_id, "missing request correlation id")
  return request_id
end

local function reply(yazi_id, request_id, path)
  local payload = { request_id, yazi_id }
  if path ~= nil then
    payload[3] = path
  end
  yazi_search.handle_event({
    type = yazi_search.event_kind,
    raw_data = vim.json.encode(payload),
  })
end

local function search_path(session, path)
  trigger(session)
  local request_id = last_request(session)
  reply(session.yazi_id, request_id, path)
  return request_id
end

local function history_path(session, path)
  trigger(session, "<D-S-H>")
  local request_id = last_request(session)
  reply(session.yazi_id, request_id, path)
  return request_id
end

local function picker_with(items)
  return {
    closed = false,
    norm = function(_, callback)
      callback()
    end,
    selected = function(_, options)
      assert(options.fallback)
      return items
    end,
  }
end

local ok, err = xpcall(function()
  local session = new_session("yazi-a")
  assert(session.window == vim.api.nvim_get_current_win())
  for _, entry in ipairs(vim.api.nvim_get_keymap("t")) do
    assert(vim.keycode(entry.lhs) ~= vim.keycode("<D-S-F>"), "Yazi search must not create a global terminal mapping")
  end
  assert(vim.fn.maparg("<D-S-F>", "t", false, true).buffer == 1, "Yazi search must register a buffer-local mapping")
  assert(vim.fn.maparg("<D-S-H>", "t", false, true).buffer == 1, "Yazi history must register a buffer-local mapping")
  assert(vim.fn.maparg("<D-S-F>", "n", false, true).buffer == 1,
    "Yazi search must also override terminal-normal mappings")
  assert(vim.fn.maparg("<D-S-H>", "n", false, true).buffer == 1,
    "Yazi history must also override terminal-normal mappings")

  trigger(session)
  assert(#session.emitted == 1, "shortcut should request the live focus from Yazi")
  local first_request = last_request(session)
  trigger(session)
  assert(#session.emitted == 1, "a pending request should ignore repeated shortcuts")

  yazi_search.handle_event({ type = yazi_search.event_kind, raw_data = "{broken" })
  yazi_search.handle_event({ type = "other", raw_data = vim.json.encode({ first_request, "yazi-a", folder }) })
  reply("other-session", first_request, folder)
  reply("yazi-a", "wrong-request", folder)
  assert(#opened == 0, "unrelated or malformed DDS events must be ignored")

  reply("yazi-a", first_request, folder)
  assert(#opened == 1, "matching DDS response should open project search")
  assert(vim.deep_equal(opened[1].dirs, { folder }), "directory scope should reach Snacks unchanged")
  local escape = opened[1].win.input.keys["<Esc>"]
  assert(vim.deep_equal(escape, { "cancel", mode = { "n", "i" } }), "Esc must cancel and return to Yazi")
  assert(type(opened[1].confirm) == "function", "Yazi search needs a confirm handler")

  reply("yazi-a", first_request, folder)
  assert(#opened == 1, "a duplicate response must not reopen search")
  assert(vim.fn.getcwd() == original_cwd, "scoped search must not change the project cwd")

  trigger(session)
  local second_request = last_request(session)
  assert(second_request ~= first_request, "every shortcut press should have a fresh request id")
  reply("yazi-a", second_request, target)
  assert(#opened == 2 and vim.deep_equal(opened[2].dirs, { target }),
    "file scope should preserve Unicode, spaces, brackets, and quotes")

  local invalid_cases = {
    { path = root .. "/missing", message = "Select an existing file or directory in Yazi to search" },
    { path = "folder", message = "Select an existing file or directory in Yazi to search" },
    { path = root .. "/$HOME", message = "Search canceled because Snacks would expand an environment variable in the path" },
    { path = "", message = "Select an existing file or directory in Yazi to search" },
    { path = nil, message = "Select an existing file or directory in Yazi to search" },
  }
  for _, case in ipairs(invalid_cases) do
    notifications = {}
    local before = #opened
    search_path(session, case.path)
    assert(#opened == before, "invalid focus must not open search for " .. vim.inspect(case.path))
    assert(#notifications == 1 and notifications[1].message == case.message,
      "invalid focus should explain why search was cancelled")
    assert(notifications[1].level == vim.log.levels.WARN)
  end

  local search_count = #opened
  local history_count = #history_opened
  history_path(session, folder)
  assert(#opened == search_count, "history must not open project search")
  assert(#history_opened == history_count + 1, "directory history should open IGit log")
  assert(history_opened[#history_opened].panel == "log")
  assert(vim.deep_equal(history_opened[#history_opened].options, { directory = folder }),
    "directory history should target only the focused folder")

  history_path(session, target)
  assert(vim.deep_equal(history_opened[#history_opened].options, { file = target }),
    "file history should preserve Unicode, spaces, brackets, and quotes")

  local env_file = root .. "/$HOME/inside.txt"
  history_path(session, env_file)
  assert(vim.deep_equal(history_opened[#history_opened].options, { file = env_file }),
    "IGit history should accept literal environment-like paths")
  assert(#opened == search_count, "history requests should never fall back to project search")

  notifications = {}
  local before_invalid_history = #history_opened
  history_path(session, linked)
  assert(#history_opened == before_invalid_history, "directory symlinks must not open IGit history")
  assert(#notifications == 1 and notifications[1].message == "IGit cannot show history for a directory symlink")

  notifications = {}
  history_path(session, "")
  assert(#history_opened == before_invalid_history, "empty history targets must not open IGit")
  assert(#notifications == 1
    and notifications[1].message == "Select an existing file or directory in Yazi to view history")

  history_unavailable = "directory-history is unavailable"
  notifications = {}
  history_path(session, folder)
  assert(#history_opened == before_invalid_history, "failed IGit opens must not be reported as opened")
  assert(#notifications == 0, "IGit's own error notification should not be duplicated")
  history_unavailable = nil

  history_failure = "igit exploded"
  notifications = {}
  history_path(session, target)
  assert(#history_opened == before_invalid_history)
  assert(#notifications == 1 and notifications[1].level == vim.log.levels.ERROR)
  assert(notifications[1].message:find("Could not open Yazi history in IGit", 1, true))
  history_failure = nil

  reset_sessions()
  local pending_session = new_session("timeout-session", { timeout = 25 })
  notifications = {}
  trigger(pending_session)
  local timeout_request = last_request(pending_session)
  assert(vim.wait(600, function()
    return #notifications == 1
  end, 10), "missing Yazi response should time out")
  assert(notifications[1].message:find("Yazi did not report", 1, true), "timeout should report a Yazi warning")
  local opened_before_late_reply = #opened
  reply(pending_session.yazi_id, timeout_request, folder)
  assert(#opened == opened_before_late_reply, "a response after timeout must be ignored")
  trigger(pending_session)
  local new_request = last_request(pending_session)
  assert(new_request ~= timeout_request, "timeout should clear the pending request")
  reply(pending_session.yazi_id, new_request, folder)

  notifications = {}
  trigger(pending_session, "<D-S-H>")
  local history_timeout_request = last_request(pending_session)
  assert(vim.wait(600, function()
    return #notifications == 1
  end, 10), "missing Yazi response for history should time out")
  assert(notifications[1].message == "Yazi did not report a focused file or directory for history")
  local history_before_late_reply = #history_opened
  reply(pending_session.yazi_id, history_timeout_request, folder)
  assert(#history_opened == history_before_late_reply, "a history response after timeout must be ignored")

  notifications = {}
  vim.api.nvim_buf_delete(pending_session.buffer, { force = true })
  vim.wait(80, function()
    return false
  end, 10)
  assert(#notifications == 0, "closing Yazi while waiting must cancel the timer")

  reset_sessions()
  notifications = {}
  local hidden_session = new_session("hide-session", { timeout = 25 })
  trigger(hidden_session)
  local hidden_request = last_request(hidden_session)
  local opened_before_hide = #opened
  assert(yazi_search.hide(hidden_session.buffer) == true, "hide should hide the Yazi session")
  assert(vim.api.nvim_win_get_config(hidden_session.window).hide == true,
    "hidden Yazi window should be marked hidden")
  reply(hidden_session.yazi_id, hidden_request, folder)
  assert(#opened == opened_before_hide, "hiding Yazi must cancel the pending search request")
  vim.wait(80, function() return false end, 10)
  assert(#notifications == 0, "cancelled pending request must not time out")
  assert(yazi_search.hide(999999) == false, "hiding an unknown buffer should be harmless")
  assert(yazi_search.restore(hidden_session.buffer) == true, "hidden session should still restore")

  reset_sessions()
  local scoped = new_session("confirm-session")
  search_path(scoped, folder)
  local options = opened[#opened]
  local jumps = {}
  jump = function(picker, item, action)
    jumps[#jumps + 1] = { picker = picker, item = item, action = action }
    picker.closed = true
    vim.api.nvim_set_current_win(editor_win)
  end

  local empty_picker = picker_with({})
  options.confirm(empty_picker, nil, "confirm")
  assert(#jumps == 1, "Enter without matches should still use Snacks' default jump")
  assert(not vim.api.nvim_win_get_config(scoped.window).hide,
    "Enter without selected results must not hide Yazi")

  vim.api.nvim_set_current_win(scoped.window)
  local item = { file = target, pos = { 1, 0 } }
  local result_picker = picker_with({ item })
  local action = { name = "confirm" }
  options.confirm(result_picker, item, action)
  assert(jumps[2].item == item and jumps[2].action == action, "confirm should forward the current result to Snacks")
  assert(vim.api.nvim_get_current_win() == editor_win, "confirm should first jump in the editor")
  assert(vim.api.nvim_win_get_config(scoped.window).hide == true, "confirm with a match should hide Yazi")

  assert(yazi_search.restore(scoped.buffer) == true, "hidden Yazi should be restorable")
  assert(vim.api.nvim_get_current_win() == scoped.window, "restore should focus the same Yazi window")
  assert(not vim.api.nvim_win_get_config(scoped.window).hide, "restored Yazi must be visible")
  assert(yazi_search.restore(scoped.buffer) == false, "restoring twice should be harmless")

  search_path(scoped, target)
  options = opened[#opened]
  vim.api.nvim_set_current_win(scoped.window)
  options.confirm(picker_with({ item }), item, action)
  assert(vim.api.nvim_win_get_config(scoped.window).hide == true)
  yazi_search.toggle()
  assert(vim.api.nvim_get_current_win() == scoped.window, "Cmd+E should restore hidden Yazi")
  assert(not vim.api.nvim_win_get_config(scoped.window).hide)

  search_path(scoped, folder)
  options = opened[#opened]
  vim.api.nvim_set_current_win(scoped.window)
  jump = function(_, _, _)
    error("jump failed")
  end
  notifications = {}
  options.confirm(picker_with({ item }), item, action)
  assert(#notifications == 1 and notifications[1].level == vim.log.levels.ERROR)
  assert(not vim.api.nvim_win_get_config(scoped.window).hide, "failed jump must not hide Yazi")

  yazi_search.toggle()
  assert(not vim.api.nvim_buf_is_valid(scoped.buffer), "Cmd+E on a visible Yazi should keep its close behavior")
end, debug.traceback)

vim.notify = original_notify
yazi_search.reset()
vim.api.nvim_set_current_dir(original_cwd)
vim.fn.delete(root, "rf")

if not ok then
  print(err)
  vim.cmd("cquit")
end
print("yazi-search-tests: ok")
vim.cmd("qa!")
