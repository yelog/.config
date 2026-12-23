local M = {}
local file_picker = require("custom.file_picker")
local picker_git = require("custom.picker_git")
local picker_style = require("custom.picker_style")
local snippet = require("custom.picker_snippet")

local states = {}
local nbsp = "\194\160"
local toolbar_prefix = "Find in Files"
local toolbar_mask_limit = 36
local toolbar_items = {
  { action = "project_search_regex", key = "regex", label = ".* Regex", compact = ".*" },
  { action = "project_search_case", key = "case_sensitive", label = "Aa Case", compact = "Aa" },
  { action = "project_search_word", key = "whole_word", label = "W Word", compact = "W" },
  { action = "project_search_mask", key = "masks", label = "Mask", compact = "Mask" },
}
local config_root = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:gsub("^@", ""))))

local function project_key(cwd)
  return vim.fs.normalize(cwd or vim.uv.cwd() or ".")
end

function M.reset()
  states = {}
end

function M.state(cwd)
  local key = project_key(cwd)
  if not states[key] then
    states[key] = {
      regex = false,
      case_sensitive = false,
      whole_word = false,
      masks = {},
    }
  end
  return states[key]
end

function M.parse_masks(value)
  local masks = {}
  for mask in tostring(value or ""):gmatch("[^,]+") do
    mask = vim.trim(mask)
    if mask ~= "" then
      masks[#masks + 1] = mask
    end
  end
  return masks
end

function M.build_args(state, base)
  local args = vim.deepcopy(base or {})
  args[#args + 1] = state.case_sensitive and "--case-sensitive" or "--ignore-case"
  if state.whole_word then
    args[#args + 1] = "--word-regexp"
  end
  return args
end

function M.preserve_search(picker, filter)
  local raw = picker.input and picker.input.filter and picker.input.filter.search
  if type(raw) == "string" then
    filter.search = raw
  end
end

function M.result_summary(items)
  local files = {}
  for _, item in ipairs(items or {}) do
    if item.file then
      files[item.file] = true
    end
  end
  local matches = #(items or {})
  local file_count = vim.tbl_count(files)
  return string.format(
    "%d %s in %d %s",
    matches,
    matches == 1 and "match" or "matches",
    file_count,
    file_count == 1 and "file" or "files"
  )
end

local function set_title(picker, window, title)
  local win = picker.layout.wins[window]
  if win then
    win.meta.title_tpl = title
  end
end

local function option_chip(label, enabled)
  return {
    nbsp .. "[" .. label .. "]",
    enabled and "SnacksPickerSpecial" or "SnacksPickerComment",
  }
end

local function display_width(text)
  return vim.fn.strdisplaywidth(text or "")
end

local function truncate_display(text, width)
  if width <= 0 then
    return ""
  end
  if display_width(text) <= width then
    return text
  end
  if width == 1 then
    return "…"
  end
  return vim.fn.printf("%.*S", width - 1, text) .. "…"
end

local function toolbar_enabled(state, key)
  if key == "masks" then
    return #state.masks > 0
  end
  return state[key] == true
end

local function toolbar_labels(compact, mask_label)
  local labels = {}
  for index, item in ipairs(toolbar_items) do
    if item.key == "masks" then
      labels[index] = mask_label
    else
      labels[index] = compact and item.compact or item.label
    end
  end
  return labels
end

local function build_toolbar(state, prefix, labels)
  local chunks = {}
  local items = {}
  if prefix then
    chunks[#chunks + 1] = { toolbar_prefix, "SnacksPickerTitle" }
  end
  for index, item in ipairs(toolbar_items) do
    local chip = option_chip(labels[index], toolbar_enabled(state, item.key))
    chunks[#chunks + 1] = chip
    items[#items + 1] = { action = item.action, text = chip[1] }
  end
  local width = 2
  for _, chunk in ipairs(chunks) do
    width = width + display_width(chunk[1])
  end
  return {
    chunks = chunks,
    items = items,
    has_prefix = prefix,
    width = width,
  }
end

function M.toolbar_layout(state, width)
  width = width or math.huge
  local mask = #state.masks == 0 and "All files" or table.concat(state.masks, ", ")
  mask = mask:gsub("%s+", " ")
  local mask_text = truncate_display(mask, toolbar_mask_limit)
  local layout = build_toolbar(state, true, toolbar_labels(false, "Mask: " .. mask_text))
  if layout.width <= width then
    layout.fits = true
    return layout
  end

  local mask_chip_width = display_width(option_chip("Mask: " .. mask_text, true)[1])
  local mask_base_width = display_width(option_chip("Mask: ", true)[1])
  local available = width - (layout.width - mask_chip_width) - mask_base_width
  local fitted
  if available > 0 and display_width(mask) <= available then
    fitted = mask
  elseif available >= 4 then
    fitted = truncate_display(mask, available)
  end
  if fitted then
    local candidate = build_toolbar(state, true, toolbar_labels(false, "Mask: " .. fitted))
    if candidate.width <= width then
      candidate.fits = true
      return candidate
    end
  end

  local candidates = {
    build_toolbar(state, true, toolbar_labels(false, "Mask")),
    build_toolbar(state, true, toolbar_labels(true, "Mask")),
    build_toolbar(state, false, toolbar_labels(true, "Mask")),
  }
  for _, candidate in ipairs(candidates) do
    if candidate.width <= width then
      candidate.fits = true
      return candidate
    end
  end
  layout = candidates[#candidates]
  layout.fits = false
  return layout
end

function M.toolbar_regions(title, width, layout)
  if type(title) ~= "table" or type(layout) ~= "table" then
    return {}
  end
  width = tonumber(width)
  if not width or width <= 0 then
    return {}
  end
  local positions = {}
  local total = 0
  for index, chunk in ipairs(title) do
    local text = type(chunk) == "table" and chunk[1] or chunk
    local chunk_width = type(text) == "string" and display_width(text) or 0
    positions[index] = { text = text, width = chunk_width }
    total = total + chunk_width
  end
  if total <= 0 or total > width then
    return {}
  end
  local col = math.floor((width - total) / 2) + 1
  for _, position in ipairs(positions) do
    position.start_col = col
    col = col + position.width
  end
  local items = layout.items or {}
  local actions = {}
  for _, item in ipairs(items) do
    actions[item.text] = item.action
  end
  local regions = {}
  for _, position in ipairs(positions) do
    local action = actions[position.text]
    if action and position.width > 0 then
      regions[#regions + 1] = {
        action = action,
        text = position.text,
        start_col = position.start_col,
        end_col = position.start_col + position.width - 1,
      }
    end
  end
  local matched = #regions == #items
  if matched then
    for index, item in ipairs(items) do
      if regions[index].action ~= item.action then
        matched = false
        break
      end
    end
  end
  if matched then
    return regions
  end
  local anchor
  for index, position in ipairs(positions) do
    if items[1] and position.text == items[1].text then
      anchor = index
      break
    end
  end
  if not anchor then
    anchor = layout.has_prefix and 3 or 2
    if positions[1] and positions[1].text ~= " " then
      anchor = anchor - 1
    end
  end
  regions = {}
  for index, item in ipairs(items) do
    local position = positions[anchor + index - 1]
    if not position or position.width <= 0 then
      return {}
    end
    regions[#regions + 1] = {
      action = item.action,
      text = position.text,
      start_col = position.start_col,
      end_col = position.start_col + position.width - 1,
    }
  end
  return regions
end

function M.toolbar_hit(picker, mouse)
  if not picker or picker.closed or type(mouse) ~= "table" then
    return nil
  end
  local input = picker.input
  local input_win = input and input.win
  local winid = type(input_win) == "table" and input_win.win or input_win
  if type(winid) ~= "number" or mouse.winid ~= winid or mouse.winrow ~= 1 then
    return nil
  end
  if not vim.api.nvim_win_is_valid(winid) then
    return nil
  end
  local layout = picker._project_search_toolbar
  if not layout then
    return nil
  end
  local wincol = tonumber(mouse.wincol)
  if not wincol then
    return nil
  end
  local config = vim.api.nvim_win_get_config(winid)
  if config.title_pos ~= "center" or type(config.title) ~= "table" then
    return nil
  end
  local regions = M.toolbar_regions(config.title, vim.api.nvim_win_get_width(winid), layout)
  for _, region in ipairs(regions) do
    if wincol >= region.start_col and wincol <= region.end_col then
      return region.action
    end
  end
end

function M.handle_mouse(picker, key, mouse)
  local action = M.toolbar_hit(picker, mouse)
  if not action then
    return key
  end
  if key ~= "<LeftMouse>" then
    return ""
  end
  vim.schedule(function()
    if not picker.closed then
      picker:action(action)
    end
  end)
  return ""
end

local function window_width(panel)
  local win = panel and panel.win
  local winid = type(win) == "table" and win.win or win
  if type(winid) == "number" and vim.api.nvim_win_is_valid(winid) then
    return vim.api.nvim_win_get_width(winid)
  end
  return math.huge
end

function M.update_toolbar(picker)
  local state = picker.opts._project_search_state
  if not state then
    return
  end
  local layout = M.toolbar_layout(state, window_width(picker.input))
  picker._project_search_toolbar = layout
  set_title(picker, "input", layout.chunks)
  picker:update_titles()
end

function M.update_results(picker, loading)
  local summary = loading and "Searching..." or M.result_summary(picker.list.items)
  local title = { { "Results", "SnacksPickerTitle" } }
  local scope = picker.opts._project_search_scope
  if scope then
    title[#title + 1] = { nbsp .. "[" .. scope .. "]", "SnacksPickerSpecial" }
  end
  title[#title + 1] = { nbsp .. summary, "SnacksPickerTotals" }
  set_title(picker, "list", title)
  picker:update_titles()
end

local function rerun(picker)
  M.update_toolbar(picker)
  M.update_results(picker, true)
  picker.list:set_target()
  picker:find()
end

local function toggle(name)
  return function(picker)
    local state = picker.opts._project_search_state
    state[name] = not state[name]
    picker.opts[name] = state[name]
    rerun(picker)
  end
end

local function edit_mask(picker)
  local state = picker.opts._project_search_state
  vim.ui.input({
    prompt = "File mask (comma-separated): ",
    default = table.concat(state.masks, ", "),
  }, function(value)
    if value ~= nil and not picker.closed then
      state.masks = M.parse_masks(value)
      picker.opts.glob = vim.deepcopy(state.masks)
      rerun(picker)
    end
    if not picker.closed then
      picker:focus("input")
    end
  end)
end

local function configure(opts)
  local state = M.state(opts.cwd)
  opts._project_search_state = state
  opts._project_search_base_args = vim.deepcopy(opts.args or {})
  if opts.dirs and #opts.dirs == 1 then
    local path = opts.dirs[1]
    local scope = Snacks.picker.util.truncpath(path, 48, { cwd = opts.cwd })
    opts._project_search_scope = vim.fn.isdirectory(path) == 1 and scope .. "/" or scope
  end
  opts.regex = state.regex
  opts.case_sensitive = state.case_sensitive
  opts.whole_word = state.whole_word
  opts.glob = vim.deepcopy(state.masks)
  opts.matcher = vim.tbl_deep_extend("force", opts.matcher or {}, { ignorecase = true, smartcase = false })
  local filter = vim.tbl_extend("force", {}, opts.filter or {})
  local transform = filter.transform
  filter.transform = function(picker, current)
    M.preserve_search(picker, current)
    if transform then
      return transform(picker, current)
    end
  end
  opts.filter = filter
  return opts
end

local function finder(opts, ctx)
  local effective = vim.deepcopy(opts)
  effective.args = M.build_args(opts, opts._project_search_base_args)
  -- Keep late matches on long source lines without loading unbounded minified lines.
  table.insert(effective.args, 1, "--max-columns=" .. snippet.max_line_length)
  vim.list_extend(effective.args, {
    "--pre", config_root .. "/scripts/properties-search", "--pre-glob=*.properties",
  })
  return require("snacks.picker.source.grep").grep(effective, ctx)
end

local function result_path(picker, item)
  if not item.file or not vim.startswith(item.file, "/") then return item.file end
  local cwd = item.cwd or picker.opts.cwd or vim.uv.cwd()
  return vim.fs.relpath(cwd, item.file) or item.file
end

local function set_preview_title(picker, item)
  local relative = result_path(picker, item)
  item.title = relative

  if relative then
    local filename = vim.fn.fnamemodify(relative, ":t")
    local directory = vim.fn.fnamemodify(relative, ":h")
    local icon, icon_hl = Snacks.util.icon(filename, "file", {
      fallback = picker.opts.icons.files,
    })
    local width = window_width(picker.preview) - display_width(icon) - 3
    filename = truncate_display(filename, width)
    local title = {
      { icon .. " ", icon_hl },
      { filename, picker_git.highlight(item, picker) or "SnacksPickerFile" },
    }
    directory = file_picker.compact_dir(directory, width - display_width(filename) - 3)
    if directory ~= "." and directory ~= "" then
      title[#title + 1] = { string.rep(nbsp, 3) .. directory, "SnacksPickerComment" }
    end
    set_title(picker, "preview", title)
  end
end

local function on_show(picker)
  M.update_toolbar(picker)
  M.update_results(picker, picker:is_active())
  local input = picker.input
  local input_win = input and input.win
  local buf = type(input_win) == "table" and input_win.buf
  if type(buf) == "number" and vim.api.nvim_buf_is_valid(buf) and not picker._project_search_mouse then
    picker._project_search_mouse = true
    for _, key in ipairs({ "<LeftMouse>", "<2-LeftMouse>", "<3-LeftMouse>", "<4-LeftMouse>" }) do
      vim.keymap.set({ "i", "n" }, key, function()
        return M.handle_mouse(picker, key, vim.fn.getmousepos())
      end, {
        buffer = buf,
        expr = true,
        silent = true,
        nowait = true,
        desc = key == "<LeftMouse>" and "Project search toolbar click"
          or "Project search toolbar multi click",
      })
    end
  end
  if type(input_win) == "table" and type(input_win.on) == "function" and not picker._project_search_resize then
    picker._project_search_resize = true
    local scheduled = false
    local function refresh()
      if scheduled then
        return
      end
      scheduled = true
      vim.schedule(function()
        scheduled = false
        if not picker.closed and picker.shown then
          if picker.preview.item then set_preview_title(picker, picker.preview.item) end
          M.update_toolbar(picker)
        end
      end)
    end
    input_win:on("WinResized", refresh)
    input_win:on("VimResized", refresh)
  end
  if picker._project_search_attached then
    return
  end
  picker._project_search_attached = true
  picker_git.attach(picker, function(p)
    if p.preview.item then
      set_preview_title(p, p.preview.item)
      p:update_titles()
    end
  end)
  local previous = picker.matcher.opts.on_done
  picker.matcher.opts.on_done = function(...)
    if previous then
      previous(...)
    end
    vim.schedule(function()
      if not picker.closed then
        M.update_results(picker, false)
      end
    end)
  end
end

local function preview(ctx)
  local file = ctx.item.file
  set_preview_title(ctx.picker, ctx.item)
  Snacks.picker.preview.file(ctx)
  if file and file:match("%.properties$") then
    local buf = ctx.preview.win.buf
    -- File previews read raw bytes independently of Neovim's file converter.
    -- Decode once per preview; an already-loaded real buffer is already decoded.
    if ctx.item.buf ~= buf and vim.bo[buf].fileencoding ~= "java-properties"
      and vim.b[buf].java_properties_preview_tick ~= vim.b[buf].changedtick then
      local codec = require("custom.properties_codec")
      local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      for index, line in ipairs(lines) do lines[index] = codec.decode(line) end
      ctx.preview:set_lines(lines)
      vim.b[buf].java_properties_preview_tick = vim.b[buf].changedtick
      ctx.preview:loc()
    end
  end
  snippet.reveal(ctx)
end

local function format(item, picker)
  local line, line_width = snippet.location(item)
  local width = picker_style.content_width(picker, line_width) or (80 - line_width)
  local tail = {}
  local path = result_path(picker, item)
  -- Leave the snippet at least 24 cells. At narrow widths the preview
  -- title still identifies the file, so the list can omit its name.
  local path_width = math.min(math.floor(width * 0.4), width - 26)
  if path and path_width >= 10 then
    local name = truncate_display(vim.fs.basename(path), path_width)
    local dir = file_picker.compact_dir(vim.fs.dirname(path) or "", path_width - display_width(name) - 1)
    if dir ~= "." and dir ~= "" then
      tail[#tail + 1] = { dir .. "/", "SnacksPickerDir" }
      width = width - display_width(dir) - 1
    end
    tail[#tail + 1] = { name, picker_git.highlight(item, picker) or "SnacksPickerDesc" }
    width = width - display_width(name)
  end
  if line then tail[#tail + 1] = { line, "SnacksPickerComment" } end

  local ret = {}
  if item.line then
    snippet.append(ret, item.line, width - 2, item.positions or {}, "SnacksPickerFile")
  end
  if #tail > 0 then
    ret[#ret + 1] = {
      col = 0,
      virt_text = tail,
      virt_text_pos = "right_align",
      hl_mode = "combine",
    }
  end
  return ret
end

function M.source()
  local keys = {
    ["<A-x>"] = { "project_search_regex", mode = { "i", "n" } },
    ["<A-c>"] = { "project_search_case", mode = { "i", "n" } },
    ["<A-w>"] = { "project_search_word", mode = { "i", "n" } },
    ["<A-g>"] = { "project_search_mask", mode = { "i", "n" } },
  }
  return {
    auto_close = false,
    config = configure,
    finder = finder,
    preview = preview,
    previewers = { file = { max_line_length = snippet.max_line_length } },
    format = format,
    on_show = on_show,
    actions = {
      project_search_regex = toggle("regex"),
      project_search_case = toggle("case_sensitive"),
      project_search_word = toggle("whole_word"),
      project_search_mask = edit_mask,
    },
    win = {
      input = { keys = keys },
      list = { keys = keys },
    },
    layout = {
      layout = {
        box = "vertical",
        width = 0.8,
        height = 0.85,
        {
          box = "vertical",
          height = 0.4,
          { win = "input", height = 1, border = true, title = "{title}", title_pos = "center" },
          { win = "list", border = true, title = "Results", title_pos = "left" },
        },
        { win = "preview", height = 0.6, border = true, title = "{preview}", title_pos = "left" },
      },
    },
  }
end

function M.open(opts)
  return Snacks.picker.grep(opts or {})
end

return M
