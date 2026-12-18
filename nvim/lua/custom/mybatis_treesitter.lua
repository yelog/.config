local M = {}

local statements = { select = true, insert = true, update = true, delete = true, sql = true, selectKey = true }
local dynamic_tags = {
  where = true, set = true, trim = true, ["if"] = true, foreach = true,
  choose = true, when = true, otherwise = true,
}

local function parse(lines, language)
  if not vim.treesitter.language.add(language) then
    return nil
  end
  local source = table.concat(lines, "\n")
  local parser = vim.treesitter.get_string_parser(source, language)
  return parser:parse()[1]:root(), source
end

function M.xml_attributes(lines)
  local root, source = parse(lines, "xml")
  if not root then
    return {}
  end
  local query = vim.treesitter.query.parse(
    "xml",
    [[
    [
      (STag (Name) @tag (Attribute (Name) @name (AttValue) @value))
      (EmptyElemTag (Name) @tag (Attribute (Name) @name (AttValue) @value))
    ]
  ]]
  )
  local attributes = {}
  for _, match in query:iter_matches(root, source) do
    local tag, name, value = match[1][1], match[2][1], match[3][1]
    local row, col, end_row, end_col = value:range()
    if row == end_row and end_col > col + 2 then
      table.insert(attributes, {
        tag = vim.treesitter.get_node_text(tag, source),
        name = vim.treesitter.get_node_text(name, source),
        value = vim.treesitter.get_node_text(value, source):sub(2, -2),
        row = row + 1,
        col = col + 1,
        end_col = end_col - 1,
      })
    end
  end
  return attributes
end

local function java_names(lines, pattern)
  local root, source = parse(lines, "java")
  if not root then
    return {}
  end
  local names = {}
  for _, node in vim.treesitter.query.parse("java", pattern):iter_captures(root, source) do
    local row, col, _, end_col = node:range()
    local name = vim.treesitter.get_node_text(node, source)
    table.insert(names, { name = name, row = row + 1, col = col, end_col = end_col })
  end
  return names
end

function M.java_methods(lines)
  return java_names(lines, "(method_declaration name: (identifier) @name)")
end

function M.java_method_at_cursor()
  local parser = vim.treesitter.get_parser(0, "java")
  if not parser then
    return
  end
  parser:parse()
  local node = vim.treesitter.get_node({ ignore_injections = true })
  local parent = node and node:parent()
  if not parent or node:type() ~= "identifier" then
    return
  end
  local kind = parent:type()
  if kind == "method_reference" or (kind == "method_invocation" and parent:field("name")[1] == node) then
    return "call"
  end
  if kind == "method_declaration" and parent:field("name")[1] == node then
    return "declaration", vim.treesitter.get_node_text(node, 0)
  end
end

function M.java_types(lines)
  return java_names(
    lines,
    [[
    [
      (class_declaration name: (identifier) @name)
      (interface_declaration name: (identifier) @name)
      (enum_declaration name: (identifier) @name)
      (record_declaration name: (identifier) @name)
    ]
  ]]
  )
end

function M.setup()
  vim.treesitter.query.add_predicate("mybatis-sql?", function(match, _, source, predicate)
    local nodes = match[predicate[2]]
    if not nodes or #nodes == 0 then return false end
    for _, node in ipairs(nodes) do
      local in_statement, in_mapper = false, false
      local parent = node:parent()
      while parent do
        if parent:type() == "element" then
          local start_tag = parent:named_child(0)
          local name_node = start_tag and start_tag:named_child(0)
          local name = name_node and vim.treesitter.get_node_text(name_node, source)
          if name == "mapper" then
            in_mapper = parent:parent() ~= nil and parent:parent():type() == "document"
            break
          elseif statements[name] then
            in_statement = true
          elseif not dynamic_tags[name] then
            return false
          end
        end
        parent = parent:parent()
      end
      if not (in_statement and in_mapper) then return false end
    end
    return true
  end, { force = true })
end

return M
