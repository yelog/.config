local test_file = debug.getinfo(1, "S").source:gsub("^@", "")
local config_root = vim.fs.dirname(vim.fs.dirname(test_file))
package.path = table.concat({
  config_root .. "/lua/?.lua",
  config_root .. "/lua/?/init.lua",
  package.path,
}, ";")

local function assert_equal(expected, actual, message)
  if not vim.deep_equal(expected, actual) then
    error((message or "values differ")
      .. "\nexpected: " .. vim.inspect(expected)
      .. "\nactual:   " .. vim.inspect(actual))
  end
end

package.loaded["custom.picker_git"] = {
  attach = function(picker, on_update)
    picker.highlights = {}
    picker.git_updated = on_update
  end,
  highlight = function(item, picker) return picker.highlights[item.file] end,
}
local search = require("custom.project_search")
search.reset()

assert_equal({}, search.parse_masks(nil), "nil mask should search all files")
assert_equal({}, search.parse_masks("  "), "blank mask should search all files")
assert_equal({ "*.xml", "*.java", "!target/**" }, search.parse_masks(" *.xml, *.java, !target/** "),
  "file masks should be trimmed and preserve exclusions")

local state_a = search.state("/project/a")
assert_equal({ regex = false, case_sensitive = false, whole_word = false, masks = {} }, state_a,
  "new projects should use literal case-insensitive defaults")
state_a.regex = true
state_a.masks = { "*.xml" }
assert_equal(state_a, search.state("/project/a"), "state should persist within a project session")
assert_equal({ regex = false, case_sensitive = false, whole_word = false, masks = {} }, search.state("/project/b"),
  "project search state should be isolated by cwd")

assert_equal({ "--ignore-case" }, search.build_args({ case_sensitive = false, whole_word = false }),
  "default grep should always ignore case")
assert_equal({ "--hidden", "--case-sensitive", "--word-regexp" }, search.build_args({
  case_sensitive = true,
  whole_word = true,
}, { "--hidden" }), "enabled options should append ripgrep flags")

assert_equal("0 matches in 0 files", search.result_summary({}), "empty results should report zero counts")
assert_equal("1 match in 1 file", search.result_summary({ { file = "a.lua" } }),
  "singular counts should be grammatical")
assert_equal("3 matches in 2 files", search.result_summary({
  { file = "a.lua" },
  { file = "a.lua" },
  { file = "b.lua" },
}), "matches should count rows and files should be unique")

local preview_reads = 0
_G.Snacks = {
  util = { icon = function() return "I", "Special" end },
  picker = {
    highlight = { format = function(_, line, ret) ret[#ret + 1] = { line } end },
    preview = { file = function() preview_reads = preview_reads + 1 end },
  },
}
local source = search.source()
local picker = {
  opts = { icons = { files = {} } },
  layout = { wins = { preview = { meta = {} } } },
  list = { items = {} },
  matcher = { opts = {} },
  is_active = function() return false end,
  update_titles = function() end,
}
source.on_show(picker)
assert(picker.highlights, "opening project search should attach Git highlighting")

local item = { file = "src/example.lua", line = "a = 2", positions = { 5 }, pos = { 17, 4 } }
local function assert_format(git_hl)
  picker.highlights[item.file] = git_hl
  local row = source.format(item, picker)
  assert_equal({ item.line }, row[1], "search result text should be preserved")
  assert_equal({ col = 4, end_col = 5, hl_group = "SnacksPickerSearch", priority = 200 }, row[2],
    "search terms should keep their match highlight")
  assert_equal("right_align", row[3].virt_text_pos)
  assert_equal({
    { "example.lua", git_hl or "SnacksPickerComment" },
    { " 17", "SnacksPickerComment" },
  }, row[3].virt_text, "only the filename should receive the Git color")

  source.preview({ item = item, picker = picker })
  local title = picker.layout.wins.preview.meta.title_tpl
  assert_equal({ "example.lua", git_hl or "SnacksPickerFile" }, title[2], "preview should use the same Git color")
  assert_equal("SnacksPickerComment", title[3][2], "preview directory should keep its own color")
end
assert_format(nil)
picker.preview = { item = item }
picker.highlights[item.file] = "IgitHunkChange"
picker:git_updated()
assert_equal("IgitHunkChange", picker.layout.wins.preview.meta.title_tpl[2][2],
  "a late Git response should recolor the existing preview title")
assert_equal(1, preview_reads, "updating the title should not reload the preview")
assert_format("IgitHunkChange")
assert_format("IgitHunkAdd")

print("project-search-tests: ok")
