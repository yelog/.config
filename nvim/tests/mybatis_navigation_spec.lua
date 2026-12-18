local config_root = vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:gsub("^@", "")))
vim.opt.rtp:prepend(config_root)
vim.opt.rtp:append(vim.fn.stdpath("data") .. "/lazy/snacks.nvim")
vim.cmd("filetype on")
_G.Snacks = require("snacks")

local nav = require("custom.mybatis_navigation")

local function assert_equal(actual, expected, message)
  if actual ~= expected then
    error((message or "values differ") .. ": expected " .. vim.inspect(expected) .. ", got " .. vim.inspect(actual))
  end
end

local java_lines = {
  "package com.example.order.mapper;",
  "import com.baomidou.mybatisplus.core.mapper.BaseMapper;",
  "@Mapper",
  "public interface OrderMapper extends BaseMapper<Order> {",
  "  List<Order> findByCustomerId(Long customerId);",
  "}",
}

local mapper = nav._parse_java(java_lines)
assert_equal(mapper.fqcn, "com.example.order.mapper.OrderMapper", "parse Mapper FQCN")
assert_equal(nav._parse_java({ "package com.example;", "class NotMapper {}" }), nil, "ignore non-Mapper Java")

local parsed_xml = nav._parse_xml({
  '<?xml version="1.0"?>',
  '<mapper namespace="com.example.order.mapper.OrderMapper">',
  '  <select id="findByCustomerId">select 1</select>',
  "</mapper>",
})
assert_equal(parsed_xml.namespace, "com.example.order.mapper.OrderMapper", "parse XML namespace")

assert_equal(nav._method_at(java_lines, 5), "findByCustomerId", "find Java method")
assert_equal(nav._method_at(java_lines, 5, 4), nil, "skip return type on the method line")
assert_equal(nav._method_at(java_lines, 5, 14), "findByCustomerId", "find Java method at the cursor")
assert_equal(nav._method_at({ "if (enabled) {" }, 1), nil, "ignore Java keyword")

local methods = nav._java_methods({
  "  List<Order> findByCustomerId(Long customerId);",
  "  int updateStatus(Long id, String status);",
  "  if (enabled) {",
})
assert_equal(methods[1].name, "findByCustomerId", "extract Mapper method")
assert_equal(methods[2].name, "updateStatus", "extract multiple Mapper methods")
assert_equal(#methods, 2, "ignore control-flow calls")

local xml_path = vim.fn.tempname()
vim.fn.writefile({
  '<mapper namespace="com.example.OrderMapper">',
  '  <select id="findByCustomerId" parameterType="long">',
  "    select 1",
  "  </select>",
  "</mapper>",
}, xml_path)
local statements = nav._statement_details({ xml_path })
assert_equal(#statements, 1, "parse XML statement")
assert_equal(statements[1].id, "findByCustomerId", "parse XML statement id")
assert_equal(statements[1].tag, "select", "parse XML statement tag")

local statement_locations = nav._statement_locations({ xml_path }, "findByCustomerId")
assert_equal(statement_locations[1].col, 14, "target XML id value")
vim.fn.delete(xml_path)

local single_quote_xml_path = vim.fn.tempname()
vim.fn.writefile({ "  <delete id='removeById'>delete from orders</delete>" }, single_quote_xml_path)
local single_quote_locations = nav._statement_locations({ single_quote_xml_path }, "removeById")
assert_equal(single_quote_locations[1].col, 14, "target single-quoted XML id value")
vim.fn.delete(single_quote_xml_path)

local java_path = vim.fn.tempname() .. ".java"
vim.fn.writefile({ "  List<Order> findByCustomerId(Long customerId);" }, java_path)
local method_locations = nav._java_method_locations({ java_path }, "findByCustomerId")
assert_equal(method_locations[1].col, 14, "target Java Mapper method name")
vim.fn.delete(java_path)

local target_path = vim.fn.tempname()
vim.fn.writefile({ '  <select id="findByCustomerId">' }, target_path)
vim.cmd.edit(vim.fn.fnameescape(target_path))
nav._choose({ { path = target_path, row = 1, col = statement_locations[1].col } }, "test cursor column")
assert_equal(vim.api.nvim_win_get_cursor(0)[2], 14, "open target at symbol column")
nav._choose({ { path = target_path, row = 1 } }, "test fallback column")
assert_equal(vim.api.nvim_win_get_cursor(0)[2], 0, "open fallback target at line start")
vim.fn.delete(target_path)

local root = vim.fn.tempname()
vim.fn.mkdir(root, "p")
root = vim.uv.fs_realpath(root)
local function write(relative, lines)
  local path = root .. "/" .. relative
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  vim.fn.writefile(lines, path)
  return path
end

write("pom.xml", { "<project/>" })
write("server/pom.xml", { "<project/>" })
local java = write("server/src/main/java/com/example/order/mapper/OrderMapper.java", java_lines)
local entity = write("common/src/main/java/com/example/Order.java", { "package com.example;", "public class Order {}" })
write("common/src/main/java/other/Order.java", { "package other;", "public class Order {}" })
local mapper_lines = {
  "<mapper",
  "  namespace='com.example.order.mapper.OrderMapper'>",
  "  <!-- <select id='findByCustomerId' resultType='com.example.Order'/> -->",
  "  <sql id='columns'>id</sql>",
  "  <select",
  '    id="findByCustomerId" resultType="com.example.Order">',
  "    SELECT <include refid='columns'/>",
  "    FROM orders",
  '    <where><include refid="other.Mapper.columns"/></where>',
  "  </select>",
  "  <sql id='unused'>id</sql>",
  "  <!-- <include refid='columns'/><include refid='unused'/> -->",
  "</mapper>",
}
local xml = write("server/src/main/resources/mapper/OrderMapper.xml", mapper_lines)
write("server/target/classes/mapper/OrderMapper.xml", mapper_lines)
local other = write("server/src/main/resources/mapper/Other.xml", {
  '<mapper namespace="other.Mapper">',
  '  <sql id="columns">name</sql>',
  "</mapper>",
})

local target = nav._mapper_method_from_location({
  uri = vim.uri_from_fname(java),
  range = { start = { line = 4, character = 14 } },
})
assert_equal(target.mapper.fqcn, mapper.fqcn, "resolve Mapper definition location")
assert_equal(target.method, "findByCustomerId", "resolve Mapper method definition location")
local compact = write("server/src/main/java/com/example/CompactMapper.java", {
  "package com.example;",
  "@Mapper interface CompactMapper { int first(); /* 备注 */ int second(); }",
})
local second = nav._mapper_method_from_location({
  targetUri = vim.uri_from_fname(compact),
  targetSelectionRange = { start = { line = 1, character = 60 } },
})
assert_equal(second.method, "second", "use the UTF-16 column to distinguish methods on the same line")

local function cursor(path, row, token, offset)
  vim.cmd.edit(vim.fn.fnameescape(path))
  local col = assert(vim.fn.getline(row):find(token, 1, true)) - 1 + (offset or 0)
  vim.api.nvim_win_set_cursor(0, { row, col })
end

local caller = write("server/src/main/java/com/example/OrderService.java", {
  "package com.example;",
  "class OrderService {",
  "  void run() {",
  "    mapper.findByCustomerId(1);",
  "    mapper.findByCustomerId(2);",
  "  }",
  "}",
})
local original_clients = vim.lsp.get_clients
local requests = {}
local references = {}
for _, row in ipairs({ 3, 4 }) do
  table.insert(references, {
    uri = vim.uri_from_fname(caller),
    range = { start = { line = row, character = 11 }, ["end"] = { line = row, character = 27 } },
  })
end
local client = {
  id = 100,
  name = "jdtls",
  wrapped = true,
  offset_encoding = "utf-16",
  supports_method = function()
    return true
  end,
  request = function(_, method, params, callback)
    table.insert(requests, { method = method, params = params, callback = callback })
    if method == "textDocument/references" then
      vim.schedule(function()
        callback(nil, references, { params = params })
      end)
    end
    return true, #requests
  end,
}
vim.lsp.get_clients = function(filter)
  if filter and filter.bufnr then
    local file = vim.api.nvim_buf_get_name(filter.bufnr)
    if file == java or file == caller then
      return { client }
    end
  end
  return original_clients(filter)
end

local function check_jump(action, path, row, token)
  assert(action(), "expected MyBatis to handle the cursor")
  assert_equal(vim.api.nvim_buf_get_name(0), path, "target path")
  assert_equal(vim.fn.line("."), row, "target row")
  assert_equal(vim.fn.col("."), vim.fn.getline(row):find(token, 1, true), "target column")
end

for _, pos in ipairs({
  { 3, "findByCustomerId" },
  { 4, "id=" },
  { 4, "columns", -1 },
  { 4, "columns", #"columns" },
  { 5, "select" },
  { 6, "id=" },
  { 6, "findByCustomerId", -1 },
  { 6, "findByCustomerId", #"findByCustomerId" },
  { 6, "resultType" },
  { 7, "refid" },
  { 8, "orders" },
  { 9, "where" },
  { 10, "select" },
  { 12, "columns" },
}) do
  cursor(xml, unpack(pos))
  assert(not nav.definition() and not nav.usages(), "skip non-symbol " .. vim.inspect(pos))
end
cursor(xml, 6, "findByCustomerId")
assert(vim.fn.bufloaded(java) == 0, "start from XML without opening the Mapper")
assert(nav.usages(), "gu on the statement id should query Java references")
local picker = assert(Snacks.picker.get({ source = "lsp_references", tab = false })[1])
vim.defer_fn(function()
  client._services_workspace_ready = true
end, 20)
assert(vim.wait(3000, function()
  return picker.shown and not picker:is_active()
end))
assert_equal(#requests, 1, "issue one reference query")
local params = requests[1].params
assert_equal(params.textDocument.uri, vim.uri_from_fname(java), "request references from the Java interface")
assert_equal(params.position.line, 4, "method line")
assert_equal(params.position.character, 14, "method column")
assert_equal(params.context.includeDeclaration, false, "skip the Java declaration")
assert_equal(#picker:items(), 2, "show both usage sites")
for _, item in ipairs(picker:items()) do
  assert_equal(item.file, caller, "only show callers")
  assert_equal(item.pos[2], 11, "preserve usage columns")
end
picker:close()
assert(vim.wait(1000, function()
  return vim.api.nvim_buf_get_name(0) == xml
end))
assert_equal(vim.fn.line("."), 6, "closing the picker should keep the XML location")
table.remove(references)
assert(nav.usages())
assert(
  vim.wait(3000, function()
    return vim.api.nvim_buf_get_name(0) == caller
  end),
  "auto-jump to a single usage"
)
assert_equal(vim.fn.line("."), 4, "jump to the correct call")
local resolved = { { uri = vim.uri_from_fname(java), range = { start = { line = 4, character = 14 } } } }
local fallback = 0
local function use_default()
  fallback = fallback + 1
end
assert(nav.implementation(use_default))
assert_equal(requests[3].method, "textDocument/definition", "resolve the Java call asynchronously")
vim.api.nvim_win_set_cursor(0, { 5, 12 })
requests[3].callback(nil, resolved)
assert_equal(vim.api.nvim_buf_get_name(0), caller, "ignore a stale definition after moving")
assert(nav.implementation(use_default))
requests[4].callback(nil, {})
assert_equal(fallback, 1, "ordinary calls should use the default implementation picker")
assert(nav.implementation(use_default))
requests[5].callback(nil, resolved)
assert_equal(vim.api.nvim_buf_get_name(0), xml, "jump from a Mapper call to the statement")
assert_equal(vim.fn.line("."), 6, "skip comments and target/classes")
vim.lsp.get_clients = original_clients

cursor(xml, 6, "findByCustomerId", #"findByCustomerId" - 1)
check_jump(nav.definition, java, 5, "findByCustomerId")
assert(not nav.definition() and not nav.usages(), "Java gd and gu should fall through to the normal mappings")
check_jump(nav.implementation, xml, 6, "findByCustomerId")
cursor(java, 5, "Order")
assert(not nav.implementation(), "a return type should not select the method's XML")
cursor(xml, 6, "com.example.Order", 3)
check_jump(nav.definition, entity, 2, "Order")
cursor(xml, 9, "other.Mapper.columns")
check_jump(nav.definition, other, 2, "columns")
assert(nav.usages(), "gu on a SQL fragment should find its qualified include")
assert(
  vim.wait(3000, function()
    return vim.api.nvim_buf_get_name(0) == xml and vim.fn.line(".") == 9
  end),
  "jump directly to a single include in another Mapper"
)
assert_equal(vim.fn.col("."), mapper_lines[9]:find("other.Mapper.columns", 1, true), "jump inside refid")

cursor(xml, 11, "unused")
local original_notify, warning = vim.notify, nil
vim.notify = function(message)
  warning = message
end
assert(nav.usages(), "unused fragments should not fall through to the LSP")
vim.notify = original_notify
assert(warning and warning:find("unused", 1, true), "identify the unused fragment")

local report = write("server/src/main/resources/mapper/Report.xml", {
  '<mapper namespace="report.Mapper">',
  '  <sql id="columns">title</sql>',
  '  <select id="local"><include refid="columns"/></select>',
  '  <select id="orders"><include refid="com.example.order.mapper.OrderMapper.columns"/></select>',
  "</mapper>",
})
local split = write("server/src/main/resources/mapper/Split.xml", {
  '<mapper namespace="com.example.order.mapper.OrderMapper">',
  '  <select id="summary"><include refid="columns"/></select>',
  "</mapper>",
})
cursor(xml, 7, "columns")
vim.api.nvim_buf_set_lines(0, 3, 3, false, { "  <!-- unsaved -->" })
check_jump(nav.definition, xml, 5, "columns")
assert(vim.bo.modified, "a local jump should preserve unsaved XML")
vim.api.nvim_buf_set_lines(0, 11, 11, false, { '  <sql id="nested">备注 <include refid="columns"/></sql>' })
local origin = vim.api.nvim_win_get_cursor(0)
assert(nav.usages(), "gu on a SQL fragment should list all matching includes")
local includes = assert(Snacks.picker.get({ source = "lsp_references", tab = false })[1])
assert(vim.wait(3000, function()
  return includes.shown and not includes:is_active()
end))
local expected = {
  [xml] = { [8] = "columns", [12] = "columns" },
  [report] = { [4] = mapper.fqcn .. ".columns" },
  [split] = { [2] = "columns" },
}
assert_equal(#includes:items(), 4, "exclude comments, generated files and other namespaces")
for _, item in ipairs(includes:items()) do
  local row, col = unpack(item.pos)
  local refid = assert(expected[item.file][row], "unexpected or duplicate include")
  assert_equal(item.line:sub(col + 1, item.end_pos[2]), refid, "select the exact refid value")
  expected[item.file][row] = nil
end
includes:close()
assert(
  vim.wait(1000, function()
    return vim.api.nvim_buf_get_name(0) == xml and vim.deep_equal(vim.api.nvim_win_get_cursor(0), origin)
  end),
  "canceling should keep the cursor on the fragment id"
)
assert(vim.bo.modified, "finding includes should preserve unsaved XML")
vim.fn.delete(root, "rf")

print("mybatis-navigation-tests: ok")
