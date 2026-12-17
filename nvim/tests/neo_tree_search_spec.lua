local original_cwd = vim.fn.getcwd()
local temporary = vim.fn.tempname()
vim.fn.mkdir(temporary .. "/2026/子目录", "p")
local root = assert(vim.uv.fs_realpath(temporary))
local folder = root .. "/2026"
local target = folder .. "/计划 [1].properties"
vim.fn.writefile({ [=[target=\u4E2D\u6587]=] }, target)
vim.fn.writefile({ "sibling=中文" }, folder .. "/计划 1.properties")
vim.fn.writefile({ "nested=中文" }, folder .. "/子目录/notes.txt")
vim.fn.writefile({ "outside=中文" }, root .. "/outside.txt")

local ok, err = xpcall(function()
  vim.api.nvim_set_current_dir(root)
  vim.cmd.edit(root .. "/outside.txt")
  local editor = vim.api.nvim_get_current_win()
  require("neo-tree.command").execute({ source = "filesystem", action = "focus", dir = root, reveal_file = target })
  local manager = require("neo-tree.sources.manager")
  local state
  assert(vim.wait(5000, function()
    state = manager.get_state_for_window()
    return state and state.tree and state.tree:get_node(target)
  end, 20), "Neo-tree did not reveal the test file")

  local function results(picker, expected)
    assert(vim.wait(5000, function() return not picker:is_active() end, 20), "search did not finish")
    local lines = {}
    for _, item in ipairs(picker:items()) do
      lines[#lines + 1] = item.line
    end
    table.sort(lines)
    assert(vim.deep_equal(expected, lines), "unexpected results: " .. vim.inspect(lines))
    assert(vim.fn.getcwd() == root, "search should keep the project working directory")
  end

  local function search(keys, path, scope)
    if path then
      assert(require("neo-tree.ui.renderer").focus_node(state, path), "could not focus " .. path)
      assert(state.tree:get_node().path == path, "wrong Neo-tree node")
    end
    vim.api.nvim_feedkeys(vim.keycode(keys), "mx", false)
    local picker
    assert(vim.wait(3000, function()
      picker = Snacks.picker.get({ source = "grep" })[1]
      return picker and picker.shown
    end, 20), "shortcut did not open project search")
    if path then
      assert(vim.deep_equal(picker.opts.dirs, { path }), "only the selected path should reach grep")
      local title = vim.api.nvim_win_get_config(picker.list.win.win).title
      assert(title[3][1]:find("[" .. scope .. "]", 1, true), "missing search scope in Results")
    else
      assert(not picker.opts.dirs and not picker.opts._project_search_scope, "tree scope leaked into the editor")
    end
    picker.input:set("", "中文")
    picker:find()
    return picker
  end

  local function cancel(picker)
    vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "mx", false)
    assert(vim.wait(3000, function()
      return picker.closed and vim.api.nvim_get_current_win() == state.winid
    end, 20), "Esc should return to the tree")
    assert(state.tree:get_node().path == picker.opts.dirs[1], "cancel should keep the current node")
  end

  local function mask(picker, value)
    local input = vim.ui.input
    vim.ui.input = function(_, confirm) confirm(value) end
    picker:action("project_search_mask")
    vim.ui.input = input
  end

  local directory = search("<D-S-F>", folder, "2026/")
  results(directory, { "nested=中文", "sibling=中文", "target=中文" })
  mask(directory, "*.txt")
  results(directory, { "nested=中文" })
  directory:action("project_search_regex")
  results(directory, { "nested=中文" })
  cancel(directory)

  local visual = search("V<D-S-F>", target, "2026/计划 [1].properties")
  assert(vim.deep_equal(visual.opts.glob, { "*.txt" }), "search options should stay project-scoped")
  results(visual, { "target=中文" })
  cancel(visual)

  local alias = search("<leader>fs", folder, "2026/")
  results(alias, { "nested=中文" })
  mask(alias, "")
  results(alias, { "nested=中文", "sibling=中文", "target=中文" })
  cancel(alias)

  local file = search("<D-S-F>", target, "2026/计划 [1].properties")
  results(file, { "target=中文" })
  file:action("confirm")
  assert(vim.wait(3000, function()
    return vim.api.nvim_get_current_win() == editor and vim.api.nvim_buf_get_name(0) == target
  end, 20), "confirm should open the exact file in the editor")
  assert(vim.api.nvim_win_is_valid(state.winid), "confirm should leave Neo-tree open")
  assert(vim.deep_equal(vim.api.nvim_win_get_cursor(editor), { 1, #"target=" }), "incorrect match position")

  local project = search("<D-S-F>")
  results(project, { "nested=中文", "outside=中文", "sibling=中文", "target=中文" })
  project:close()
end, debug.traceback)

vim.api.nvim_set_current_dir(original_cwd)
vim.fn.delete(temporary, "rf")
if not ok then
  print(err)
  vim.cmd("cquit")
end
print("neo-tree-search-tests: ok")
vim.cmd("qa!")
