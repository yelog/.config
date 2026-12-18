local M = {}

M.event_kind = "nvim-project-search"

local default_timeout_ms = 2000
local resume_interval_ms = 10
local resume_settle_ticks = 3
local resume_timeout_ms = 300
local sessions = {}
local request_seq = 0
local hidden_seq = 0
local autocmd_group

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.WARN)
end

local function close_timer(timer)
  if timer and not timer:is_closing() then
    timer:stop()
    timer:close()
  end
end

local function stop_resume_timer(session)
  local timer = session.resume_timer
  if timer then
    session.resume_timer = nil
    close_timer(timer)
  end
end

local function clear_pending(session)
  local pending = session.pending
  session.pending = nil
  if pending then
    close_timer(pending.timer)
  end
end

local function cleanup_session(session)
  clear_pending(session)
  stop_resume_timer(session)
  if session.return_autocmd then
    pcall(vim.api.nvim_del_autocmd, session.return_autocmd)
    session.return_autocmd = nil
  end
end

local function resume_terminal(session)
  stop_resume_timer(session)
  local buffer = session.buffer
  local timer = vim.uv.new_timer()
  session.resume_timer = timer
  local elapsed = 0
  local stable = 0

  local function settle()
    if session.resume_timer ~= timer then
      return
    end
    if not vim.api.nvim_buf_is_valid(buffer) or vim.api.nvim_get_current_buf() ~= buffer then
      stop_resume_timer(session)
      return
    end

    local mode = vim.fn.mode(true)
    if mode == "t" then
      stable = stable + 1
    elseif mode == "nt" then
      stable = 0
      pcall(vim.cmd.startinsert)
    else
      stop_resume_timer(session)
      return
    end

    elapsed = elapsed + resume_interval_ms
    if (stable >= resume_settle_ticks and elapsed >= 50) or elapsed >= resume_timeout_ms then
      stop_resume_timer(session)
    end
  end

  timer:start(0, resume_interval_ms, vim.schedule_wrap(settle))
end

local function session_window_valid(session)
  return session.window
    and vim.api.nvim_win_is_valid(session.window)
    and vim.api.nvim_win_get_buf(session.window) == session.buffer
end

local function hide_session(session)
  if not session_window_valid(session) then
    return false
  end
  if not vim.api.nvim_win_get_config(session.window).hide then
    vim.api.nvim_win_set_config(session.window, { hide = true })
  end
  if not session.hidden then
    hidden_seq = hidden_seq + 1
    session.hidden_order = hidden_seq
  end
  session.hidden = true
  return true
end

function M.hide(buffer)
  local session = sessions[buffer]
  if not session then
    return false
  end
  clear_pending(session)
  stop_resume_timer(session)
  if session.return_autocmd then
    pcall(vim.api.nvim_del_autocmd, session.return_autocmd)
    session.return_autocmd = nil
  end
  return hide_session(session)
end

function M.confirm_result(buffer, picker, item, action)
  picker:norm(function()
    local ok, err = pcall(function()
      local items = picker:selected({ fallback = true })
      require("snacks.picker.actions").jump(picker, item, action)
      local session = sessions[buffer]
      if #items > 0 and session then
        hide_session(session)
      end
    end)
    if not ok then
      notify("Could not open Yazi search result: " .. tostring(err), vim.log.levels.ERROR)
    end
  end)
end

local function valid_target(path, action)
  local stat = type(path) == "string"
    and vim.startswith(path, "/")
    and vim.uv.fs_stat(path)
  if not stat or (stat.type ~= "file" and stat.type ~= "directory") then
    local purpose = action == "history" and "view history" or "search"
    return false, "Select an existing file or directory in Yazi to " .. purpose
  end
  if action == "search"
    and vim.fs.normalize(path) ~= vim.fs.normalize(path, { expand_env = false }) then
    return false, "Search canceled because Snacks would expand an environment variable in the path"
  end
  if action == "history" and stat.type == "directory" then
    local link = vim.uv.fs_lstat(path)
    if link and link.type == "link" then
      return false, "IGit cannot show history for a directory symlink"
    end
  end
  return true, stat
end

function M.open_search(session, path)
  local valid, message = valid_target(path, "search")
  if not valid then
    notify(message)
    resume_terminal(session)
    return
  end

  stop_resume_timer(session)
  local ok, err = pcall(function()
    require("custom.project_search").open({
      dirs = { path },
      _panel_switch_context = {
        origin = "yazi",
        yazi_buffer = session.buffer,
        scope = path,
      },
      win = { input = { keys = { ["<Esc>"] = { "cancel", mode = { "n", "i" } } } } },
      confirm = function(picker, item, action)
        M.confirm_result(session.buffer, picker, item, action)
      end,
    })
  end)
  if not ok then
    notify("Could not open Yazi search: " .. tostring(err), vim.log.levels.ERROR)
    resume_terminal(session)
  end
end

local function watch_return_to_terminal(session)
  stop_resume_timer(session)
  if session.return_autocmd then
    pcall(vim.api.nvim_del_autocmd, session.return_autocmd)
  end
  session.return_autocmd = vim.api.nvim_create_autocmd("WinEnter", {
    group = autocmd_group,
    buffer = session.buffer,
    once = true,
    callback = function()
      session.return_autocmd = nil
      resume_terminal(session)
    end,
  })
end

function M.open_history(session, path)
  local valid, detail = valid_target(path, "history")
  if not valid then
    notify(detail)
    resume_terminal(session)
    return
  end

  local options = detail.type == "directory" and { directory = path } or { file = path }
  local ok, buffer = pcall(function()
    return require("igit").open("log", options)
  end)
  if not ok then
    notify("Could not open Yazi history in IGit: " .. tostring(buffer), vim.log.levels.ERROR)
    resume_terminal(session)
    return
  end
  if not buffer then
    resume_terminal(session)
    return
  end
  watch_return_to_terminal(session)
end

function M.handle_event(data)
  if type(data) ~= "table" or data.type ~= M.event_kind or type(data.raw_data) ~= "string" then
    return
  end

  local decoded, payload = pcall(vim.json.decode, data.raw_data)
  if not decoded or type(payload) ~= "table" then
    return
  end

  local request_id, yazi_id, path = payload[1], payload[2], payload[3]
  if type(request_id) ~= "string" or type(yazi_id) ~= "string" then
    return
  end

  local matched_buffer
  for buffer, session in pairs(sessions) do
    if session.yazi_id == yazi_id and session.pending and session.pending.id == request_id then
      matched_buffer = buffer
      break
    end
  end
  if not matched_buffer then
    return
  end

  local session = sessions[matched_buffer]
  local action = session.pending.action or "search"
  clear_pending(session)
  if not vim.api.nvim_buf_is_valid(matched_buffer)
    or vim.api.nvim_get_current_buf() ~= matched_buffer then
    return
  end
  if action == "history" then
    M.open_history(session, path)
  else
    M.open_search(session, path)
  end
end

local function request_target(session, action)
  if session.pending or not vim.api.nvim_buf_is_valid(session.buffer) then
    return
  end

  stop_resume_timer(session)
  action = action == "history" and "history" or "search"
  pcall(vim.cmd.stopinsert)
  request_seq = request_seq + 1
  local request_id = string.format("%d-%d", vim.fn.getpid(), request_seq)
  local timer = vim.uv.new_timer()
  local pending = { id = request_id, timer = timer, action = action }
  session.pending = pending

  timer:start(
    session.timeout,
    0,
    vim.schedule_wrap(function()
      if session.pending ~= pending then
        return
      end
      session.pending = nil
      close_timer(timer)
      notify("Yazi did not report a focused file or directory for " .. action)
      resume_terminal(session)
    end)
  )

  local command = string.format(
    'ya pub-to 0 %s --list %s "$YAZI_NVIM_ID" %%h',
    M.event_kind,
    request_id
  )
  local ok, err = pcall(session.api.emit_to_yazi, session.api, { "shell", "--", command })
  if not ok and session.pending == pending then
    clear_pending(session)
    notify("Could not request the focused Yazi path: " .. tostring(err), vim.log.levels.ERROR)
    resume_terminal(session)
  end
end

local function ensure_autocmd()
  if autocmd_group then
    return
  end
  autocmd_group = vim.api.nvim_create_augroup("YaziProjectSearch", { clear = true })
  vim.api.nvim_create_autocmd("User", {
    group = autocmd_group,
    pattern = "YaziDDSCustom",
    callback = function(event)
      M.handle_event(event.data)
    end,
  })
end

function M.attach(buffer, context, options)
  ensure_autocmd()

  local previous = sessions[buffer]
  if previous then
    cleanup_session(previous)
  end

  local session = {
    buffer = buffer,
    api = context.api,
    yazi_id = context.ya_process.yazi_id,
    window = vim.api.nvim_get_current_win(),
    timeout = options and options.timeout or default_timeout_ms,
    hidden = false,
  }
  sessions[buffer] = session

  vim.api.nvim_create_autocmd("BufWipeout", {
    group = autocmd_group,
    buffer = buffer,
    once = true,
    callback = function()
      local current = sessions[buffer]
      if current then
        cleanup_session(current)
        sessions[buffer] = nil
      end
    end,
  })

  for _, mode in ipairs({ "n", "t" }) do
    vim.keymap.set(mode, "<D-S-F>", function()
      request_target(session, "search")
    end, {
      buffer = buffer,
      desc = "Search this file or directory in Yazi",
    })
    vim.keymap.set(mode, "<D-S-H>", function()
      request_target(session, "history")
    end, {
      buffer = buffer,
      desc = "Open IGit file or directory history in Yazi",
    })
  end
end

function M.restore(buffer)
  local candidate
  for current_buffer, session in pairs(sessions) do
    if (not buffer or current_buffer == buffer) and session.hidden and session_window_valid(session) then
      if vim.api.nvim_win_get_config(session.window).hide then
        if not candidate or (session.hidden_order or 0) > (candidate.hidden_order or 0) then
          candidate = session
        end
      else
        session.hidden = false
      end
    end
  end
  if not candidate then
    return false
  end

  local ok = pcall(vim.api.nvim_win_set_config, candidate.window, { hide = false })
  if not ok then
    return false
  end
  candidate.hidden = false
  if not pcall(vim.api.nvim_set_current_win, candidate.window) then
    return false
  end
  pcall(vim.cmd.startinsert)
  resume_terminal(candidate)
  return true
end

function M.toggle()
  local visible_yazi
  local hidden_yazi
  for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
    if vim.bo[buffer].filetype == "yazi" then
      local session = sessions[buffer]
      if session
        and session.hidden
        and session_window_valid(session)
        and vim.api.nvim_win_get_config(session.window).hide then
        hidden_yazi = hidden_yazi or buffer
      else
        visible_yazi = visible_yazi or buffer
      end
    end
  end

  if visible_yazi then
    vim.api.nvim_buf_delete(visible_yazi, { force = true })
  elseif hidden_yazi and M.restore(hidden_yazi) then
    return
  else
    require("yazi").yazi()
  end
end

function M.reset()
  for _, session in pairs(sessions) do
    cleanup_session(session)
  end
  sessions = {}
end

return M
