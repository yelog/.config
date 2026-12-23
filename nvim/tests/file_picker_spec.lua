local config_root = vim.fn.getcwd()
vim.opt.rtp:append(config_root)
vim.opt.rtp:append(vim.fn.stdpath("data") .. "/lazy/snacks.nvim")

local matcher = require("snacks.picker.core.matcher").new()
package.loaded["custom.picker_git"] = {
  highlight = function(item, picker)
    return picker.highlights and picker.highlights[item.file]
  end,
}
local file_picker = require("custom.file_picker")

matcher:init("gateway/pom.xml")
local path = "moss-gateway/pom.xml"
local mapped = file_picker.highlight_positions("gateway/pom.xml", path)
local display = "pom.xml moss-gateway"

local highlighted = {}
for _, pos in ipairs(mapped) do
  highlighted[#highlighted + 1] = display:sub(pos, pos)
end

assert(table.concat(highlighted):find("pom.xml", 1, true), "filename match should be highlighted on the left")
assert(table.concat(highlighted):find("gateway", 1, true), "directory match should be highlighted on the right")
assert(not display:find("moss%-gateway/pom%.xml"), "directory display must not repeat the filename")

local application_path = "moss-gateway/src/main/java/com/lenovo/moss/gateway/MossGatewayApplication.java"
local application_display = "MossGatewayApplication.java moss-gateway/src/main/java/com/lenovo/moss/gateway"
local application_positions = file_picker.highlight_positions("gateway/appli", application_path)
local application_highlight = {}
for index, pos in ipairs(application_positions) do
  application_highlight[#application_highlight + 1] = application_display:sub(pos, pos)
  if index <= #"gateway" then
    assert(pos > #"MossGatewayApplication.java", "segments before slash should only highlight the directory")
  else
    assert(pos <= #"MossGatewayApplication.java", "the last segment should prefer the filename")
  end
end
assert(table.concat(application_highlight):lower() == "gatewayappli",
  "path and filename query segments should highlight their scoped regions")

local filename_only = file_picker.highlight_positions("appli", application_path)
for _, pos in ipairs(filename_only) do
  assert(pos <= #"MossGatewayApplication.java", "queries without slash should prefer the filename")
end

local nested = file_picker.highlight_positions("src/main/java/appli", application_path)
local nested_highlight = {}
for _, pos in ipairs(nested) do
  nested_highlight[#nested_highlight + 1] = application_display:sub(pos, pos)
end
assert(table.concat(nested_highlight):lower() == "srcmainjavaappli",
  "multi-level directory segments should remain scoped to the path")

_G.Snacks = require("snacks")

local function assert_format(icon_enabled, icon_width, git_hl)
  local original_icon = Snacks.util.icon
  Snacks.util.icon = function() return string.rep("I", icon_width), "Special" end
  local formatted = file_picker.format({ text = path, file = path, idx = 1, score = 0 }, {
    highlights = { [path] = git_hl },
    matcher = matcher,
    opts = {
      icons = { files = { enabled = icon_enabled } },
      formatters = { file = { icon_width = icon_width } },
    },
  })
  Snacks.util.icon = original_icon

  local text, extmarks = Snacks.picker.highlight.to_text(formatted)
  local prefix = icon_enabled and string.rep(" ", icon_width) or ""
  assert(text == prefix .. display, "formatter should render filename first without repeating it in the directory")

  local actual, groups = {}, {}
  for _, mark in ipairs(extmarks) do
    if mark.hl_group == "SnacksPickerMatch" then
      actual[#actual + 1] = mark.col
    elseif mark.end_col then
      groups[text:sub(mark.col + 1, mark.end_col)] = mark.hl_group
    end
  end
  assert(groups["pom.xml"] == (git_hl or "SnacksPickerFile"), "filename should use Git or the default file color")
  assert(groups["moss-gateway"] == "SnacksPickerDir", "directory should keep its own color")
  local expected = vim.tbl_map(function(pos) return pos - 1 + #prefix end, mapped)
  assert(vim.deep_equal(actual, expected), "match highlights should account for the rendered icon width")
end

assert_format(false, 0)
assert_format(true, 2, "IgitHunkChange")
assert_format(true, 4, "IgitHunkAdd")

local list_win = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false, {
  relative = "editor", row = 0, col = 0, width = 68, height = 2, style = "minimal",
})
local layout_picker = {
  list = { win = { win = list_win }, selected = {} },
  matcher = {},
  opts = {
    icons = { files = { enabled = true }, ui = { selected = "● ", unselected = "○ " } },
    formatters = { file = { icon_width = 2 } },
  },
}
local original_icon = Snacks.util.icon
Snacks.util.icon = function() return "I", "Special" end
local function render(file, query, width)
  vim.api.nvim_win_set_width(list_win, width)
  layout_picker.matcher.pattern = query
  local item = { text = file, file = file }
  local text, marks = Snacks.picker.highlight.to_text(file_picker.format(item, layout_picker))
  assert(item.file == file and item.text == file, "elision must only affect the display")
  local prefix = #layout_picker.list.selected > 0 and 2 or 1
  assert(vim.api.nvim_strwidth(text) <= width - prefix - 1, "row overflows the list: " .. text)
  local column, matched = nil, {}
  for _, mark in ipairs(marks) do
    if mark.hl_group == "SnacksPickerMatch" then
      matched[#matched + 1] = text:sub(mark.col + 1, mark.end_col)
    elseif mark.hl_group == "SnacksPickerDir" then
      column = vim.api.nvim_strwidth(text:sub(1, mark.col))
    end
  end
  return text, table.concat(matched), column
end

local module_dir = "moss-framework/moss-framework-core/src/main/java/com/example/framework/core/dto/"
local dto, dto_match, dto_col = render(module_dir .. "UserDTO.java", "User", 68)
local _, _, type_col = render(module_dir .. "UserType.java", "User", 68)
assert(dto_col and dto_col == type_col, "short filenames should align their directory columns")
assert(dto:find("moss-framework-core/…/core/dto", 1, true), "keep the module and the nearest parents")
assert(dto_match == "User", "the file match should follow the virtual icon")

layout_picker.list.selected = { {} }
local long = "框架/数据模块/src/main/java/试验/数据核心/framework/entity/用户DTO.java"
local unicode, hit = render(long, "核心/用户", 54)
assert(unicode:find("数据模块/…/数据核心/…/entity", 1, true), "keep a hit inside the collapsed path")
assert(hit == "核心用户", "multibyte highlights should follow the padding and both ellipses")
local narrow, narrow_hit = render(long:gsub("用户DTO", "很长的文件名称用户DTO"), "核心/用户", 24)
assert(narrow:find("…", 1, true) and narrow_hit == "核心用户",
  "narrow lists should retain both a directory hit and a match near the end of a wide filename")
local _, multi_hit = render("auth/src/main/java/framework/auth/service/impl/CustomUserDetailsServiceImpl.java",
  "framework/auth/User", 42)
assert(multi_hit == "frameworkauthUser", "adjacent directory matches should fit alongside a long filename")
for width = 4, 45 do
  render(long, "用户", width)
end
Snacks.util.icon = original_icon
vim.api.nvim_win_close(list_win, true)

local exact = file_picker.filename_match_bonus("gateway/pom.xml", "moss-gateway/pom.xml")
local boundary = file_picker.filename_match_bonus("gateway/appli", "moss-gateway/MossGatewayApplication.java")
local substring = file_picker.filename_match_bonus("gateway/cati", "moss-gateway/MossGatewayApplication.java")
local fuzzy = file_picker.filename_match_bonus("gateway/appli", "moss-gateway/AlpineProcessLogicInterface.java")
local directory_only = file_picker.filename_match_bonus("gateway/appli", "moss-gateway/appli/Other.java")

assert(exact > boundary, "exact filename matches should rank above boundary substring matches")
assert(boundary > substring, "boundary substring matches should rank above ordinary substrings")
assert(substring > fuzzy, "continuous filename matches should rank above fuzzy filename matches")
assert(fuzzy > directory_only, "fuzzy filename matches should rank above directory-only matches")

local ranked = { score = 100, file = "moss-gateway/MossGatewayApplication.java" }
file_picker.on_match({ pattern = "gateway/appli" }, ranked)
assert(ranked.score == 100 + boundary, "on_match should add the current query's filename quality bonus")

local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp .. "/project/src", "p")
vim.env.XDG_DATA_HOME = tmp .. "/data"
local root = vim.uv.fs_realpath(tmp) .. "/project/"
for _, name in ipairs({ ".git", "current.txt", "src/recent.txt", "older.txt", "src/.unseen.txt", "../other.txt" }) do
  vim.fn.writefile({ "unseen" }, root .. name)
end
vim.v.oldfiles = {
  root .. "current.txt", root .. "src/recent.txt", root .. "../other.txt",
  root .. "missing.txt", root .. "older.txt", root .. "src/recent.txt",
}
package.loaded["Comment.api"] = {}
require("key-map")
vim.cmd.edit(vim.fn.fnameescape(root .. "current.txt"))
local function open_picker()
  vim.fn.maparg("<D-S-O>", "n", false, true).callback()
  return assert(Snacks.picker.get({ source = "files", tab = false })[1])
end

local picker = open_picker()
local function results(pattern)
  if pattern then
    picker.input:set(pattern)
    picker:find({ refresh = false })
  end
  assert(vim.wait(3000, function() return picker.shown and not picker:is_active() end), "file picker did not settle")
  return vim.tbl_map(function(item) return item.text end, picker:items())
end

local recent = { "src/recent.txt", "older.txt" }
assert(vim.deep_equal(results(), recent), "opening should show only existing project history in recent order")
assert(vim.deep_equal(results("unseen"), { "src/.unseen.txt" }), "typing should search even unvisited hidden files")
assert(vim.deep_equal(results("current"), { "current.txt" }), "normal search should include the current file")
assert(vim.deep_equal(results(""), recent), "clearing the query should restore the original recent files")
picker:close()

vim.v.oldfiles = { root .. "current.txt", root .. "missing.txt", root .. "../other.txt" }
picker = open_picker()
local project_files = { "current.txt", "older.txt", "src/.unseen.txt", "src/recent.txt" }
assert(vim.deep_equal(vim.fn.sort(results()), project_files), "no usable history should show all project files")
assert(vim.deep_equal(results("unseen"), { "src/.unseen.txt" }), "search should still filter the fallback list")
assert(vim.deep_equal(vim.fn.sort(results("")), project_files), "clearing should restore the fallback list")
picker:close()

vim.fn.writefile({ "backup" }, root .. "src/recent.txt.bak")
local project_root = root:gsub("/$", "")
local function scoped_results(scope, query)
  local scoped_picker = file_picker.open({
    cwd = project_root,
    query = query or "",
    context = { origin = "yazi", yazi_buffer = 0, scope = scope },
  })
  assert(scoped_picker, "scoped file picker should open")
  assert(vim.wait(3000, function()
    return scoped_picker.shown and not scoped_picker:is_active()
  end), "scoped file picker did not settle")
  local texts = vim.tbl_map(function(item) return item.text end, scoped_picker:items())
  table.sort(texts)
  return texts, scoped_picker
end

local file_items, scoped_picker = scoped_results(root .. "src/recent.txt")
assert(vim.deep_equal(file_items, { "src/recent.txt" }),
  "single-file scope should return only the exact focused file")
assert(Snacks.picker.util.path(scoped_picker:items()[1]) == vim.fs.normalize(root .. "src/recent.txt"),
  "single-file scope should keep the real path for opening")
scoped_picker:close()

local dir_items, scoped_dir_picker = scoped_results(root .. "src")
assert(vim.deep_equal(dir_items, { "src/.unseen.txt", "src/recent.txt", "src/recent.txt.bak" }),
  "directory scope should return only files under the focused directory")
scoped_dir_picker:close()

local outside_items, outside_picker = scoped_results(root .. "../other.txt")
assert(vim.deep_equal(outside_items, { "other.txt" }),
  "file scope outside the project should still resolve to the focused file")
assert(Snacks.picker.util.path(outside_picker:items()[1]) == vim.fs.normalize(root .. "../other.txt"),
  "file scope outside the project should keep the real path for opening")
outside_picker:close()

local missing_items, missing_picker = scoped_results(root .. "src/missing.txt")
assert(vim.deep_equal(missing_items, {}), "a vanished scope should not widen to sibling files")
missing_picker:close()

vim.fn.delete(tmp, "rf")

print("file-picker-tests: ok")
