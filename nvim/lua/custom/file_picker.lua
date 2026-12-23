local M = {}
local picker_git = require("custom.picker_git")
local picker_style = require("custom.picker_style")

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

local function path_components(dir)
  local components = {}
  for start, component in dir:gmatch("()([^/\\]+)") do
    components[#components + 1] = { text = component, start = start }
  end
  return components
end

---Choose visible highlight positions for each query path segment.
---@param query string
---@param path string
---@param gap? number
---@return number[]
function M.highlight_positions(query, path, gap)
  local dir, filename = path:match("^(.*)/([^/]+)$")
  filename = filename or path
  local components = path_components(dir or "")

  local function directory_positions(segment)
    for index = #components, 1, -1 do
      local component = components[index]
      local positions = best_positions(segment, component.text)
      if #positions > 0 then
        local display_offset = #filename + (gap or 1) + component.start - 1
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

local strwidth = vim.api.nvim_strwidth

local function truncate(text, width, first, last)
  if width <= 0 then return "" end
  if strwidth(text) <= width then return text end
  -- printf's %S precision counts display cells, not characters or bytes.
  local prefix = vim.fn.printf("%." .. (width - 1) .. "S", text)
  if last and last > #prefix and first > 1 and width > 2 then
    if strwidth(text:sub(first, last)) >= width - 1 then
      return vim.fn.printf("%." .. width .. "S", text:sub(first))
    end
    return "…" .. truncate(text:sub(first), width - 1)
  end
  return prefix .. "…"
end

function M.compact_dir(dir, width, hits)
  if strwidth(dir) <= width then return dir end
  if width < 3 then return "" end
  hits = hits or {}
  local parts = path_components(dir)
  if #parts == 0 then return "" end
  local module = 1
  for i, part in ipairs(parts) do
    if part.text == "src" and i > 1 then
      module = i - 1
      break
    end
  end

  -- For nested projects, start at the module supplying src/ unless the
  -- query specifically matched one of its ancestors.
  local first = hits[1] and hits[1] < parts[module].start and 1 or module
  local best, keep = nil, {}
  local function include(i)
    if keep[i] then return true end
    keep[i] = true
    local chunks = {}
    for j = first, #parts do
      if keep[j] then
        chunks[#chunks + 1] = parts[j].text
      elseif chunks[#chunks] ~= "…" then
        chunks[#chunks + 1] = "…"
      end
    end
    local candidate = table.concat(chunks, "/")
    if strwidth(candidate) <= width then
      best = candidate
      return true
    end
    keep[i] = nil
    return false
  end

  for i, part in ipairs(parts) do
    for _, hit in ipairs(hits) do
      if hit >= part.start and hit < part.start + #part.text then
        if not include(i) and not best then
          return truncate(dir, width, hits[1], hits[#hits])
        end
        break
      end
    end
  end
  include(#parts)
  include(module)
  for i = #parts - 1, module + 1, -1 do
    if not include(i) then break end
  end
  return best or truncate(parts[#parts].text, width)
end

local function fit_path(filename, dir, width, positions, align)
  if not width then return filename, dir, 1 end
  if not align then
    return truncate(filename, width), truncate(dir, width - strwidth(filename) - 1), 1
  end
  local first, last, hits = nil, nil, {}
  for _, pos in ipairs(positions) do
    if pos <= #filename then
      first, last = first or pos, pos
    else
      hits[#hits + 1] = pos - #filename - 1
    end
  end
  table.sort(hits)
  -- Align short filenames, but let long ones use the remaining width. A
  -- directory hit gets some space even when the filename would fill the row.
  local reserve = 0
  if hits[1] then
    -- Two spaces and up to two elided path separators (…/ and /…).
    local match_width = strwidth(dir:sub(hits[1], hits[#hits]))
    reserve = math.min(math.floor(width * 0.6), strwidth(dir) + 2, match_width + 6)
  end
  local name = truncate(filename, width - reserve, first, last)
  local name_width = strwidth(name)
  local gap = 2 + math.max(0, math.min(30, math.floor(width * 0.4)) - name_width)
  return name, M.compact_dir(dir, width - name_width - gap, hits), gap
end

---Render a filename-first path, optionally reserving width for trailing columns.
---@param item snacks.picker.Item
---@param picker snacks.Picker
---@param options? { path?: string, max_width?: number, align?: boolean, query?: string }
---@return snacks.picker.Highlight[]
function M.format_path(item, picker, options)
  options = options or {}
  local path = options.path or item.text or item.file or ""
  local dir, filename = path:match("^(.*)/([^/]+)$")
  filename, dir = filename or path, dir or ""

  local ret = {} ---@type snacks.picker.Highlight[]
  if picker.opts.icons.files.enabled ~= false then
    local icon, hl = Snacks.util.icon(path, "file", { fallback = picker.opts.icons.files })
    icon = Snacks.picker.util.align(icon, picker.opts.formatters.file.icon_width or 2)
    if not options.max_width or strwidth(icon) < options.max_width then
      ret[#ret + 1] = { icon, hl, virtual = true }
    end
  end
  local content_offset = Snacks.picker.highlight.offset(ret)

  local available = options.max_width and math.max(options.max_width - content_offset, 0) or nil
  local query = options.query or picker.matcher.pattern
  local positions = M.highlight_positions(query, path)
  local shown_filename, shown_dir, gap = fit_path(filename, dir, available, positions, options.align)

  if shown_filename ~= "" then
    ret[#ret + 1] = { shown_filename, picker_git.highlight(item, picker) or "SnacksPickerFile" }
  end
  if shown_dir ~= "" then
    ret[#ret + 1] = { string.rep(" ", gap) }
    ret[#ret + 1] = { shown_dir, "SnacksPickerDir" }
  end

  if gap ~= 1 or shown_filename ~= filename or shown_dir ~= dir then
    positions = M.highlight_positions(query, shown_dir .. "/" .. shown_filename, gap)
  end
  Snacks.picker.highlight.matches(ret, positions, content_offset)
  return ret
end

---@param item snacks.picker.Item
---@param picker snacks.Picker
---@return snacks.picker.Highlight[]
function M.format(item, picker)
  return M.format_path(item, picker, {
    max_width = picker_style.content_width(picker),
    align = true,
  })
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
