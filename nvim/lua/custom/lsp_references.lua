local file_picker = require("custom.file_picker")
local picker_git = require("custom.picker_git")
local snippet = require("custom.picker_snippet")
local picker_style = require("custom.picker_style")

local M = {}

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

-- Only pass the terms that actually match the path to the Files formatter.
-- In particular, a second term may be a call on the same source line.
local function path_query(item, matcher)
  if matcher.pattern == "" or item._usage_path_matched == false then return "" end
  if not matcher.mods then return matcher.pattern end
  local terms = {}
  for _, group in ipairs(matcher.mods) do
    for _, mod in ipairs(group) do
      if not mod.inverse and mod.field ~= "line" and matcher:_match(item, mod) then
        terms[#terms + 1] = mod.pattern
      end
    end
  end
  return table.concat(terms, "/")
end

local function code_positions(item, matcher)
  local line = item.line or ""
  if matcher.pattern ~= "" then
    if item._usage_code_matched == false or not matcher._usage_positions then return {} end
    local hits = matcher:_usage_positions({ text = line, line = line })
    local positions = vim.list_extend(hits.text or {}, hits.line or {})
    table.sort(positions)
    return positions
  end
  -- LSP ranges are zero-based byte columns with an exclusive end.
  local start, finish = item.pos, item.end_pos
  if start and finish and start[1] == finish[1] and start[2] < math.min(#line, finish[2]) then
    return vim.fn.range(start[2] + 1, math.min(#line, finish[2]))
  end
  return {}
end

---@param item snacks.picker.Item
---@param picker snacks.Picker
---@return snacks.picker.Highlight[]
function M.format(item, picker)
  local line_text, line_width = snippet.location(item)
  local width = picker_style.content_width(picker, line_width) or (vim.o.columns - line_width - 1)
  -- The line number already starts with one space.
  if line_text then width = math.max(0, width - 1) end
  local path = item.path or item.text or item.file or ""
  local name = vim.fs.basename(path)
  local query = path_query(item, picker.matcher)
  local positions = code_positions(item, picker.matcher)
  local name_hits = file_picker.highlight_positions(query, name)
  local show_dir = query ~= "" and (query:find("[/\\]") or #name_hits == 0)
  local has_code = (item.line or ""):find("%S") and width >= 10
  local path_width = width
  if has_code then
    local icon_width = picker.opts.icons.files.enabled == false and 0 or (picker.opts.formatters.file.icon_width or 2)
    path_width = show_dir and math.floor(width * (#positions > 0 and 0.6 or 0.7))
      or math.min(34, math.floor(width * 0.45))
    if #name_hits > 0 and not show_dir then
      local first, last = name_hits[1], name_hits[#name_hits]
      local needed = icon_width + vim.api.nvim_strwidth(name:sub(first, last))
        + (first > 1 and 1 or 0) + (last < #name and 1 or 0)
      path_width = math.max(path_width, math.min(width - 6, needed))
    end
    if #positions > 0 then
      local span = vim.api.nvim_strwidth(item.line:sub(positions[1], positions[#positions]))
      path_width = math.min(path_width, math.max(math.floor(width / 3), width - span - 4))
    end
    local offset = item._usage_group and item._usage_group.offset
    if offset and not show_dir then
      local hint = path:match("([^/]+)/", offset) or "."
      if icon_width + vim.api.nvim_strwidth(name .. "  " .. hint) <= path_width then
        path, show_dir = hint .. "/" .. name, true
      end
    end
  end
  local ret = file_picker.format_path(item, picker, {
    path = (show_dir or not has_code) and path or name,
    query = query,
    max_width = path_width,
    align = true,
  })
  if has_code then
    local used = Snacks.picker.highlight.offset(ret, { char_idx = true })
    ret[#ret + 1] = { string.rep(" ", path_width - used + 2) }
    snippet.append(ret, item.line, width - path_width - 2, positions, "SnacksPickerDesc", item)
  end
  if line_text then
    ret[#ret + 1] = {
      col = 0,
      virt_text = { { line_text, "SnacksPickerComment" } },
      virt_text_pos = "right_align",
      hl_mode = "combine",
    }
  end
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
  matcher._usage_positions = matcher.positions
  matcher.positions = function()
    return { text = {} }
  end
  -- The list normally matches the entire formatted row again, which can
  -- incorrectly join a filename prefix and an unrelated part of the call.
  if picker.list and picker.list.matcher then
    picker.list.matcher.positions = matcher.positions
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
  -- Share the first differing path segment between references with the
  -- same basename, so later results can disambiguate earlier ones too.
  local groups = {}
  local function prepare(item)
    M.prepare_item(item, ctx:cwd())
    local name = vim.fs.basename(item.path)
    local group = groups[name] or { path = item.path }
    if group.path ~= item.path then
      local i = 1
      while group.path:byte(i) == item.path:byte(i) do i = i + 1 end
      local offset = #(item.path:sub(1, i - 1):match("^.*[/_-]") or "") + 1
      group.offset = math.min(group.offset or offset, offset)
    end
    groups[name], item._usage_group = group, group
    return item
  end
  if opts.items then
    local items = ctx.filter:filter(opts.items)
    for _, item in ipairs(items) do
      prepare(item)
    end
    return items
  end
  local finder = opts.reference_target and references_at(opts.reference_target, opts, ctx)
    or require("snacks.picker.source.lsp").references(opts, ctx)
  return function(emit)
    finder(function(item)
      emit(prepare(item))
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
    preview = function(ctx)
      -- Snacks applies the LSP range to the preview buffer. If it lies past
      -- the line limit, reload the file with enough bytes for this reference.
      local file = ctx.picker.opts.previewers.file
      local start, finish = ctx.item.pos, ctx.item.end_pos
      local needed = math.max(start and start[2] or 0, finish and finish[2] or 0)
      if needed > file.max_line_length then
        file.max_line_length = math.max(needed, #ctx.item.line)
        ctx.prev = nil
      end
      Snacks.picker.preview.file(ctx)
      snippet.reveal(ctx)
    end,
    previewers = { file = { max_line_length = snippet.max_line_length } },
    jump = { tagstack = true, reuse_win = true },
    on_show = picker_git.attach,
    format = M.format,
    finder = M.finder,
    matcher = { on_match = M.on_match },
  })
end

return M
