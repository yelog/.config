local config_root = vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:gsub("^@", "")))
vim.opt.rtp:prepend(config_root)
vim.opt.rtp:append(vim.fn.stdpath("data") .. "/lazy/snacks.nvim")
_G.Snacks = require("snacks")

local references = require("custom.lsp_references")

vim.o.columns = 80
vim.o.lines = 24
local list_win = vim.api.nvim_get_current_win()
local long_path = "moss-service-common/moss-service-common-server/src/main/java/com/lenovo/moss/service/common/server/controller/SysRoleController.java"
local formatted_item = {
  file = "/repo/" .. long_path,
  path = long_path,
  text = long_path,
  line = "public ResultData<Object> changeRoleUser(vo) {",
  pos = { 147, 26 },
  end_pos = { 147, 40 },
  idx = 1,
  score = 100,
}
local fake_picker = {
  opts = {
    icons = {
      files = { enabled = false },
      ui = { selected = "● ", unselected = "○ " },
    },
    formatters = {
      file = { icon_width = 2 },
      selected = { show_always = false },
    },
  },
  matcher = require("snacks.picker.core.matcher").new(),
  list = { win = { win = list_win }, selected = {} },
}
references.install_matcher(fake_picker)
fake_picker.matcher:init("SysRole")

local function hits(text, marks, group)
  local chunks = {}
  for _, mark in ipairs(marks) do
    if mark.hl_group == group then
      chunks[#chunks + 1] = text:sub(mark.col + 1, mark.end_col)
    end
  end
  return table.concat(chunks)
end

local formatted = references.format(formatted_item, fake_picker)
local formatted_text, formatted_marks = Snacks.picker.highlight.to_text(formatted)
local available_width = vim.api.nvim_win_get_width(list_win) - 1
assert(vim.startswith(formatted_text, "SysRoleController.java "),
  "usage rows should show the filename first")
assert(not formatted_text:find("/repo/", 1, true), "usage rows should show the project-relative path")
assert(formatted_text:find("changeRole", 1, true), "the source should follow the filename")
assert(vim.api.nvim_strwidth(formatted_text) <= available_width - #"  147 " - 1,
  "the code should leave a gap of two cells before the right-aligned line number")

local right_align
local path_match = false
for _, mark in ipairs(formatted_marks) do
  if mark.virt_text_pos == "right_align" then
    right_align = mark
  elseif mark.hl_group == "SnacksPickerMatch" and mark.col < #"SysRoleController.java" then
    path_match = true
  end
end
assert(right_align and right_align.virt_text[1][1] == "  147 "
  and right_align.virt_text[1][2] == "SnacksPickerComment",
  "usage rows should pin the line number to the right edge")
assert(path_match, "path matches should reuse the file search highlight")

fake_picker.matcher:init("")
local function code_row(item)
  local text, marks = Snacks.picker.highlight.to_text(references.format(item, fake_picker))
  for _, mark in ipairs(marks) do
    if mark.hl_group == "SnacksPickerDesc" then
      return vim.api.nvim_strwidth(text:sub(1, mark.col)), hits(text, marks, "SnacksPickerSearch")
    end
  end
  error("missing code column: " .. text)
end
local column, reference = code_row(formatted_item)
assert(reference == "changeRoleUser", "an empty search should highlight the original reference range")
local short = vim.deepcopy(formatted_item)
short.path = "模块/工具.java"
short.line = "    服务.调用方法();"
short.pos, short.end_pos = { 12, #"    服务." }, { 12, #"    服务.调用方法" }
local short_column, unicode = code_row(short)
assert(column == short_column, "the code column should align after filenames of different cell widths")
assert(unicode == "调用方法", "source ranges should preserve UTF-8 byte offsets after removing indentation")

local same_name = {}
for _, module in ipairs({ "core", "auth" }) do
  same_name[#same_name + 1] = {
    file = "/repo/framework/moss-" .. module .. "/src/AccountService.java",
    line = "return findUser(id);", pos = { 2, 7 }, end_pos = { 2, 15 },
  }
end
references.finder({ items = same_name }, {
  picker = fake_picker,
  filter = { filter = function(_, items) return items end },
  cwd = function() return "/repo" end,
})
for i, hint in ipairs({ "core", "auth" }) do
  local text = Snacks.picker.highlight.to_text(references.format(same_name[i], fake_picker))
  assert(text:find(hint, 1, true), "distinguish the modules of otherwise identical references")
  assert(code_row(same_name[i]) == column, "a module hint should not move the code column")
end

local no_code = vim.deepcopy(formatted_item)
no_code.line = "  "
local path_only = Snacks.picker.highlight.to_text(references.format(no_code, fake_picker))
assert(path_only:find("moss-service-common", 1, true) and path_only:find("…", 1, true)
    and path_only:find("controller", 1, true) and not path_only:find("/repo/", 1, true),
  "a blank source should fall back to the compact project-relative directory")

local no_line = vim.deepcopy(formatted_item)
no_line.pos = nil
local _, no_line_marks = Snacks.picker.highlight.to_text(references.format(no_line, fake_picker))
for _, mark in ipairs(no_line_marks) do
  assert(mark.virt_text_pos ~= "right_align", "items without a line should not reserve a line gutter")
end

local original_icon = Snacks.util.icon
Snacks.util.icon = function()
  return "II", "Special"
end
fake_picker.opts.icons.files.enabled = true
local icon_text = Snacks.picker.highlight.to_text(references.format(formatted_item, fake_picker))
local narrow_win = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false, {
  relative = "editor", row = 0, col = 0, width = 39, height = 2, style = "minimal",
})
fake_picker.list.win.win = narrow_win
local short_col, call = code_row(same_name[1])
assert(short_col == code_row(short) and call == "findUser", "omit module hints before squeezing the code")
fake_picker.matcher:init("AccountService")
local narrow, narrow_marks = Snacks.picker.highlight.to_text(references.format(same_name[1], fake_picker))
assert(hits(narrow, narrow_marks, "SnacksPickerMatch") == "AccountService",
  "a long filename match should borrow space from the code column")
assert(vim.api.nvim_strwidth(narrow) <= 39 - 1 - 1 - #"    2 ", "keep the line number clear in narrow windows")
fake_picker.list.win.win = list_win
vim.api.nvim_win_close(narrow_win, true)
Snacks.util.icon = original_icon
assert(vim.startswith(icon_text, "  SysRoleController.java "),
  "usage rows should keep the file icon aligned before the filename")
assert(vim.api.nvim_strwidth(icon_text) <= available_width - #"  147 " - 1,
  "the icon width should be included in row truncation")
fake_picker.opts.icons.files.enabled = false

local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, "p")
local root = vim.uv.fs_realpath(tmp) .. "/project"
local role_rel = long_path
local user_rel = role_rel:gsub("SysRoleController", "SysUserController")
local other_rel = "moss-gateway/src/main/java/com/lenovo/moss/gateway/Other.java"
local role_file = root .. "/" .. role_rel
local user_file = root .. "/" .. user_rel
local other_file = root .. "/" .. other_rel

for _, path in ipairs({ role_file, user_file, other_file }) do
  vim.fn.mkdir(vim.fs.dirname(path), "p")
end
local role_lines = {}
for index = 1, 160 do
  role_lines[index] = index == 147 and "public ResultData<Object> changeRoleUser(vo) {" or ("line " .. index)
end
vim.fn.writefile(role_lines, role_file)
local user_lines = {}
local long_prefix = string.rep("service.", 530)
for index = 1, 30 do
  user_lines[index] = index == 12 and (long_prefix .. "sysRoleService.changeRoleUser(vo);") or ("line " .. index)
end
vim.fn.writefile(user_lines, user_file)
local other_lines = {}
for index = 1, 10 do
  other_lines[index] = index == 3 and "void unrelated() {}" or ("line " .. index)
end
vim.fn.writefile(other_lines, other_file)

local lsp_source = require("snacks.picker.source.lsp")
local original_references = lsp_source.references
local captured
local stub_items = {
  {
    file = role_file,
    text = role_file .. " public ResultData<Object> changeRoleUser(vo) {",
    line = "public ResultData<Object> changeRoleUser(vo) {",
    pos = { 147, 8 },
    end_pos = { 147, 40 },
  },
  {
    file = user_file,
    text = user_file .. " " .. user_lines[12],
    line = user_lines[12],
    pos = { 12, #long_prefix + #"sysRoleService." },
    end_pos = { 12, #long_prefix + #"sysRoleService.changeRoleUser" },
  },
  {
    file = other_file,
    text = other_file .. " void unrelated() {}",
    line = "void unrelated() {}",
    pos = { 3, 4 },
  },
}
lsp_source.references = function(opts, ctx)
  captured = opts
  return function(emit)
    for _, item in ipairs(stub_items) do
      emit(vim.deepcopy(item))
    end
  end
end

local picker = references.open({ cwd = root })
assert(picker, "usage picker should open")
assert(vim.wait(3000, function()
  return picker.shown and not picker:is_active()
end), "usage picker did not settle")
assert(captured.include_declaration == false, "usage search should exclude declarations")
assert(captured.include_current == true, "usage search should keep the current location")
assert(captured.auto_confirm == true, "single usage results should auto-confirm")
assert(captured.previewers.file.max_line_length == require("custom.picker_snippet").max_line_length,
  "late references should use the same preview line limit as project search")
assert(captured.jump.tagstack == true and captured.jump.reuse_win == true,
  "usage jumps should preserve the tag stack and reuse existing windows")
assert(captured.format == references.format and captured.finder == references.finder,
  "usage search should use the custom formatter and finder")
assert(type(captured.on_show) == "function", "usage search should attach Git highlighting")

local rendered_right_align = false
for _, extmark in ipairs(vim.api.nvim_buf_get_extmarks(picker.list.win.buf, -1, 0, -1, { details = true })) do
  local details = extmark[4]
  if details.virt_text_pos == "right_align" then
    for _, chunk in ipairs(details.virt_text or {}) do
      if type(chunk[1]) == "string" and chunk[1]:find("147", 1, true) then
        rendered_right_align = true
      end
    end
  end
end
assert(rendered_right_align, "the list buffer should pin rendered line numbers to the right edge")

local function sorted(values)
  local ret = vim.deepcopy(values)
  table.sort(ret)
  return ret
end

local function results(pattern)
  picker.input:set(pattern)
  picker:find({ refresh = false })
  assert(vim.wait(3000, function()
    return picker.shown and not picker:is_active()
  end), "usage matcher did not settle for: " .. pattern)
  return sorted(vim.tbl_map(function(item)
    return item.path
  end, picker:items()))
end

assert(vim.deep_equal(results("controller/SysRole"), { role_rel }),
  "path queries should not fuzzy-match across the path and code fields")
assert(vim.deep_equal(results("sysRoleService"), { user_rel }),
  "queries should still match code content")
picker.preview:show(picker, { force = true })
assert(vim.api.nvim_buf_get_lines(picker.preview.win.buf, 11, 12, false)[1] == user_lines[12],
  "the preview should include an LSP reference beyond the usual line limit")
assert(vim.deep_equal(results("changeRoleUser"), sorted({ role_rel, user_rel })),
  "code queries should match every reference containing the symbol")
assert(vim.deep_equal(results("moss-service-common"), sorted({ role_rel, user_rel })),
  "directory queries should match the displayed relative path")
assert(vim.deep_equal(results("SysUserController changeRoleUser"), { user_rel }),
  "space-separated terms should combine path and code matches")
local mixed, mixed_marks = picker.list:format(picker:items()[1])
assert(hits(mixed, mixed_marks, "SnacksPickerMatch"):find("SysUserController", 1, true)
    and hits(mixed, mixed_marks, "SnacksPickerSearch"):find("changeRoleUser", 1, true),
  "a mixed query should highlight both the filename and the code")
assert(vim.deep_equal(results("path:server line:changeRoleUser"), sorted({ role_rel, user_rel })))
local fields, field_marks = picker.list:format(picker:items()[1])
assert(hits(fields, field_marks, "SnacksPickerMatch"):find("server", 1, true)
    and hits(fields, field_marks, "SnacksPickerSearch"):find("changeRoleUser", 1, true),
  "field filters should preserve both the matching directory and the call")
assert(vim.deep_equal(results("moss-gateway"), { other_rel }),
  "directory-only queries should match outside the current file's module")
assert(vim.deep_equal(results("unrelated"), { other_rel }),
  "code-only queries should match non-path text")

assert(vim.deep_equal(results("controller/SysRole"), { role_rel }))
local list_text, list_marks = picker.list:format(picker:items()[1])
local filename_at = assert(list_text:find("SysRoleController.java ", 1, true),
  "rendered usage rows should show the filename")
local directory_at = assert(list_text:find("controller", 1, true),
  "rendered usage rows should show the matched part of the relative directory path")
assert(filename_at < directory_at, "rendered usage rows should keep the filename before the path")
local rendered_line
local rendered_match = false
for _, mark in ipairs(list_marks) do
  if mark.virt_text_pos == "right_align" then
    rendered_line = mark.virt_text[1][1]
  elseif mark.hl_group == "SnacksPickerMatch" then
    rendered_match = true
  end
end
assert(rendered_line and rendered_line:find("147", 1, true),
  "rendered usage rows should pin the line number on the right")
assert(rendered_match, "rendered usage rows should highlight path matches")

picker:action("confirm")
assert(vim.wait(3000, function()
  return vim.api.nvim_buf_get_name(0) == role_file
end), "confirming a usage should jump to its file")
assert(vim.api.nvim_win_get_cursor(0)[1] == 147, "confirming a usage should jump to its line")
assert(vim.api.nvim_win_get_cursor(0)[2] == 8, "confirming a usage should jump to its column")

assert(vim.wait(1000, function()
  return #Snacks.picker.get({ source = "lsp_references" }) == 0
end), "usage picker should close after jumping")
lsp_source.references = function(_, ctx)
  return function(emit)
    emit(vim.deepcopy(stub_items[3]))
  end
end
references.open({ cwd = root })
assert(vim.wait(3000, function()
  return vim.api.nvim_buf_get_name(0) == other_file
end), "a single usage result should auto-confirm and jump")
assert(vim.api.nvim_win_get_cursor(0)[1] == 3, "auto-confirmed usage should jump to its line")
lsp_source.references = original_references

local calls = {}
local mybatis_handled, i18n_handled = true, true
package.loaded["custom.mybatis_navigation"] = {
  usages = function()
    calls[#calls + 1] = "mybatis"
    return mybatis_handled
  end,
}
package.loaded["i18n"] = {
  i18n_key_usages = function()
    calls[#calls + 1] = "i18n"
    return i18n_handled
  end,
}
package.loaded["custom.lsp_references"] = {
  open = function()
    calls[#calls + 1] = "lsp"
  end,
}
package.loaded["fzf-lua"] = {
  lsp_references = function()
    error("gu should not call fzf-lua")
  end,
}
package.loaded["Comment.api"] = {}
require("key-map")
local gu = assert(vim.fn.maparg("gu", "n", false, true).callback, "gu should have a callback")

gu()
assert(vim.deep_equal(calls, { "mybatis" }), "gu should stop after MyBatis handles usages")
mybatis_handled = false
calls = {}
gu()
assert(vim.deep_equal(calls, { "mybatis", "i18n" }), "gu should stop after i18n handles usages")
i18n_handled = false
calls = {}
gu()
assert(vim.deep_equal(calls, { "mybatis", "i18n", "lsp" }), "gu should fall back to the Snacks usage picker")

vim.fn.delete(tmp, "rf")
print("lsp-references-tests: ok")
