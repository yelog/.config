local config = vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)))
local lazy = vim.fn.stdpath("data") .. "/lazy/"
vim.opt.rtp:prepend(config)
vim.opt.rtp:append(lazy .. "tokyonight.nvim")
vim.opt.rtp:append(lazy .. "snacks.nvim")
vim.o.columns = 180
vim.o.lines = 36

require("plugins.style.tokyonight").config()
vim.cmd.colorscheme("tokyonight-night")
local opts = require("plugins.panel.snacks").opts.picker
local style = require("custom.picker_style")
local snacks = require("snacks")
snacks.setup({ picker = opts })

local function highlight(name)
  return vim.api.nvim_get_hl(0, { name = name, link = false })
end

local function check_colors()
  assert(highlight("Visual").bg == 0x6D6BC8, "the editor selection must stay independent")
  local current = highlight("SnacksPickerListCursorLine")
  assert(current.bg == 0x303B55 and not current.fg, "selection should only set the background")
  assert(highlight("SnacksPickerPreviewCursorLine").bg == 0x272E41)
  for _, name in ipairs({ "SnacksPickerMatch", "SnacksPickerSearch" }) do
    local match = highlight(name)
    assert(match.fg == 0xFFD280 and match.bold and not match.bg, name)
  end
  for _, name in ipairs({ "SnacksPickerDir", "SnacksPickerComment", "SnacksPickerTotals" }) do
    local meta = highlight(name)
    assert(meta.fg == 0x9BA9C4 and not meta.italic, name)
  end
end

local picker = snacks.picker.files({
  title = "Test",
  finder = function()
    return { { text = "api/User.java" }, { text = "dto/UserDTO.java" } }
  end,
  icons = { files = { enabled = false } },
  preview = "none",
  show_delay = 0,
})
assert(vim.wait(2000, function()
  return picker.shown and not picker:is_active()
end))
check_colors()
local win = picker.list.win.win
local first = vim.api.nvim_buf_get_lines(picker.list.win.buf, 0, 1, false)[1]
assert(first:match("^ User%.java  +api$"), "the built-in Files source should use filename-first columns")
local function marker(row)
  return vim.api.nvim_eval_statusline(vim.wo[win].statuscolumn, { winid = win, use_statuscol_lnum = row }).str
end

assert(marker(1) == "▎" and marker(2) == " ", "only the current result should have a marker")
local width = vim.api.nvim_win_get_width(win)
assert(style.content_width(picker) == width - 3, "reserve the indicator, prefix and right padding")
picker.list:select()
picker.list:view(2)
assert(marker(2) == "▎" and marker(1) == " ", "the cursor should move independently of multi-selection")
assert(style.content_width(picker) == width - 4, "multi-select should reserve an extra cell")
for _, preset in ipairs({ "default", "vertical" }) do
  local layout = snacks.picker.config.layout(preset).layout
  local box = preset == "default" and layout[1] or layout
  assert(box.title[1][2] == "SnacksPickerTitle", "box titles should use the picker palette")
end
picker:close()
vim.cmd.colorscheme("tokyonight-day")
assert(highlight("SnacksPickerMatch").fg ~= 0xFFD280, "keep the light theme's own colors")
vim.cmd.colorscheme("tokyonight-night")
check_colors()
print("picker-style-tests: ok")
