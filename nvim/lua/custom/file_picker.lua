local M = {}
local picker_git = require("custom.picker_git")

local function fuzzy_positions(needle, haystack)
  local from = 1
  local positions = {}
  for i = 1, #needle do
    local pos = haystack:find(needle:sub(i, i), from, true)
    if not pos then
      return {}
    end
    positions[#positions + 1] = pos
    from = pos + 1
  end
  return positions
end

local function contiguous_positions(needle, haystack, original)
  local from = 1
  local fallback
  while true do
    local start = haystack:find(needle, from, true)
    if not start then
      return fallback or {}
    end
    local positions = {}
    for pos = start, start + #needle - 1 do
      positions[#positions + 1] = pos
    end
    fallback = fallback or positions

    local previous = start > 1 and original:sub(start - 1, start - 1) or nil
    local current = original:sub(start, start)
    if start == 1
      or not previous:match("[%w]")
      or (previous:match("%l") ~= nil and current:match("%u") ~= nil)
    then
      return positions
    end
    from = start + 1
  end
end

local function best_positions(needle, text)
  local lower_needle, lower_text = needle:lower(), text:lower()
  local positions = contiguous_positions(lower_needle, lower_text, text)
  return #positions > 0 and positions or fuzzy_positions(lower_needle, lower_text)
end

---Score the last query path segment against the filename only.
---@param query string
---@param path string
---@return number
function M.filename_match_bonus(query, path)
  query = vim.trim(query or "")
  local segment = query:match("([^/\\]+)$")
  if not segment or segment == "" then
    return 0
  end

  local filename = path:match("([^/\\]+)$") or path
  local lower_segment = segment:lower()
  local lower_filename = filename:lower()
  if lower_filename == lower_segment then
    return 4000
  end

  local start = lower_filename:find(lower_segment, 1, true)
  if start then
    local previous = start > 1 and filename:sub(start - 1, start - 1) or nil
    local current = filename:sub(start, start)
    local at_boundary = start == 1
      or not previous:match("[%w]")
      or (previous:match("%l") ~= nil and current:match("%u") ~= nil)
    return at_boundary and 3000 or 2000
  end

  return #fuzzy_positions(lower_segment, lower_filename) > 0 and 500 or 0
end

---@param matcher snacks.picker.Matcher
---@param item snacks.picker.Item
function M.on_match(matcher, item)
  item.score = item.score + M.filename_match_bonus(matcher.pattern, item.file or item.text or "")
end

---Choose visible highlight positions for each query path segment.
---@param query string
---@param path string
---@return number[]
function M.highlight_positions(query, path)
  local dir, filename = path:match("^(.*)/([^/]+)$")
  if not dir or not filename then
    dir, filename = "", path
  end

  local components = {}
  local search_from = 1
  for component in dir:gmatch("[^/\\]+") do
    local start = dir:find(component, search_from, true)
    components[#components + 1] = { text = component, start = start }
    search_from = start + #component + 1
  end

  local function directory_positions(segment)
    for index = #components, 1, -1 do
      local component = components[index]
      local positions = best_positions(segment, component.text)
      if #positions > 0 then
        local display_offset = #filename + 1 + component.start - 1
        return vim.tbl_map(function(pos) return display_offset + pos end, positions)
      end
    end
    return {}
  end

  query = vim.trim(query or "")
  local segments = {}
  for segment in query:gmatch("[^/\\]+") do
    segments[#segments + 1] = segment
  end
  local has_separator = query:find("[/\\]") ~= nil
  local trailing_separator = query:find("[/\\]$") ~= nil

  local result = {}
  for index, segment in ipairs(segments) do
    local filename_scope = not has_separator or (index == #segments and not trailing_separator)
    local positions = filename_scope and best_positions(segment, filename) or {}
    if #positions == 0 then
      positions = directory_positions(segment)
    end
    vim.list_extend(result, positions)
  end
  return result
end

local function truncate_right(text, width)
  if width <= 0 then
    return "", 0
  end
  if vim.api.nvim_strwidth(text) <= width then
    return text, #text
  end
  local prefix = vim.fn.strcharpart(text, 0, width - 1)
  return prefix .. "…", #prefix
end

local function fit_path(filename, dir, max_width)
  if not max_width then
    return filename, dir, #filename, dir and #dir or 0
  end

  local filename_width = vim.api.nvim_strwidth(filename)
  local dir_width = dir and vim.api.nvim_strwidth(dir) or 0
  local full_width = filename_width + (dir and dir ~= "" and 1 + dir_width or 0)
  if full_width <= max_width then
    return filename, dir, #filename, dir and #dir or 0
  end

  if max_width >= filename_width then
    local remaining = max_width - filename_width - 1
    if dir and dir ~= "" and remaining >= 1 then
      local truncated_dir, kept_dir_bytes = truncate_right(dir, remaining)
      if truncated_dir ~= "" then
        return filename, truncated_dir, #filename, kept_dir_bytes
      end
    end
    return filename, nil, #filename, 0
  end

  local truncated_filename, kept_filename_bytes = truncate_right(filename, max_width)
  return truncated_filename, nil, kept_filename_bytes, 0
end

local function filter_positions(positions, original_filename_bytes, kept_filename_bytes, kept_dir_bytes, has_dir)
  local ret = {}
  local dir_start = original_filename_bytes + 2
  for _, pos in ipairs(positions) do
    if pos <= kept_filename_bytes then
      ret[#ret + 1] = pos
    elseif has_dir and kept_dir_bytes > 0 and pos >= dir_start and pos < dir_start + kept_dir_bytes then
      ret[#ret + 1] = pos
    end
  end
  return ret
end

---Render a filename-first path, optionally reserving width for trailing columns.
---@param item snacks.picker.Item
---@param picker snacks.Picker
---@param options? { path?: string, max_width?: number }
---@return snacks.picker.Highlight[]
function M.format_path(item, picker, options)
  options = options or {}
  local path = options.path or item.text or item.file or ""
  local dir, filename = path:match("^(.*)/([^/]+)$")
  if not dir or not filename then
    filename, dir = path, nil
  end

  local ret = {} ---@type snacks.picker.Highlight[]
  if picker.opts.icons.files.enabled ~= false then
    local icon, hl = Snacks.util.icon(path, "file", { fallback = picker.opts.icons.files })
    icon = Snacks.picker.util.align(icon, picker.opts.formatters.file.icon_width or 2)
    ret[#ret + 1] = { icon, hl, virtual = true }
  end
  local content_offset = Snacks.picker.highlight.offset(ret)

  local available = options.max_width and math.max(options.max_width - content_offset, 0) or nil
  local original_filename_bytes = #filename
  local shown_filename, shown_dir, kept_filename_bytes, kept_dir_bytes =
    fit_path(filename, dir, available)

  if shown_filename ~= "" then
    ret[#ret + 1] = { shown_filename, picker_git.highlight(item, picker) or "SnacksPickerFile" }
  end
  if shown_dir and shown_dir ~= "" then
    ret[#ret + 1] = { " " }
    ret[#ret + 1] = { shown_dir, "SnacksPickerDir" }
  end

  local positions = M.highlight_positions(picker.matcher.pattern, path)
  positions = filter_positions(
    positions,
    original_filename_bytes,
    kept_filename_bytes,
    kept_dir_bytes,
    shown_dir ~= nil
  )
  Snacks.picker.highlight.matches(ret, positions, content_offset)
  return ret
end

---@param item snacks.picker.Item
---@param picker snacks.Picker
---@return snacks.picker.Highlight[]
function M.format(item, picker)
  return M.format_path(item, picker, { path = item.text or item.file or "" })
end

local function recent_or_project_files(opts, ctx)
  local recent = require("snacks.picker.source.recent").files(opts, ctx)
  local files = require("snacks.picker.source.files").files(opts, ctx)
  return function(emit)
    recent(emit)
    if ctx.picker:empty() then
      files(emit)
    end
  end
end

local function scoped_files(display_root)
  return function(opts, ctx)
    local files = require("snacks.picker.source.files").files(opts, ctx)
    return function(emit)
      return files(function(item)
        local absolute = Snacks.picker.util.path(item) or item.file or item.text
        absolute = vim.fs.normalize(absolute, { expand_env = false })
        local path = vim.fs.relpath(display_root, absolute)
        if path then
          item.text, item.file, item.cwd = path, path, display_root
        end
        emit(item)
      end)
    end
  end
end

---Open the project file search with optional live query and Yazi scope.
---@param options? { query?: string, cwd?: string, context?: table, win?: table, actions?: table, confirm?: fun(picker: snacks.Picker, item?: snacks.picker.Item, action?: table) }
function M.open(options)
  options = options or {}
  local context = options.context
  local cwd = options.cwd or vim.fs.root(0, ".git") or vim.fn.getcwd(0)
  local current_file = vim.api.nvim_buf_get_name(0)
  local opts = {
    cwd = cwd,
    pattern = options.query,
    hidden = true,
    on_show = picker_git.attach,
    format = M.format,
    matcher = {
      on_match = M.on_match,
    },
    win = options.win,
    actions = options.actions,
    confirm = options.confirm,
    _panel_switch_context = context,
  }

  if context and context.scope then
    local scope = vim.fs.normalize(context.scope, { expand_env = false })
    local stat = vim.uv.fs_stat(scope)
    local is_dir = stat and stat.type == "directory"
    local normalized_cwd = vim.fs.normalize(cwd)
    local display_root = normalized_cwd
    if not vim.startswith(scope, normalized_cwd .. "/") then
      display_root = is_dir and scope or vim.fs.dirname(scope)
    end
    if not stat then
      opts.finder = function()
        return {}
      end
    elseif not is_dir then
      local path = vim.fs.relpath(display_root, scope) or scope
      opts.finder = function()
        return {
          { file = path, text = path, cwd = display_root },
        }
      end
    else
      opts.finder = { scoped_files(display_root) }
      opts.dirs = { scope }
    end
    return Snacks.picker.files(opts)
  end

  opts.finder = { recent_or_project_files, "files" }
  opts.filter = {
    cwd = true,
    transform = function(_, filter)
      filter.source_id = filter:is_empty() and 1 or 2
    end,
  }
  opts.transform = function(item, ctx)
    if not item.recent then return end
    local path = vim.fs.relpath(ctx:cwd(), item.file)
    if not path or item.file == current_file then return false end
    item.text, item.file, item.cwd = path, path, ctx:cwd()
  end
  return Snacks.picker.files(opts)
end

return M
