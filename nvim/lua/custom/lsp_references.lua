local file_picker = require("custom.file_picker")
local picker_git = require("custom.picker_git")

local M = {}

local function list_content_width(picker)
  local win = picker.list and picker.list.win and picker.list.win.win
  if win and vim.api.nvim_win_is_valid(win) then
    local width = vim.api.nvim_win_get_width(win)
    local info = vim.fn.getwininfo(win)[1]
    if info then
      width = width - (info.textoff or 0)
    end
    if width > 0 then
      return width
    end
  end
  return vim.o.columns
end

local function selection_prefix_width(picker)
  local selected = picker.list and picker.list.selected
  local opts = picker.opts or {}
  local selected_formatter = opts.formatters and opts.formatters.selected or {}
  local show_selected = (selected and #selected > 0) or selected_formatter.show_always
  if not show_selected then
    return 1
  end
  local ui = opts.icons and opts.icons.ui or {}
  return math.max(
    vim.api.nvim_strwidth(ui.selected or "● "),
    vim.api.nvim_strwidth(ui.unselected or "○ "),
    1
  )
end

local function relative_path(item, cwd)
  if not item.file then
    return item.text or ""
  end
  local absolute = vim.fs.normalize(item.file, { expand_env = false })
  local ok, relpath = pcall(vim.fs.relpath, cwd, absolute)
  return ok and relpath or absolute
end

---@param item snacks.picker.Item
---@param cwd string
function M.prepare_item(item, cwd)
  item.path = relative_path(item, cwd)
  item.text = item.path
  item.line = item.line or ""
  return item
end

local function line_number(item)
  local line = item.pos and item.pos[1]
  if not line or line <= 0 then
    return nil, 0
  end
  local text = " " .. tostring(line) .. " "
  return text, vim.api.nvim_strwidth(text)
end

---@param item snacks.picker.Item
---@param picker snacks.Picker
---@return snacks.picker.Highlight[]
function M.format(item, picker)
  local line_text, line_width = line_number(item)
  local max_width = list_content_width(picker) - selection_prefix_width(picker) - line_width
  local ret = {}
  if line_text then
    ret[#ret + 1] = {
      col = 0,
      virt_text = { { line_text, "SnacksPickerRow" } },
      virt_text_pos = "right_align",
      hl_mode = "combine",
    }
  end
  vim.list_extend(ret, file_picker.format_path(item, picker, {
    path = item.path or item.text or item.file or "",
    max_width = math.max(max_width, 0),
  }))
  return ret
end

local function dual_match(matcher, item, mods)
  if mods.field then
    local score = matcher:_match(item, mods)
    if score then
      if mods.field == "line" then
        item._usage_code_matched = true
      elseif mods.field == "path" or mods.field == "file" then
        item._usage_path_matched = true
      end
    end
    return score
  end

  local path_item = {
    text = item.path or item.file or "",
    file = item.path or item.file,
    idx = item.idx,
    score = 0,
  }
  local line_item = {
    text = item.line or "",
    idx = item.idx,
    score = 0,
  }
  local path_score = matcher:_match(path_item, mods)
  local line_score = matcher:_match(line_item, mods)

  if mods.inverse then
    if path_score and line_score then
      return path_score
    end
    return nil
  end

  if path_score and (not line_score or path_score >= line_score) then
    item._usage_path_matched = true
    return path_score
  end
  if line_score then
    item._usage_code_matched = true
    return line_score
  end
end

function M.match(matcher, item)
  item._usage_path_matched = false
  item._usage_code_matched = false
  if matcher:empty() then
    return matcher.DEFAULT_SCORE
  end
  if matcher.one then
    return dual_match(matcher, item, matcher.one) or 0
  end

  local score = 0
  for _, any in ipairs(matcher.mods) do
    local best
    for _, mods in ipairs(any) do
      local current = dual_match(matcher, item, mods)
      if current and (not best or current > best) then
        best = current
      end
    end
    if not best then
      return 0
    end
    score = score + best
  end
  return score
end

function M.on_match(matcher, item)
  if item._usage_path_matched then
    item.score = item.score + file_picker.filename_match_bonus(matcher.pattern, item.path or item.file or "")
  end
end

---@param picker snacks.Picker
function M.install_matcher(picker)
  local matcher = picker.matcher
  if not matcher or matcher._usage_composite then
    return
  end
  matcher._usage_composite = true
  matcher.match = M.match
  matcher.positions = function()
    return { text = {} }
  end
end

local function references_at(target, opts, ctx)
  local source = require("snacks.picker.source.lsp")
  local document = vim.lsp.util.make_text_document_params(target.bufnr)
  local line = vim.api.nvim_buf_get_lines(target.bufnr, target.row - 1, target.row, false)[1]
  return function(emit)
    local deadline = vim.uv.now() + 120000
    while target.ready and not target.ready() do
      if vim.uv.now() >= deadline then
        return ctx.async:schedule(function()
          vim.notify("Timed out waiting for the language server", vim.log.levels.WARN)
        end)
      end
      ctx.async:sleep(150)
    end
    source.request(target.bufnr, "textDocument/references", function(client)
      return {
        textDocument = document,
        position = { line = target.row - 1, character = vim.str_utfindex(line, client.offset_encoding, target.col) },
        context = { includeDeclaration = opts.include_declaration },
      }
    end, function(client, result)
      for _, loc in ipairs(vim.lsp.util.locations_to_items(result, client.offset_encoding)) do
        local item = {
          file = loc.filename,
          line = loc.text,
          pos = { loc.lnum, loc.col - 1 },
          end_pos = { loc.end_lnum, loc.end_col - 1 },
        }
        if ctx.filter:match(item) then
          emit(item)
        end
      end
    end)
  end
end

---@type snacks.picker.finder
function M.finder(opts, ctx)
  M.install_matcher(ctx.picker)
  if opts.items then
    local items = ctx.filter:filter(opts.items)
    for _, item in ipairs(items) do
      M.prepare_item(item, ctx:cwd())
    end
    return items
  end
  local finder = opts.reference_target and references_at(opts.reference_target, opts, ctx)
    or require("snacks.picker.source.lsp").references(opts, ctx)
  return function(emit)
    finder(function(item)
      M.prepare_item(item, ctx:cwd())
      emit(item)
    end)
  end
end

---@param options? { cwd?: string, items?: snacks.picker.Item[], target?: { bufnr: integer, row: integer, col: integer, ready?: fun(): boolean } }
function M.open(options)
  options = options or {}
  local cwd = options.cwd or vim.fs.root(0, ".git") or vim.fn.getcwd(0)
  return Snacks.picker.lsp_references({
    cwd = cwd,
    items = options.items,
    reference_target = options.target,
    include_declaration = false,
    include_current = true,
    auto_confirm = true,
    jump = { tagstack = true, reuse_win = true },
    on_show = picker_git.attach,
    format = M.format,
    finder = M.finder,
    matcher = { on_match = M.on_match },
  })
end

return M
