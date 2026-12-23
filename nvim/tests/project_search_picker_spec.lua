local config_root = vim.fn.getcwd()
vim.opt.rtp:append(config_root)
vim.opt.rtp:append(vim.fn.stdpath("data") .. "/lazy/snacks.nvim")
vim.o.columns = 120
vim.o.lines = 40

_G.Snacks = require("snacks")
Snacks.setup({
  picker = {
    enabled = true,
    sources = { grep = require("custom.project_search").source() },
  },
})

local dir = vim.fn.tempname()
vim.fn.mkdir(dir, "p")
vim.fn.writefile({
  "MAIL_JOB表配置的名称",
  "MAIL_JOB_ID",
  "SELECT * FROM MAIL_JOB WHERE id = 1",
  "mail_job = something",
  " mail_job leading",
  "\t\t" .. string.rep("service.", 90) .. "findUser(提交人);",
}, dir .. "/Test.java")

local ok, err = xpcall(function()
  local project_search = require("custom.project_search")
  local picker = project_search.open({ cwd = dir, show_delay = 0 })
  local function wait()
    assert(vim.wait(5000, function() return picker.shown and not picker:is_active() end, 20),
      "project search did not settle")
  end
  local function lines()
    local ret = {}
    for _, item in ipairs(picker:items()) do
      ret[#ret + 1] = item.line
    end
    table.sort(ret)
    return ret
  end
  local function search(text)
    picker.input.filter.search = text
    picker:find({ refresh = false })
    wait()
    return lines()
  end
  local input_win
  local input_buf
  local function has_keymap(mode, lhs)
    for _, map in ipairs(vim.api.nvim_buf_get_keymap(input_buf, mode)) do
      if map.lhs == lhs then
        return true
      end
    end
    return false
  end
  local function title_chunks()
    return vim.api.nvim_win_get_config(input_win).title
  end
  local function toolbar_regions()
    local config = vim.api.nvim_win_get_config(input_win)
    return project_search.toolbar_regions(
      config.title,
      vim.api.nvim_win_get_width(input_win),
      picker._project_search_toolbar
    )
  end
  local function toolbar_region(action)
    for _, region in ipairs(toolbar_regions()) do
      if region.action == action then
        return region
      end
    end
    error("missing toolbar region: " .. action)
  end
  local function click(action, key)
    local region = toolbar_region(action)
    return project_search.handle_mouse(picker, key or "<LeftMouse>", {
      winid = input_win,
      winrow = 1,
      wincol = region.start_col,
    })
  end

  wait()
  input_win = picker.input.win.win
  input_buf = picker.input.win.buf
  for _, mode in ipairs({ "i", "n" }) do
    for _, lhs in ipairs({ "<LeftMouse>", "<2-LeftMouse>", "<3-LeftMouse>", "<4-LeftMouse>" }) do
      assert(has_keymap(mode, lhs), ("missing %s mapping in %s mode"):format(lhs, mode))
    end
  end
  local config = vim.api.nvim_win_get_config(input_win)
  assert(config.title_pos == "center", "the toolbar title should be centered")
  local initial_title = {}
  for _, chunk in ipairs(config.title) do
    initial_title[#initial_title + 1] = chunk[1]
  end
  assert(vim.deep_equal({
    " ",
    "Find in Files",
    "\194\160[.* Regex]",
    "\194\160[Aa Case]",
    "\194\160[W Word]",
    "\194\160[Mask: All files]",
    " ",
  }, initial_title), "the initial toolbar should show all full labels")

  local late = search("提交人")
  assert(#late == 1 and late[1]:find("findUser(提交人);", 1, true), "rg must retain matches beyond 500 bytes")
  local result = picker:current()
  local snippet, marks = picker.list:format(result)
  assert(snippet:find("findUser(提交人);", 1, true), "a late match should be visible with its context")
  assert(vim.iter(marks):any(function(mark)
    return mark.hl_group == "SnacksPickerSearch" and snippet:sub(mark.col + 1, mark.end_col) == "提交人"
  end), "the clipped snippet should highlight the exact Chinese match")
  picker.preview:show(picker, { force = true })
  assert(vim.api.nvim_buf_get_lines(picker.preview.win.buf, 5, 6, false)[1] == late[1],
    "the preview should keep the original long line")
  assert(vim.deep_equal(result.pos, vim.api.nvim_win_get_cursor(picker.preview.win.win)),
    "the preview should use the original byte column")

  local all = {
    " mail_job leading",
    "MAIL_JOB_ID",
    "MAIL_JOB表配置的名称",
    "SELECT * FROM MAIL_JOB WHERE id = 1",
    "mail_job = something",
  }
  assert(vim.deep_equal(all, search("mail_job")), "literal search without trailing space should match all occurrences")
  assert(vim.deep_equal({
    " mail_job leading",
    "SELECT * FROM MAIL_JOB WHERE id = 1",
    "mail_job = something",
  }, search("mail_job ")), "literal search must keep the trailing space")
  assert(vim.deep_equal(all, search("mail_job")), "removing the trailing space should rerun the finder")
  assert(vim.deep_equal({
    " mail_job leading",
    "SELECT * FROM MAIL_JOB WHERE id = 1",
  }, search(" mail_job")), "leading spaces should be part of the literal search")

  search("mail_job ")
  picker:action("project_search_regex")
  wait()
  assert(picker.opts.regex, "regex toggle should enable regex mode")
  assert(vim.deep_equal({
    " mail_job leading",
    "SELECT * FROM MAIL_JOB WHERE id = 1",
    "mail_job = something",
  }, lines()), "toggling regex should preserve the trailing space")
  picker:action("project_search_regex")
  wait()
  assert(not picker.opts.regex, "regex toggle should disable regex mode")
  assert(vim.deep_equal({
    " mail_job leading",
    "SELECT * FROM MAIL_JOB WHERE id = 1",
    "mail_job = something",
  }, lines()), "toggling back to literal mode should preserve the trailing space")

  local matched = vim.tbl_filter(function(item) return item.line == "mail_job = something" end, picker:items())[1]
  assert(matched and #matched.positions == #"mail_job ", "highlight positions should include the trailing space")

  local regex_before = picker.opts.regex
  assert(click("project_search_regex") == "", "clicking regex should consume the mouse event")
  vim.wait(5000, function()
    return picker.opts.regex ~= regex_before and not picker:is_active()
  end, 20)
  assert(picker.opts.regex, "clicking regex should enable regex mode")
  assert(vim.deep_equal({
    " mail_job leading",
    "SELECT * FROM MAIL_JOB WHERE id = 1",
    "mail_job = something",
  }, lines()), "mouse regex toggle should preserve the trailing space")
  assert(click("project_search_regex") == "", "clicking regex again should consume the mouse event")
  vim.wait(5000, function()
    return not picker.opts.regex and not picker:is_active()
  end, 20)

  assert(vim.deep_equal(all, search("mail_job")), "plain search should return to all matches")
  assert(click("project_search_case") == "", "clicking case should consume the mouse event")
  vim.wait(5000, function()
    return picker.opts.case_sensitive and not picker:is_active()
  end, 20)
  assert(vim.deep_equal({
    " mail_job leading",
    "mail_job = something",
  }, lines()), "mouse case toggle should make the search case-sensitive")
  assert(click("project_search_case") == "", "clicking case again should consume the mouse event")
  vim.wait(5000, function()
    return not picker.opts.case_sensitive and not picker:is_active()
  end, 20)
  assert(vim.deep_equal(all, lines()), "disabling case sensitivity should restore all matches")

  assert(click("project_search_word") == "", "clicking word should consume the mouse event")
  vim.wait(5000, function()
    return picker.opts.whole_word and not picker:is_active()
  end, 20)
  assert(vim.deep_equal({
    " mail_job leading",
    "SELECT * FROM MAIL_JOB WHERE id = 1",
    "mail_job = something",
  }, lines()), "mouse word toggle should enable whole-word matching")
  assert(click("project_search_word") == "", "clicking word again should consume the mouse event")
  vim.wait(5000, function()
    return not picker.opts.whole_word and not picker:is_active()
  end, 20)
  assert(vim.deep_equal(all, lines()), "disabling whole-word matching should restore all matches")

  local double_region = toolbar_region("project_search_case")
  assert(project_search.handle_mouse(picker, "<2-LeftMouse>", {
      winid = input_win,
      winrow = 1,
      wincol = double_region.start_col,
    }) == "", "double-clicking a toolbar option should be consumed")
  vim.wait(50, function() return false end, 5)
  assert(not picker.opts.case_sensitive, "a double-click event should not toggle the option by itself")
  assert(click("project_search_case") == "", "first click of a double click should toggle once")
  vim.wait(5000, function()
    return picker.opts.case_sensitive and not picker:is_active()
  end, 20)
  assert(click("project_search_case", "<2-LeftMouse>") == "", "second click of a double click should be consumed")
  vim.wait(50, function() return false end, 5)
  assert(picker.opts.case_sensitive, "the second click of a double click should not toggle twice")
  assert(click("project_search_case", "<4-LeftMouse>") == "", "higher multi-clicks should be consumed")
  vim.wait(50, function() return false end, 5)
  assert(picker.opts.case_sensitive, "higher multi-clicks should not toggle the option")
  assert(click("project_search_case") == "", "clicking case should disable it again")
  vim.wait(5000, function()
    return not picker.opts.case_sensitive and not picker:is_active()
  end, 20)

  local regex_region = toolbar_region("project_search_regex")
  assert(project_search.handle_mouse(picker, "<LeftMouse>", {
    winid = input_win,
    winrow = 2,
    wincol = 1,
  }) == "<LeftMouse>", "clicking the input text row should pass through to the buffer")
  assert(project_search.handle_mouse(picker, "<4-LeftMouse>", {
    winid = input_win,
    winrow = 2,
    wincol = 1,
  }) == "<4-LeftMouse>", "multi-clicks in the input text row should pass through")
  assert(project_search.handle_mouse(picker, "<LeftMouse>", {
    winid = input_win,
    winrow = 1,
    wincol = regex_region.start_col - 2,
  }) == "<LeftMouse>", "clicking the non-interactive title should pass through")
  assert(not picker.opts.regex, "pass-through clicks should not toggle options")

  local original_ui_input = vim.ui.input
  local input_default
  vim.ui.input = function(opts, callback)
    input_default = opts.default
    callback("*.java")
  end
  local mask_ok, mask_err = pcall(function()
    assert(click("project_search_mask") == "", "clicking mask should consume the mouse event")
    vim.wait(5000, function()
      return #picker.opts._project_search_state.masks == 1 and not picker:is_active()
    end, 20)
    assert(vim.deep_equal({ "*.java" }, picker.opts.glob), "the mask prompt should update picker globs")
    assert(vim.deep_equal({ "*.java" }, picker.opts._project_search_state.masks), "the mask should persist in state")
    assert(input_default == "", "the mask prompt should start with the existing masks")
    assert(vim.api.nvim_get_current_win() == input_win, "closing the mask prompt should restore input focus")
    vim.ui.input = function(opts, callback)
      input_default = opts.default
      callback(nil)
    end
    assert(click("project_search_mask") == "", "clicking mask again should consume the mouse event")
    vim.wait(100, function() return false end, 10)
    assert(input_default == "*.java", "the mask prompt should show the current mask")
    assert(vim.deep_equal({ "*.java" }, picker.opts.glob), "canceling the mask prompt should keep the mask")
    assert(vim.api.nvim_get_current_win() == input_win, "canceling the mask prompt should restore input focus")
  end)
  vim.ui.input = original_ui_input
  assert(mask_ok, mask_err)

  vim.o.columns = 35
  vim.api.nvim_exec_autocmds("VimResized", { modeline = false })
  vim.wait(5000, function()
    return picker._project_search_toolbar and picker._project_search_toolbar.width <= 26
      and not picker._project_search_toolbar.has_prefix
  end, 20)
  assert(not picker._project_search_toolbar.has_prefix, "resizing narrow should switch to the compact toolbar")
  local compact_regex = toolbar_region("project_search_regex")
  local before_compact_regex = picker.opts.regex
  assert(project_search.handle_mouse(picker, "<LeftMouse>", {
    winid = input_win,
    winrow = 1,
    wincol = compact_regex.start_col,
  }) == "", "the compact toolbar should remain clickable after resize")
  vim.wait(5000, function()
    return picker.opts.regex ~= before_compact_regex and not picker:is_active()
  end, 20)
  assert(picker.opts.regex ~= before_compact_regex, "clicking the compact regex chip should toggle regex mode")
  assert(vim.deep_equal({
    " ",
    "\194\160[.*]",
    "\194\160[Aa]",
    "\194\160[W]",
    "\194\160[Mask]",
    " ",
  }, (function()
    local chunks = {}
    for _, chunk in ipairs(title_chunks()) do
      chunks[#chunks + 1] = chunk[1]
    end
    return chunks
  end)()), "the resized toolbar should show compact labels without the title")
  search("提交人")
  picker.preview:show(picker, { force = true })
  vim.cmd.redraw()
  local win = picker.preview.win.win
  local info = vim.fn.getwininfo(win)[1]
  local screen = vim.fn.screenpos(win, result.pos[1], result.pos[2] + 1)
  assert(screen.row >= info.winrow and screen.row < info.winrow + info.height,
    "when the line wraps beyond the preview height, the match should stay on screen")
  picker:close()
end, debug.traceback)

vim.fn.delete(dir, "rf")
if not ok then
  print(err)
  vim.cmd("cquit")
else
  print("project-search-picker-tests: ok")
end
