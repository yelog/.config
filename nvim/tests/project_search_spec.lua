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

local nbsp = "\194\160"

local function rendered_title(layout)
  local title = { { " ", "FloatTitle" } }
  for _, chunk in ipairs(layout.chunks) do
    title[#title + 1] = chunk
  end
  title[#title + 1] = { " ", "FloatTitle" }
  return title
end

local function region_action(regions, col)
  for _, region in ipairs(regions) do
    if col >= region.start_col and col <= region.end_col then
      return region.action
    end
  end
end

local toolbar_state = search.state("/project/toolbar")
local full = search.toolbar_layout(toolbar_state, 80)
assert_equal(true, full.fits, "the full toolbar should fit a normal window")
assert_equal(true, full.has_prefix, "the full toolbar should keep its title")
assert_equal(63, full.width, "the full toolbar should include Snacks outer padding")
assert_equal("Find in Files", full.chunks[1][1], "the full toolbar should show its title")
assert_equal(nbsp .. "[.* Regex]", full.chunks[2][1], "regex should use the full label")
assert_equal("SnacksPickerComment", full.chunks[2][2], "disabled options should use the comment color")
assert_equal(nbsp .. "[Aa Case]", full.chunks[3][1], "case should use the full label")
assert_equal(nbsp .. "[W Word]", full.chunks[4][1], "word should use the full label")
assert_equal(nbsp .. "[Mask: All files]", full.chunks[5][1], "mask should show the default value")

toolbar_state.regex = true
toolbar_state.case_sensitive = true
toolbar_state.whole_word = true
toolbar_state.masks = { "*.java", "*.xml" }
local enabled = search.toolbar_layout(toolbar_state, 100)
assert_equal("SnacksPickerSpecial", enabled.chunks[2][2], "enabled options should use the special color")
assert_equal("SnacksPickerSpecial", enabled.chunks[3][2], "enabled case should use the special color")
assert_equal("SnacksPickerSpecial", enabled.chunks[4][2], "enabled word should use the special color")
assert_equal(nbsp .. "[Mask: *.java, *.xml]", enabled.chunks[5][1], "mask should list active patterns")
assert_equal("SnacksPickerSpecial", enabled.chunks[5][2], "active mask should use the special color")
assert_equal(true, search.toolbar_layout(toolbar_state, enabled.width).fits,
  "the full toolbar should fit its exact width")

local fitted = search.toolbar_layout(toolbar_state, 60)
assert_equal(true, fitted.fits, "a medium toolbar should fit by truncating the mask")
assert_equal(60, fitted.width, "the truncated mask should use all available width")
assert_equal(nbsp .. "[Mask: *.jav…]", fitted.chunks[5][1], "the mask should truncate to the remaining display width")

local short_mask = search.toolbar_layout(toolbar_state, 57)
assert_equal(true, short_mask.fits, "a short toolbar should still fit")
assert_equal(52, short_mask.width, "the short toolbar should drop the mask value")
assert_equal(true, short_mask.has_prefix, "the short toolbar should keep its title")
assert_equal(nbsp .. "[Mask]", short_mask.chunks[5][1], "the short toolbar should keep the mask control")

local compact = search.toolbar_layout(toolbar_state, 51)
assert_equal(true, compact.fits, "the compact toolbar should fit a narrow window")
assert_equal(36, compact.width, "the compact toolbar should use compact labels")
assert_equal(true, compact.has_prefix, "the compact toolbar should keep its title when it fits")
assert_equal(nbsp .. "[.*]", compact.chunks[2][1], "compact regex should use its short label")
assert_equal(nbsp .. "[Aa]", compact.chunks[3][1], "compact case should use its short label")
assert_equal(nbsp .. "[W]", compact.chunks[4][1], "compact word should use its short label")
assert_equal(nbsp .. "[Mask]", compact.chunks[5][1], "compact mask should stay readable")

local minimal = search.toolbar_layout(toolbar_state, 35)
assert_equal(true, minimal.fits, "the minimal toolbar should fit a very narrow window")
assert_equal(23, minimal.width, "the minimal toolbar should omit the title")
assert_equal(false, minimal.has_prefix, "the minimal toolbar should drop the title first")

local too_narrow = search.toolbar_layout(toolbar_state, 20)
assert_equal(false, too_narrow.fits, "an unusably narrow window should disable toolbar clicks")
assert_equal(23, too_narrow.width, "the minimal toolbar should be the last layout candidate")

local cjk_state = search.state("/project/toolbar-cjk")
cjk_state.masks = { "中文*.java" }
local cjk = search.toolbar_layout(cjk_state, 59)
assert_equal(true, cjk.fits, "a wide-character mask should fit by display width")
assert_equal(59, cjk.width, "wide characters should count as two display cells")
assert_equal(nbsp .. "[Mask: 中文…]", cjk.chunks[5][1], "wide-character masks should truncate by display width")

local capped_state = search.state("/project/toolbar-cap")
capped_state.masks = { string.rep("x", 50) }
local capped = search.toolbar_layout(capped_state, 200)
assert_equal(36, vim.fn.strdisplaywidth(capped.chunks[5][1]) - 9, "long masks should stay capped at 36 display cells")

local full_title = rendered_title(full)
local full_regions = search.toolbar_regions(full_title, 80, full)
assert_equal(4, #full_regions, "the full toolbar should expose four clickable regions")
assert_equal({
  { action = "project_search_regex", text = nbsp .. "[.* Regex]", start_col = 23, end_col = 33 },
  { action = "project_search_case", text = nbsp .. "[Aa Case]", start_col = 34, end_col = 43 },
  { action = "project_search_word", text = nbsp .. "[W Word]", start_col = 44, end_col = 52 },
  { action = "project_search_mask", text = nbsp .. "[Mask: All files]", start_col = 53, end_col = 70 },
}, full_regions, "centered toolbar regions should match the rendered display columns")
assert_equal(nil, region_action(full_regions, 0), "columns outside the window should not hit")
assert_equal(nil, region_action(full_regions, 22), "the title text should not be clickable")
assert_equal("project_search_regex", region_action(full_regions, 23), "the first chip should be clickable")
assert_equal("project_search_regex", region_action(full_regions, 33), "the last cell of a chip should be clickable")
assert_equal("project_search_case", region_action(full_regions, 34), "the next chip should start immediately after")
assert_equal("project_search_mask", region_action(full_regions, 70),
  "the mask chip should be clickable to its final bracket")
assert_equal(nil, region_action(full_regions, 71), "the outer padding should not hit")
assert_equal(nil, region_action(full_regions, 81), "columns past the window should not hit")
assert_equal({}, search.toolbar_regions(full_title, 62, full), "a clipped title should disable click mapping")

local replaced_title = vim.deepcopy(full_title)
replaced_title[6][1] = nbsp .. "[Mask: Find in Files]"
local replaced_regions = search.toolbar_regions(replaced_title, 80, full)
assert_equal(4, #replaced_regions, "a transformed mask label should still expose four regions")
assert_equal("project_search_mask", replaced_regions[4].action, "the mask fallback should keep the mask action")
assert_equal(vim.fn.strdisplaywidth(replaced_regions[4].text),
  replaced_regions[4].end_col - replaced_regions[4].start_col + 1,
  "fallback regions should use the rendered mask width")

local extra_title = vim.deepcopy(full_title)
table.insert(extra_title, #extra_title, { " {flags}", "FloatTitle" })
assert_equal(4, #search.toolbar_regions(extra_title, 80, full),
  "extra Snacks title chunks should not break item matching")

local odd_regions = search.toolbar_regions(full_title, 64, full)
assert_equal(15, odd_regions[1].start_col, "odd centering should put the extra cell on the right")

local cjk_regions = search.toolbar_regions(rendered_title(cjk), 59, cjk)
assert_equal(45, cjk_regions[4].start_col, "wide-character regions should start at their display column")
assert_equal(58, cjk_regions[4].end_col, "wide-character regions should end before the outer padding")

local fake_picker = {
  closed = false,
  input = { win = { win = 42 } },
  _project_search_toolbar = full,
}
assert_equal(nil, search.toolbar_hit(fake_picker, { winid = 41, winrow = 1, wincol = 23 }),
  "clicks in another window should be ignored")
assert_equal(nil, search.toolbar_hit(fake_picker, { winid = 42, winrow = 2, wincol = 23 }),
  "clicks in the input text row should not trigger toolbar actions")
assert_equal("<LeftMouse>", search.handle_mouse(fake_picker, "<LeftMouse>",
  { winid = 42, winrow = 2, wincol = 23 }), "non-toolbar mouse events should pass through unchanged")
assert_equal("<2-LeftMouse>", search.handle_mouse(fake_picker, "<2-LeftMouse>",
  { winid = 41, winrow = 1, wincol = 23 }), "double clicks outside the toolbar should pass through unchanged")

local preview_reads = 0
_G.Snacks = {
  util = { icon = function() return "I", "Special" end },
  picker = {
    preview = { file = function() preview_reads = preview_reads + 1 end },
  },
}
local source = search.source()

local trimmed = { search = "mail_job" }
search.preserve_search({ input = { filter = { search = "mail_job " } } }, trimmed)
assert_equal("mail_job ", trimmed.search, "raw trailing spaces should survive picker trimming")

local chained_search
local configured = source.config({
  cwd = "/project/a",
  filter = {
    transform = function(_, filter)
      chained_search = filter.search
      return true
    end,
  },
})
local current = { search = "mail_job", opts = configured.filter }
local refresh = configured.filter.transform({ input = { filter = { search = " mail_job " } } }, current)
assert_equal(" mail_job ", current.search, "configured transform should restore the raw search before the finder runs")
assert_equal(" mail_job ", chained_search, "an existing filter transform should still run and see the raw search")
assert_equal(true, refresh, "an existing filter transform should keep its return value")

local captured_search
local previous_grep = package.loaded["snacks.picker.source.grep"]
package.loaded["snacks.picker.source.grep"] = {
  grep = function(_, ctx) captured_search = ctx.filter.search end,
}
source.finder({ _project_search_base_args = {}, case_sensitive = false, whole_word = false }, {
  filter = { search = "mail_job " },
})
package.loaded["snacks.picker.source.grep"] = previous_grep
assert_equal("mail_job ", captured_search, "the grep finder should receive the preserved raw search")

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
  assert_equal({ item.line, "SnacksPickerFile" }, row[1], "search snippets should use the primary text color")
  assert_equal({ col = 4, end_col = 5, hl_group = "SnacksPickerSearch", priority = 4097 }, row[2],
    "search terms should keep their match highlight")
  assert_equal("right_align", row[3].virt_text_pos)
  assert_equal({
    { "src/", "SnacksPickerDir" },
    { "example.lua", git_hl or "SnacksPickerDesc" },
    { "   17 ", "SnacksPickerComment" },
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

vim.o.columns = 160
local win = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false, {
  relative = "editor", row = 0, col = 0, width = 32, height = 3,
})
picker.list.win = { win = win }
picker.preview.win = { win = win }
local prefix = "\t  return " .. string.rep("服务.", 30)
local hit = "提交人"
local long = {
  file = "moss/modules/core/src/main/java/com/example/service/AccountService.java",
  line = prefix .. hit .. "(id);",
  positions = vim.fn.range(#prefix + 1, #prefix + #hit),
  pos = { 12345, #prefix },
  end_pos = { 12345, #prefix + #hit },
}
local original = vim.deepcopy(long)
local function check_row(width)
  vim.api.nvim_win_set_width(win, width)
  local row = source.format(long, picker)
  local text, mark, tail = row[1][1], row[2], row[3].virt_text
  assert_equal(hit, text:sub(mark.col + 1, mark.end_col), "clipping should preserve the Chinese match")
  assert_equal("SnacksPickerSearch", mark.hl_group)
  assert_equal({ " 12345 ", "SnacksPickerComment" }, tail[#tail], "large line numbers should expand the gutter")
  local label = ""
  for _, chunk in ipairs(tail) do label = label .. chunk[1] end
  local used = vim.api.nvim_strwidth(text .. label) + 2
  assert(used <= require("custom.picker_style").content_width(picker, 0), "metadata should never overlap code")
  return label
end
assert_equal(" 12345 ", check_row(32), "narrow results should keep the hit and line number")
picker.list.selected = { long }
assert(check_row(68):find("AccountService.java", 1, true), "medium results should show the filename")
assert(check_row(140):find("core/…/.*/service/AccountService%.java"),
  "wide results should include the module and nearest directory")
assert_equal(original, long, "rendering must not modify the original line or jump target")
vim.api.nvim_win_set_width(win, 32)
source.preview({ item = long, picker = picker })
local narrow_title = picker.layout.wins.preview.meta.title_tpl
assert_equal("AccountService.java", narrow_title[2][1], "the preview title should keep the basename")
assert_equal(long.file, long.title, "the item should retain its full path")
vim.api.nvim_win_close(win, true)

local repeats = source.format({ line = "\t   a\t+ a", positions = { 4, 5, 9 } }, picker)
assert_equal(" a + a", repeats[1][1], "remove indentation up to a literal whitespace match")
assert_equal(0, repeats[2].col)
assert_equal(2, repeats[2].end_col)
assert_equal(5, repeats[3].col, "the second match should follow a compacted tab")

print("project-search-tests: ok")
