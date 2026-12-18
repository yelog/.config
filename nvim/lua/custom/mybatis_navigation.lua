local M = {}
local syntax = require("custom.mybatis_treesitter")

local statement_tags = { select = true, insert = true, update = true, delete = true }
local type_attributes = {
  namespace = true,
  resultType = true,
  parameterType = true,
  type = true,
  javaType = true,
  ofType = true,
  typeHandler = true,
}

local function notify(message, level)
  vim.notify("MyBatis: " .. message, level or vim.log.levels.INFO)
end

local function read_file(path)
  local ok, lines = pcall(vim.fn.readfile, path)
  return ok and lines or nil
end

local function source_lines(path)
  local bufnr = vim.fn.bufnr(path)
  if bufnr > 0 and vim.api.nvim_buf_is_loaded(bufnr) then
    return vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  end
  return read_file(path) or {}
end

local function java_package(lines)
  for _, line in ipairs(lines) do
    local name = line:match("^%s*package%s+([%w_%.]+)%s*;")
    if name then
      return name
    end
  end
end

local function parse_java(lines)
  local package_name = java_package(lines)
  local interface_name
  local is_mapper = false

  for _, line in ipairs(lines) do
    interface_name = interface_name or line:match("%f[%w]interface%s+([%w_]+)")
    is_mapper = is_mapper or line:match("@Mapper") ~= nil or line:match("extends%s+BaseMapper%s*<") ~= nil
  end

  if not package_name or not interface_name or not is_mapper then
    return nil
  end
  return { fqcn = package_name .. "." .. interface_name, interface_name = interface_name }
end

local function parse_xml(lines)
  local attributes = syntax.xml_attributes(lines)
  for _, attribute in ipairs(attributes) do
    if attribute.tag == "mapper" and attribute.name == "namespace" then
      return { namespace = attribute.value, attributes = attributes }
    end
  end
end

local function symbol_at(symbols, row, col)
  for _, symbol in ipairs(symbols) do
    if symbol.row == row and (col == nil or (col >= symbol.col and col < symbol.end_col)) then
      return symbol
    end
  end
end

local function method_at(lines, row, col)
  local method = symbol_at(syntax.java_methods(lines), row, col)
  return method and method.name
end

local function maven_root(path)
  local start = vim.fs.dirname(path)
  local poms = vim.fs.find("pom.xml", { upward = true, path = start })
  if #poms == 0 then
    return nil
  end
  local root = vim.fs.dirname(poms[1])
  while true do
    local parent = vim.fs.dirname(root)
    if parent == root or vim.fn.filereadable(parent .. "/pom.xml") == 0 then
      return root
    end
    root = parent
  end
end

local function rg(pattern, root, glob)
  local result = vim.fn.systemlist({ "rg", "-l", "-F", "-g", glob, "-g", "!**/target/**", "--", pattern, root })
  return vim.v.shell_error == 0 and result or {}
end

local function xml_for_namespace(root, fqcn)
  local candidates = rg(fqcn, root, "*.xml")
  local matches = {}
  for _, path in ipairs(candidates) do
    local parsed = parse_xml(source_lines(path))
    if parsed and parsed.namespace == fqcn then
      table.insert(matches, path)
    end
  end
  return matches
end

local function java_for_namespace(root, fqcn)
  local package_name, class_name = fqcn:match("^([%w_%.]+)%.([%w_]+)$")
  if not package_name then
    return {}
  end
  local candidates = rg("package", root, class_name .. ".java")
  local matches = {}
  for _, path in ipairs(candidates) do
    local parsed = parse_java(source_lines(path))
    if parsed and parsed.fqcn == fqcn then
      table.insert(matches, path)
    end
  end
  return matches
end

local function location(path, symbol, name)
  return { path = path, row = symbol.row, col = symbol.col, label = path .. ":" .. symbol.row .. "  " .. name }
end

local function statement_locations(paths, id, tag)
  local matches = {}
  for _, path in ipairs(paths) do
    for _, attr in ipairs(syntax.xml_attributes(source_lines(path))) do
      local matches_tag = tag == attr.tag or (not tag and statement_tags[attr.tag])
      if matches_tag and attr.name == "id" and (not id or attr.value == id) then
        local item = location(path, attr, attr.value)
        item.tag, item.id = attr.tag, attr.value
        table.insert(matches, item)
      end
    end
  end
  return matches
end

local function java_method_locations(paths, id)
  local matches = {}
  for _, path in ipairs(paths) do
    for _, method in ipairs(syntax.java_methods(source_lines(path))) do
      if method.name == id then
        table.insert(matches, location(path, method, id))
      end
    end
  end
  return matches
end

local function java_type_locations(root, fqcn)
  local package_name, class_name = fqcn:match("^([%w_%.]+)%.([%w_$]+)$")
  if not package_name then
    return {}
  end
  local outer = class_name:match("^[%w_]+")
  local name = class_name:match("[%w_]+$")
  if not outer or not name then
    return {}
  end
  local matches = {}
  for _, path in ipairs(rg("package", root, outer .. ".java")) do
    local lines = source_lines(path)
    if java_package(lines) == package_name then
      for _, symbol in ipairs(syntax.java_types(lines)) do
        if symbol.name == name then
          table.insert(matches, location(path, symbol, name))
        end
      end
    end
  end
  return matches
end

local function jump(target)
  local pos = { line = target.row - 1, character = target.col or 0 }
  vim.lsp.util.show_document({
    uri = vim.uri_from_fname(target.path),
    range = { start = pos, ["end"] = pos },
  }, "utf-8", { focus = true, reuse_win = true })
end

local function choose(locations, prompt, action)
  if #locations == 0 then
    return false
  end
  local open = action or jump
  if #locations == 1 then
    open(locations[1])
  else
    vim.ui.select(locations, {
      prompt = prompt,
      format_item = function(item)
        return item.label
      end,
    }, function(item)
      if item then
        open(item)
      end
    end)
  end
  return true
end

local function xml_context()
  if vim.bo.filetype ~= "xml" then
    return
  end
  local path = vim.api.nvim_buf_get_name(0)
  local root = path ~= "" and maven_root(path) or nil
  if not root then
    return
  end
  local mapper = parse_xml(vim.api.nvim_buf_get_lines(0, 0, -1, false))
  if not mapper then
    return
  end
  local attr = symbol_at(mapper.attributes, unpack(vim.api.nvim_win_get_cursor(0)))
  if attr then
    return { root = root, namespace = mapper.namespace, path = path, attr = attr }
  end
end

local function mapper_method_from_location(location, encoding)
  local uri = location.uri or location.targetUri
  local range = location.range or location.targetSelectionRange or location.targetRange
  if not uri or not range then
    return nil
  end
  local path = vim.uri_to_fname(uri)
  if path:sub(-5) ~= ".java" then
    return nil
  end
  local lines = source_lines(path)
  local mapper = parse_java(lines)
  local row = range.start.line + 1
  if not mapper or not lines[row] then
    return nil
  end
  local col = vim.str_byteindex(lines[row], encoding or "utf-16", range.start.character, false)
  local method = method_at(lines, row, col > 0 and col or nil)
  if method then
    return { mapper = mapper, method = method }
  end
end

local function call_site_targets(root, result, encoding)
  local targets = {}
  if type(result) ~= "table" then
    return targets
  end
  local locations = (result.uri or result.targetUri) and { result } or result
  for _, loc in ipairs(locations) do
    local target = mapper_method_from_location(loc, encoding)
    if target then
      local paths = xml_for_namespace(root, target.mapper.fqcn)
      vim.list_extend(targets, statement_locations(paths, target.method))
    end
  end
  return targets
end

local function call_site_implementation(root, fallback)
  local bufnr, win = vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_win()
  local client = vim.lsp.get_clients({ bufnr = bufnr, name = "jdtls", method = "textDocument/definition" })[1]
  if not client then
    return false
  end
  local cursor, tick = vim.api.nvim_win_get_cursor(win), vim.api.nvim_buf_get_changedtick(bufnr)
  local params = vim.lsp.util.make_position_params(win, client.offset_encoding)
  return client:request("textDocument/definition", params, function(_, result)
    if
      vim.api.nvim_get_current_win() ~= win
      or vim.api.nvim_get_current_buf() ~= bufnr
      or vim.api.nvim_buf_get_changedtick(bufnr) ~= tick
      or not vim.deep_equal(vim.api.nvim_win_get_cursor(win), cursor)
    then
      return
    end
    local targets = call_site_targets(root, result, client.offset_encoding)
    if not choose(targets, "MyBatis implementation") and fallback then
      fallback()
    end
  end, bufnr)
end

local function mapper_methods(context)
  return java_method_locations(java_for_namespace(context.root, context.namespace), context.attr.value)
end

local function sql_reference(namespace, value)
  local prefix, id = value:match("^(.+)%.([^.]+)$")
  return prefix or namespace, id or value
end

local function sql_fragments(context)
  local namespace, id = sql_reference(context.namespace, context.attr.value)
  if namespace == context.namespace then
    local matches = statement_locations({ context.path }, id, "sql")
    if #matches > 0 then
      return matches
    end
  end
  return statement_locations(xml_for_namespace(context.root, namespace), id, "sql")
end

local function sql_usage_files(context)
  local paths = rg(context.namespace, context.root, "*.xml")
  local buffers = {}
  for _, buf in ipairs(vim.fn.getbufinfo({ bufloaded = 1 })) do
    local path = buf.name
    if vim.startswith(path, context.root .. "/") and path:match("%.xml$") and not path:find("/target/", 1, true) then
      buffers[path] = buf.bufnr
      if (buf.changed == 1 or path == context.path) and not vim.tbl_contains(paths, path) then
        table.insert(paths, path)
      end
    end
  end
  table.sort(paths)
  return paths, buffers
end

local function sql_usages(context)
  local paths, buffers = sql_usage_files(context)
  local items = {}
  for _, path in ipairs(paths) do
    local lines = source_lines(path)
    local mapper = parse_xml(lines)
    for _, attr in ipairs(mapper and mapper.attributes or {}) do
      if attr.tag == "include" and attr.name == "refid" then
        local namespace, id = sql_reference(mapper.namespace, attr.value)
        if namespace == context.namespace and id == context.attr.value then
          table.insert(items, {
            file = path,
            buf = buffers[path],
            line = lines[attr.row],
            pos = { attr.row, attr.col },
            end_pos = { attr.row, attr.end_col },
          })
        end
      end
    end
  end
  if #items == 0 then
    notify("未找到 SQL 片段 " .. context.attr.value .. " 的引用", vim.log.levels.WARN)
  else
    require("custom.lsp_references").open({ items = items, cwd = context.root })
  end
end

function M.definition()
  local context = xml_context()
  if not context then
    return false
  end
  local attr = context.attr
  local targets
  if statement_tags[attr.tag] and attr.name == "id" then
    targets = mapper_methods(context)
  elseif attr.tag == "include" and attr.name == "refid" then
    targets = sql_fragments(context)
  elseif type_attributes[attr.name] and attr.value:match("^[%w_%.]+%.[%w_$]+$") then
    targets = java_type_locations(context.root, attr.value)
  else
    return false
  end
  if not choose(targets, "MyBatis definition") then
    notify("未找到定义 " .. attr.value, vim.log.levels.WARN)
  end
  return true
end

function M.implementation(fallback)
  if vim.bo.filetype ~= "java" then
    return false
  end
  local path = vim.api.nvim_buf_get_name(0)
  local root = path ~= "" and maven_root(path) or nil
  if not root then
    return false
  end
  local kind, method = syntax.java_method_at_cursor()
  if kind == "call" then
    return call_site_implementation(root, fallback)
  end
  if not method then
    return false
  end
  local mapper = parse_java(vim.api.nvim_buf_get_lines(0, 0, -1, false))
  if not mapper then
    return false
  end
  return choose(statement_locations(xml_for_namespace(root, mapper.fqcn), method), "MyBatis implementation")
end

local function java_usages(target)
  local bufnr = vim.fn.bufadd(target.path)
  vim.fn.bufload(bufnr)
  if vim.bo[bufnr].filetype == "" then
    vim.bo[bufnr].filetype = "java"
  end
  local client = vim.lsp.get_clients({ bufnr = bufnr, name = "jdtls", _uninitialized = true })[1]
  if not client then
    notify("Java Mapper 未连接 JDTLS，请检查 :LspInfo", vim.log.levels.WARN)
    return
  end
  require("custom.lsp_references").open({
    target = {
      bufnr = bufnr,
      row = target.row,
      col = target.col,
      ready = function()
        return client._services_workspace_ready
      end,
    },
  })
end

function M.usages()
  local context = xml_context()
  if not context or context.attr.name ~= "id" then
    return false
  end
  if context.attr.tag == "sql" then
    sql_usages(context)
    return true
  end
  if not statement_tags[context.attr.tag] then
    return false
  end
  if not choose(mapper_methods(context), "MyBatis Mapper method", java_usages) then
    notify("未找到 Mapper 方法 " .. context.attr.value, vim.log.levels.WARN)
  end
  return true
end

M._parse_java = parse_java
M._parse_xml = parse_xml
M._method_at = method_at
M._mapper_method_from_location = mapper_method_from_location
M._java_methods = syntax.java_methods
M._statement_details = statement_locations
M._statement_locations = statement_locations
M._java_method_locations = java_method_locations
M._choose = choose
M._maven_root = maven_root
M._xml_for_namespace = xml_for_namespace
M._java_for_namespace = java_for_namespace
M._read_file = read_file
M._source_lines = source_lines
M._sql_reference = sql_reference

return M
