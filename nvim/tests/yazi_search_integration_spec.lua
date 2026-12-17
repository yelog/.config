local test_file = debug.getinfo(1, "S").source:gsub("^@", "")
local config_root = vim.fn.fnamemodify(vim.fs.dirname(vim.fs.dirname(test_file)), ":p"):gsub("/$", "")
local plugin_root = vim.fn.stdpath("data") .. "/lazy"
local function find_igit_plugin()
  for _, candidate in ipairs({
    vim.fn.expand("~/workspace/vi/igit.nvim"),
    plugin_root .. "/igit.nvim",
  }) do
    if vim.uv.fs_stat(candidate .. "/lua/igit/init.lua") then
      return candidate
    end
  end
end
local igit_plugin = find_igit_plugin()
local function find_igit_executable()
  if not igit_plugin then
    return
  end
  local ig_use = vim.fn.expand("~/.local/bin/ig-use")
  if vim.fn.executable(ig_use) ~= 1 then
    return
  end
  local result = vim.system({ ig_use, "path" }, { text = true }):wait(1000)
  if result.code ~= 0 then
    return
  end
  local executable = vim.trim(result.stdout or "")
  if executable ~= "" and vim.fn.executable(executable) == 1 then
    return executable
  end
end
local igit_executable = find_igit_executable()

local original_cwd = vim.fn.getcwd()
local temporary = vim.fn.tempname()
vim.fn.mkdir(temporary .. "/jobhandler/子目录", "p")
vim.fn.mkdir(temporary .. "/empty", "p")
local root = assert(vim.uv.fs_realpath(temporary))
local folder = root .. "/jobhandler"
local target = folder .. "/计划 [1] 'work'.properties"
local sibling = folder .. "/sibling.txt"
local outside = root .. "/outside.txt"
local empty = root .. "/empty"
vim.fn.writefile({ "outside=中文" }, outside)
vim.fn.writefile({ "sibling=中文" }, sibling)
vim.fn.writefile({ "header", [=[target=\u4e2d\u6587]=] }, target)
vim.fn.writefile({ "nested=中文" }, folder .. "/子目录/notes.txt")

local missing
for _, executable in ipairs({ "rg", "yazi", "ya" }) do
  if vim.fn.executable(executable) ~= 1 then
    missing = executable
    break
  end
end
if not missing then
  for _, plugin in ipairs({ "plenary.nvim", "snacks.nvim", "nvim-web-devicons", "yazi.nvim" }) do
    if not vim.uv.fs_stat(plugin_root .. "/" .. plugin) then
      missing = plugin
      break
    end
  end
end

local function integration_test()
  local child_tmp = vim.fn.tempname()
  vim.fn.mkdir(child_tmp .. "/state", "p")
  vim.fn.mkdir(child_tmp .. "/cache", "p")
  local env = vim.fn.environ()
  local path = env.PATH or ""
  for _, directory in ipairs({ "/opt/homebrew/bin", "/usr/local/bin", vim.fs.dirname(vim.v.progpath) }) do
    if vim.fn.isdirectory(directory) == 1 and not (":" .. path .. ":"):find(":" .. directory .. ":", 1, true) then
      path = directory .. ":" .. path
    end
  end
  env.PATH = path
  env.XDG_STATE_HOME = child_tmp .. "/state"
  env.XDG_CACHE_HOME = child_tmp .. "/cache"

  local rpc
  local ok, err = xpcall(function()
    rpc = assert(vim.fn.jobstart({
      vim.v.progpath,
      "--headless",
      "--embed",
      "-u",
      "NONE",
      "-n",
      "-i",
      "NONE",
    }, {
      rpc = true,
      env = env,
    }))

    local function run(source, ...)
      return vim.rpcrequest(rpc, "nvim_exec_lua", source, { ... })
    end

    local function press(keys)
      vim.rpcrequest(rpc, "nvim_input", keys)
    end

    local function wait_for(expression, timeout)
      local done = vim.wait(timeout or 4000, function()
        return run("return not not (" .. expression .. ")")
      end, 15)
      if not done then
        local state_ok, state = pcall(run, [=[
          local picker = active_picker()
          local context = ctx()
          return {
            mode = vim.fn.mode(true),
            current_win = vim.api.nvim_get_current_win(),
            editor_win = editor,
            yazi_win = ywin,
            hidden = vim.api.nvim_win_get_config(ywin).hide == true,
            current_buffer = vim.api.nvim_buf_get_name(0),
            target_buffer = target,
            cursor = vim.api.nvim_win_get_cursor(0),
            picker = picker and { query = picker.input.filter.search, count = #picker:items(), closed = picker.closed or false },
            context = context and { ready = context.ya_process.ready, cwd = context.ya_process.cwd, hover = context.ya_process.hovered_url },
            notifications = notifications,
          }
        ]=])
        error("timed out waiting for: " .. expression .. "\nstate: "
          .. vim.inspect(state_ok and state or "unavailable"))
      end
    end

    local function emit(...)
      run([=[
        local args = ...
        local result = ctx().api:emit_to_yazi(args):wait(1500)
        assert(result and result.code == 0, result and result.stderr or "Yazi did not accept action")
      ]=], { ... })
    end

    local function focus(path_to_focus)
      assert(
        run("local path = ...; return focus_path(path)", path_to_focus),
        "could not focus " .. path_to_focus
      )
    end

    local function info()
      return run("return search_info()")
    end

    local function start_search(query, count)
      press("<D-S-F>")
      wait_for(
        "active_picker() and active_picker().shown and not active_picker():is_active() and vim.fn.mode() == 'i'",
        4000
      )
      local snapshot = info()
      assert(snapshot.dirs and #snapshot.dirs == 1, "scoped search should receive one focused path")
      press(query)
      wait_for(string.format(
        "active_picker().input.filter.search == %s and not active_picker():is_active() and #active_picker():items() == %d",
        vim.inspect(query),
        count
      ), 6000)
      return info()
    end

    local function results()
      return run([=[
        local picker = assert(active_picker())
        local lines = {}
        for _, item in ipairs(picker:items()) do
          lines[#lines + 1] = item.line
        end
        table.sort(lines)
        return lines
      ]=])
    end

    local function cancel(path_to_check)
      press("<Esc>")
      wait_for(string.format(
        "active_picker() == nil and vim.api.nvim_get_current_win() == ywin and vim.fn.mode() == 't' and not vim.api.nvim_win_get_config(ywin).hide and ctx().ya_process.hovered_url == %s",
        vim.inspect(path_to_check)
      ), 3500)
      assert(run("return vim.api.nvim_get_current_buf() == ybuf"), "Esc should return to the original Yazi buffer")
    end

    run([=[
      local root, config_root, igit_plugin, igit_executable = ...
      vim.o.columns = 156
      vim.o.lines = 53
      vim.g.mapleader = " "
      for _, plugin in ipairs({ "plenary.nvim", "yazi.nvim", "snacks.nvim", "nvim-web-devicons" }) do
        vim.opt.rtp:prepend(vim.fn.stdpath("data") .. "/lazy/" .. plugin)
      end
      if igit_plugin then
        vim.opt.rtp:prepend(igit_plugin)
      end
      vim.opt.rtp:prepend(config_root)

      require("custom.java_properties").setup()
      local snacks_spec = dofile(config_root .. "/lua/plugins/panel/snacks.lua")
      require("snacks").setup({ picker = snacks_spec.opts.picker })
      history_ready = false
      history_skip_reason = igit_plugin and "selected IGit executable unavailable" or "igit.nvim not installed"
      if igit_plugin then
        local igit_spec = dofile(config_root .. "/lua/plugins/panel/igit.lua")
        if igit_executable then
          igit_spec.opts.command = { igit_executable }
        end
        require("igit").setup(igit_spec.opts)
        local ok, reason = false, "selected IGit executable unavailable"
        if igit_executable then
          ok, reason = pcall(function()
            local command = require("igit")._command(root)
            assert(command, "could not resolve the selected IGit executable")
            local capabilities = require("igit.capabilities").inspect(command, root)
            local supported, capability_error = require("igit.capabilities").check(capabilities, "directory-history")
            assert(supported, capability_error)
          end)
        end
        if ok then
          history_ready = true
          local function git(args)
            local result = vim.system(vim.list_extend({ "git", "-C", root }, args), { text = true }):wait(3000)
            assert(result.code == 0, result.stderr or result.stdout or "git command failed")
          end
          git({ "init", "-q" })
          git({ "add", "." })
          git({
            "-c", "user.name=Yazi Test",
            "-c", "user.email=yazi@example.com",
            "-c", "commit.gpgsign=false",
            "commit", "-q", "-m", "fixture",
          })
        else
          history_skip_reason = tostring(reason)
        end
        vim.keymap.set("t", "<D-S-H>", function()
          error("global IGit history mapping must not run in Yazi")
        end)
      end

      notifications = {}
      vim.notify = function(message, level)
        notifications[#notifications + 1] = { message = message, level = level }
      end

      folder = root .. "/jobhandler"
      target = folder .. "/计划 [1] 'work'.properties"
      sibling = folder .. "/sibling.txt"
      outside = root .. "/outside.txt"
      empty = root .. "/empty"
      vim.api.nvim_set_current_dir(root)
      vim.cmd.edit(outside)
      editor = vim.api.nvim_get_current_win()

      local yazi_spec = dofile(config_root .. "/lua/plugins/panel/yazi.lua")
      assert(yazi_spec[1] == "mikavilpas/yazi.nvim")
      assert(vim.tbl_contains(yazi_spec.opts.forwarded_dds_events, require("custom.yazi_search").event_kind),
        "Yazi config must forward project search DDS responses")
      require("yazi").setup(yazi_spec.opts)
      require("yazi").yazi()
      ywin = vim.api.nvim_get_current_win()
      ybuf = vim.api.nvim_get_current_buf()

      function ctx()
        return require("yazi").active_contexts:current()
      end

      function active_picker()
        for _, picker in ipairs(Snacks.picker.get({ source = "grep" })) do
          if not picker.closed then
            return picker
          end
        end
      end

      function focus_path(path)
        local context = assert(ctx())
        local result = context.api:emit_to_yazi({ "reveal", "--str", path }):wait(1500)
        assert(result and result.code == 0, result and result.stderr or "reveal failed")
        return vim.wait(3500, function()
          return context.ya_process.hovered_url == path
        end, 15)
      end

      function search_info()
        local picker = assert(active_picker())
        return {
          dirs = picker.opts.dirs,
          scope = picker.opts._project_search_scope or "",
          mode = vim.fn.mode(),
          current = picker:filter().current_win,
          input_win = picker.input.win.win,
          main = picker.main,
          z_input = vim.api.nvim_win_get_config(picker.input.win.win).zindex,
          z_yazi = vim.api.nvim_win_get_config(ywin).zindex,
          hidden = vim.api.nvim_win_get_config(ywin).hide == true,
          cwd = vim.fn.getcwd(),
          query = picker.input.filter.search,
          count = #picker:items(),
        }
      end

      function context_info()
        local context = ctx()
        return {
          exists = context ~= nil,
          ready = context and context.ya_process.ready or false,
          id = context and context.ya_process.yazi_id or "",
          cwd = context and context.ya_process.cwd or "",
          hover = context and context.ya_process.hovered_url or "",
          count = #require("yazi").active_contexts:all(),
        }
      end

      function opened_target()
        return vim.api.nvim_get_current_win() == editor
          and vim.api.nvim_win_get_buf(editor) == vim.fn.bufnr(target)
          and vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(editor)) == target
          and vim.deep_equal(vim.api.nvim_win_get_cursor(editor), { 2, #"target=" })
      end

      function igit_info()
        local buf = vim.api.nvim_get_current_buf()
        return {
          filetype = vim.bo[buf].filetype,
          win = vim.api.nvim_get_current_win(),
          yazi_win = ywin,
          yazi_buf = ybuf,
          mode = vim.fn.mode(true),
          cwd = vim.fn.getcwd(),
          info = vim.b[buf].igit,
          argv = vim.b[buf].igit and vim.b[buf].igit.argv or nil,
          yazi_id = ctx() and ctx().ya_process.yazi_id or "",
        }
      end

      function active_igit()
        return vim.bo[0].filetype == "igit" and vim.b[0].igit ~= nil
      end
    ]=], root, config_root, igit_plugin, igit_executable)

    wait_for("ctx() and ctx().ya_process.ready and vim.fn.mode() == 't'", 4000)
    assert(run("return vim.bo[ybuf].filetype") == "yazi")
    assert(run("return vim.fn.maparg('<D-S-F>', 't', false, true).buffer") == 1)
    assert(run("return vim.fn.maparg('<D-S-H>', 't', false, true).buffer") == 1)
    assert(run("return vim.fn.maparg('<D-S-F>', 'n', false, true).buffer") == 1)
    assert(run("return vim.fn.maparg('<D-S-H>', 'n', false, true).buffer") == 1)

    local initial_context = run("return context_info()")
    assert(initial_context.count == 1, "Yazi should start one scoped session")

    focus(folder)
    local directory_info = start_search("中文", 3)
    assert(vim.deep_equal(directory_info.dirs, { folder }), "directory search must use the focused folder")
    assert(directory_info.scope == "jobhandler/", "Results should show the focused directory scope")
    assert(directory_info.mode == "i", "search input should accept typing")
    assert(directory_info.current == run("return ywin"), "Esc should know the originating Yazi window")
    assert(directory_info.main == run("return editor"), "confirm should open in the editor window")
    assert(directory_info.z_input > directory_info.z_yazi, "search must render above Yazi")
    assert(not directory_info.hidden, "opening search should keep Yazi visible")
    assert(directory_info.cwd == root, "scoped search must keep Neovim's project cwd")
    local directory_results = results()
    assert(vim.deep_equal(directory_results, { "nested=中文", "sibling=中文", "target=中文" }),
      "directory search should include nested decoded properties and exclude outside files")
    cancel(folder)
    assert(run("return context_info()").count == 1)

    focus(empty)
    emit("enter")
    wait_for("ctx().ya_process.cwd == empty")
    run("notifications = {}")
    press("<D-S-F>")
    wait_for(
      "vim.fn.mode() == 't' and vim.api.nvim_get_current_win() == ywin and #notifications == 1 and active_picker() == nil",
      3500
    )
    local empty_notifications = run("return notifications")
    assert(empty_notifications[1].message == "Select an existing file or directory in Yazi to search",
      "an empty directory should not search a stale focused path")
    assert(empty_notifications[1].level == vim.log.levels.WARN)
    run("notifications = {}")
    press("<D-S-H>")
    wait_for(
      "vim.fn.mode() == 't' and vim.api.nvim_get_current_win() == ywin and #notifications == 1 and not active_igit()",
      3500
    )
    local empty_history_notifications = run("return notifications")
    assert(empty_history_notifications[1].message == "Select an existing file or directory in Yazi to view history",
      "an empty directory should not open a stale IGit history target")
    assert(empty_history_notifications[1].level == vim.log.levels.WARN)

    focus(outside)
    emit("toggle", "--state=on")
    focus(sibling)
    emit("toggle", "--state=on")
    focus(target)
    local target_info = start_search("中文", 1)
    assert(vim.deep_equal(target_info.dirs, { target }), "single-file search must target only the focused file")
    assert(target_info.scope == "jobhandler/计划 [1] 'work'.properties", "Results should show the focused file scope")
    assert(vim.deep_equal(results(), { "target=中文" }), "multi-selection must not widen the focused file search")
    cancel(target)

    local function close_igit()
      assert(run("return require('igit').close()"), "closing IGit should hide its window")
      wait_for(
        "vim.api.nvim_get_current_win() == ywin and vim.api.nvim_get_current_buf() == ybuf and vim.fn.mode() == 't'",
        3500
      )
      vim.wait(120)
      wait_for(
        "vim.api.nvim_get_current_win() == ywin and vim.api.nvim_get_current_buf() == ybuf and vim.fn.mode() == 't'",
        1500
      )
      run([=[
        for _, buf in ipairs(vim.api.nvim_list_bufs()) do
          if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].filetype == "igit" then
            pcall(vim.api.nvim_buf_delete, buf, { force = true })
          end
        end
      ]=])
    end

    if run("return history_ready") then
      local before_history = run("return context_info()")
      press("<D-S-H>")
      wait_for("active_igit()", 5000)
      local file_history = run("return igit_info()")
      assert(file_history.win ~= file_history.yazi_win, "IGit history should open in its own focused window")
      assert(file_history.info.panel == "log", "IGit should open the log panel")
      assert(not vim.tbl_contains(file_history.argv, "--directory-history"),
        "file history should not request directory history")
      assert(file_history.argv[#file_history.argv] == target,
        "file history should preserve the focused Unicode and quoted path")
      assert(file_history.cwd == root, "file history should keep the project working directory")
      assert(file_history.yazi_id == before_history.id, "file history should keep the Yazi process alive")
      close_igit()
      assert(run("return context_info()").hover == target, "closing IGit should preserve Yazi's focus")

      focus(folder)
      run("notifications = {}")
      press("<D-S-H>")
      wait_for("active_igit()", 5000)
      local folder_history = run("return igit_info()")
      assert(folder_history.info.panel == "log")
      assert(vim.tbl_contains(folder_history.argv, "--directory-history"),
        "directory history should request IGit directory history")
      assert(folder_history.argv[#folder_history.argv] == folder,
        "directory history should target only the focused folder")
      assert(folder_history.cwd == root, "directory history should keep the project working directory")
      close_igit()
      assert(run("return context_info()").hover == folder, "closing IGit should return to the same folder in Yazi")
    else
      print("yazi-history-integration: skipped (" .. run("return history_skip_reason") .. ")")
    end

    focus(target)
    local before_hide = run("return context_info()")
    assert(before_hide.exists and before_hide.count == 1)
    start_search("中文", 1)
    press("<CR>")
    wait_for(
      "active_picker() == nil and vim.api.nvim_win_get_config(ywin).hide == true and opened_target() and ctx() ~= nil",
      4000
    )
    local hidden = run("return context_info()")
    assert(hidden.exists and hidden.ready and hidden.count == 1, "confirm should keep the Yazi process alive")
    assert(hidden.id == before_hide.id, "confirm should keep the same Yazi session")
    assert(hidden.cwd == before_hide.cwd, "hiding Yazi should preserve its directory")
    assert(run("return vim.fn.getcwd()") == root, "confirm should not change the project cwd")

    run("return require('custom.yazi_search').toggle()")
    wait_for(
      "vim.api.nvim_get_current_win() == ywin and vim.api.nvim_get_current_buf() == ybuf and vim.fn.mode() == 't' and not vim.api.nvim_win_get_config(ywin).hide and ctx() ~= nil and ctx().ya_process.ready and ctx().ya_process.hovered_url == target",
      3500
    )
    local restored = run("return context_info()")
    assert(restored.exists and restored.ready and restored.count == 1, "Cmd+E should restore rather than start another Yazi")
    assert(restored.id == before_hide.id and restored.cwd == before_hide.cwd,
      "Cmd+E should preserve Yazi's session and working directory")

    run("return require('custom.yazi_search').toggle()")
    wait_for("ctx() == nil and not vim.api.nvim_buf_is_valid(ybuf)", 3500)
  end, debug.traceback)

  if rpc then
    pcall(run, "vim.cmd('qa!')")
    local finished = vim.fn.jobwait({ rpc }, 1500)[1]
    if finished == -1 then
      pcall(vim.fn.jobstop, rpc)
    end
  end
  vim.fn.delete(child_tmp, "rf")
  return ok, err
end

local ok, err = true, nil
if missing then
  print("yazi-search-integration-tests: skipped (" .. missing .. " not installed)")
else
  ok, err = integration_test()
end

vim.api.nvim_set_current_dir(original_cwd)
vim.fn.delete(root, "rf")
if not ok then
  print(err)
  vim.cmd("cquit")
end
if not missing then
  print("yazi-search-integration-tests: ok")
end
vim.cmd("qa!")
