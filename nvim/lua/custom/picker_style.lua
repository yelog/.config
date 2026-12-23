local M = {}

function M.apply_highlights(hl)
  if vim.o.background == "light" then
    return
  end

  -- Only set backgrounds on cursor lines, so matches and syntax keep their colors.
  hl.SnacksPickerListCursorLine = { bg = "#303B55" }
  hl.SnacksPickerPreviewCursorLine = { bg = "#272E41" }
  hl.SnacksPickerMatch = { fg = "#FFD280", bold = true }
  hl.SnacksPickerSearch = { link = "SnacksPickerMatch" }

  hl.SnacksPickerFile = { fg = "#D6DFF8" }
  hl.SnacksPickerInput = { link = "SnacksPickerFile" }
  hl.SnacksPickerList = { link = "SnacksPickerFile" }
  hl.SnacksPickerDesc = { fg = "#B7C5DE" }
  hl.SnacksPickerComment = { fg = "#9BA9C4" }
  hl.SnacksPickerDir = { link = "SnacksPickerComment" }
  hl.SnacksPickerTotals = { link = "SnacksPickerComment" }

  hl.SnacksPickerPrompt = { fg = "#90B6FF" }
  hl.SnacksPickerSelected = { link = "SnacksPickerPrompt" }
  hl.SnacksPickerUnselected = { link = "SnacksPickerComment" }
  hl.SnacksPickerBorder = { fg = "#4B5876" }
  hl.SnacksPickerInputBorder = { fg = "#3B4256" }
  hl.SnacksPickerTitle = { fg = "#A8BFE9" }
  hl.SnacksPickerInputTitle = { link = "SnacksPickerTitle" }
  hl.SnacksPickerBoxTitle = { link = "SnacksPickerTitle" }
end

-- A layout box inherits SnacksTitle from the window defaults. Give its text
-- an explicit picker highlight without changing unrelated floating windows.
function M.configure_layout(layout)
  local function style_box(box)
    if not box.box then
      return
    end
    if type(box.title) == "string" then
      box.title = { { box.title, "SnacksPickerTitle" } }
    end
    for _, child in ipairs(box) do
      style_box(child)
    end
  end
  style_box(layout.layout)
end

-- Snacks prepends a space, or its selection icons when multi-select is active.
---@param picker snacks.Picker
---@param right_width? number Space for a right-aligned label or padding.
---@return number?
function M.content_width(picker, right_width)
  local list = picker.list
  local win = list and list.win and list.win.win
  if not win or not vim.api.nvim_win_is_valid(win) then
    return
  end
  local info = vim.fn.getwininfo(win)[1]
  local opts = picker.opts or {}
  local selected = opts.formatters and opts.formatters.selected
  local prefix = 1
  if (list.selected and #list.selected > 0) or (selected and selected.show_always) then
    local ui = opts.icons and opts.icons.ui or {}
    prefix = math.max(vim.api.nvim_strwidth(ui.selected or "● "), vim.api.nvim_strwidth(ui.unselected or "○ "))
  end
  return math.max(0, info.width - info.textoff - prefix - (right_width or 1))
end

return M
