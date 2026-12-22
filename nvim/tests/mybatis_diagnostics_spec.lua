-- Run with: nvim --headless -u NONE -i NONE -l nvim/tests/mybatis_diagnostics_spec.lua
local config = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.runtimepath:prepend(config)
vim.opt.runtimepath:prepend(vim.fn.stdpath("data") .. "/site")

local diagnostics = require("custom.mybatis_diagnostics")
local navigation = require("custom.mybatis_navigation")

local function assert_equal(actual, expected, message)
  if actual ~= expected then
    error((message or "values differ") .. ": expected " .. vim.inspect(expected) .. ", got " .. vim.inspect(actual))
  end
end

assert_equal(diagnostics.classify("addOrder"), "insert", "add methods use insert")
assert_equal(diagnostics.classify("insertOrder"), "insert", "insert methods use insert")
assert_equal(diagnostics.classify("delOrder"), "delete", "del methods use delete")
assert_equal(diagnostics.classify("deleteOrder"), "delete", "delete methods use delete")
assert_equal(diagnostics.classify("queryOrder"), "select", "query methods use select")
assert_equal(diagnostics.classify("getOrder"), "select", "get methods use select")
assert_equal(diagnostics.classify("selectOrder"), "select", "select methods use select")
assert_equal(diagnostics.classify("rebuildOrder"), nil, "unknown methods are not guessed")

local missing = diagnostics.build_diagnostics({
  { name = "addOrder", row = 2, col = 2, end_col = 10 },
  { name = "queryOrder", row = 3, col = 2, end_col = 12 },
  { name = "deleteOrder", row = 4, col = 2, end_col = 13 },
}, {
  { id = "queryOrder", tag = "select" },
})
assert_equal(#missing, 2, "only missing statements produce diagnostics")
assert_equal(missing[1].user_data.tag, "insert", "diagnostic stores generated tag")
assert_equal(missing[2].user_data.tag, "delete", "diagnostic stores delete tag")
assert_equal(missing[1].severity, vim.diagnostic.severity.ERROR, "missing statement is an error")

local function fragment_document(path, lines)
  local parsed = assert(navigation._parse_xml(lines), "fixture should contain a Mapper namespace")
  return { path = path, namespace = parsed.namespace, attributes = parsed.attributes }
end

local fragment_documents = {
  fragment_document("/repo/A.xml", {
    '<mapper namespace="com.example.A">',
    '  <sql id="controllerSql">id</sql>',
    '  <sql id="helper">id</sql>',
    '  <select id="list">',
    '    <include refid="helper"/>',
    '    <include refid="nested"/>',
    '    <!-- <include refid="controllerSql"/> -->',
    '    <include refid="missingFragment"/>',
    "  </select>",
    '  <sql id="nested"><include refid="helper"/></sql>',
    "</mapper>",
  }),
  fragment_document("/repo/B.xml", {
    '<mapper namespace="com.example.B">',
    '  <sql id="controllerSql">id</sql>',
    '  <sql id="shared">id</sql>',
    '  <select id="list"><include refid="shared"/></select>',
    "</mapper>",
  }),
  fragment_document("/repo/C.xml", {
    '<mapper namespace="com.example.C">',
    '  <select id="cross">',
    '    <include refid="com.example.A.helper"/>',
    '    <include refid="com.example.B.controllerSql"/>',
    '    <include refid="com.example.B.missing"/>',
    "  </select>",
    "</mapper>",
  }),
}
local fragments = diagnostics.build_fragment_diagnostics(fragment_documents)
local a_fragments = fragments["/repo/A.xml"]
assert_equal(#a_fragments, 2, "diagnose only the unused fragment and unresolved include")
assert_equal(a_fragments[1].lnum, 1, "unused fragment line")
assert_equal(a_fragments[1].col, 11, "diagnostic starts inside the id quotes")
assert_equal(a_fragments[1].end_col, 24, "diagnostic ends before the closing quote")
assert_equal(a_fragments[1].severity, vim.diagnostic.severity.WARN, "unused fragments are warnings")
assert_equal(a_fragments[1].code, "unused-mybatis-sql-fragment", "unused fragment diagnostic code")
assert_equal(a_fragments[1].message, 'not used: <sql id="controllerSql">', "show not used")
assert_equal(a_fragments[1].source, "mybatis", "diagnostic source")
assert_equal(a_fragments[2].lnum, 7, "unresolved include line")
assert_equal(a_fragments[2].severity, vim.diagnostic.severity.ERROR, "unresolved includes are errors")
assert_equal(a_fragments[2].code, "unresolved-mybatis-include", "unresolved include diagnostic code")
assert(a_fragments[2].message:find("missingFragment", 1, true), "identify the unresolved refid")
assert_equal(#fragments["/repo/B.xml"], 0, "same-named fragments belong to their own namespace")
local c_fragments = fragments["/repo/C.xml"]
assert_equal(#c_fragments, 1, "qualified fragments resolve in their target namespaces")
assert_equal(c_fragments[1].lnum, 4, "qualified missing include line")
assert(c_fragments[1].message:find("com.example.B.missing", 1, true), "identify the qualified refid")

local dynamic_fragments = diagnostics.build_fragment_diagnostics({
  fragment_document("/repo/D.xml", {
    '<mapper namespace="com.example.D">',
    '  <sql id="dynamicFragment">id</sql>',
    '  <select id="dynamic">',
    '    <include refid="${fragmentName}"/>',
    '    <include refid="missingStatic"/>',
    "  </select>",
    "</mapper>",
  }),
})
assert_equal(#dynamic_fragments["/repo/D.xml"], 1, "dynamic references should not produce false warnings")
assert_equal(
  dynamic_fragments["/repo/D.xml"][1].code,
  "unresolved-mybatis-include",
  "static unresolved references are still checked"
)

local lines = {
  '<mapper namespace="com.example.OrderMapper">',
  '  <select id="queryOrder">select 1</select>',
  "  </mapper>",
}
local row = diagnostics._insert_lines(lines, "insert", "addOrder")
assert_equal(row, 3, "insert before mapper closing tag")
assert_equal(lines[3], '  <insert id="addOrder">', "generated opening tag")
assert_equal(lines[4], "    <!-- TODO: implement SQL -->", "generated SQL placeholder")
assert_equal(lines[5], "  </insert>", "generated closing tag")
assert_equal(lines[6], "  </mapper>", "preserve mapper closing tag")

local root = vim.fn.tempname()
vim.fn.mkdir(root .. "/src/main/java/com/example", "p")
vim.fn.mkdir(root .. "/src/main/resources", "p")
vim.fn.writefile({ "<project/>" }, root .. "/pom.xml")
local java_path = root .. "/src/main/java/com/example/OrderMapper.java"
local xml_path = root .. "/src/main/resources/OrderMapper.xml"
vim.fn.writefile({
  "package com.example;",
  "@Mapper",
  "public interface OrderMapper {",
  "  Order addOrder(Order order);",
  "}",
}, java_path)
vim.fn.writefile({
  '<mapper namespace="com.example.OrderMapper">',
  "  </mapper>",
}, xml_path)
vim.cmd("edit " .. vim.fn.fnameescape(java_path))
vim.bo.filetype = "java"
local generated_diagnostics = diagnostics.refresh(0)
assert_equal(#generated_diagnostics, 1, "refresh detects missing XML statement")
assert_equal(diagnostics.generate(generated_diagnostics[1], 0), true, "generate missing XML statement")
assert_equal(#diagnostics.refresh(0), 0, "generation clears the Mapper diagnostic")
local generated_xml = vim.fn.readfile(xml_path)
assert_equal(generated_xml[2], '  <insert id="addOrder">', "write generated XML opening tag")
vim.fn.delete(root, "rf")

vim.diagnostic.config({
  virtual_text = {
    spacing = 2,
    severity = vim.diagnostic.severity.ERROR,
    source = "if_many",
    prefix = "●",
  },
  signs = { severity = { min = vim.diagnostic.severity.WARN } },
  underline = true,
})
diagnostics.setup()

local xml_root = vim.fn.tempname()
vim.fn.mkdir(xml_root .. "/mapper", "p")
vim.fn.mkdir(xml_root .. "/target/classes/mapper", "p")
vim.fn.writefile({ "<project/>" }, xml_root .. "/pom.xml")
local mapper_a = xml_root .. "/mapper/A.xml"
local mapper_b = xml_root .. "/mapper/B.xml"
local mapper_a_lines = {
  '<mapper namespace="com.example.A">',
  '  <sql id="controllerSql">id</sql>',
  '  <sql id="unused">id</sql>',
  '  <select id="list">',
  '    <include refid="controllerSql"/>',
  '    <include refid="missingFragment"/>',
  "  </select>",
  "</mapper>",
}
local mapper_b_lines = {
  '<mapper namespace="com.example.B">',
  '  <sql id="controllerSql">id</sql>',
  '  <select id="local">',
  '    <include refid="controllerSql"/>',
  "  </select>",
  "</mapper>",
}
vim.fn.writefile(mapper_a_lines, mapper_a)
vim.fn.writefile(mapper_b_lines, mapper_b)
vim.fn.writefile({
  '<mapper namespace="com.example.A">',
  '  <sql id="missingFragment">generated</sql>',
  "</mapper>",
}, xml_root .. "/target/classes/mapper/A.xml")

local function xml_diagnostics(bufnr)
  return vim.diagnostic.get(bufnr, { namespace = diagnostics._xml_namespace })
end

vim.cmd.edit(vim.fn.fnameescape(mapper_a))
local mapper_a_buf = vim.api.nvim_get_current_buf()
vim.bo.filetype = "xml"
vim.api.nvim_exec_autocmds("FileType", { buffer = mapper_a_buf, modeline = false })
local a_items = xml_diagnostics(mapper_a_buf)
table.sort(a_items, function(left, right)
  return left.lnum < right.lnum
end)
assert_equal(#a_items, 2, "opening a Mapper XML should diagnose its fragments")
assert_equal(a_items[1].code, "unused-mybatis-sql-fragment", "detect an unused fragment in the buffer")
assert_equal(a_items[2].code, "unresolved-mybatis-include", "ignore definitions under target/classes")
local fragment_virtual_text = {}
local rendered = vim.api.nvim_get_namespaces()["nvim.mybatis-xml-fragments.diagnostic.virtual_text"]
assert(rendered, "warning virtual text namespace should exist")
for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(mapper_a_buf, rendered, 0, -1, { details = true })) do
  for _, chunk in ipairs(mark[4].virt_text or {}) do
    table.insert(fragment_virtual_text, chunk[1])
  end
end
local rendered_text = table.concat(fragment_virtual_text)
assert(rendered_text:find("not used", 1, true), "render unused warnings despite the global ERROR-only virtual text")
assert(rendered_text:find("SQL fragment not found", 1, true), "render unresolved include errors")

vim.api.nvim_buf_set_lines(mapper_a_buf, 7, 7, false, { '  <sql id="missingFragment">generated</sql>' })
vim.api.nvim_exec_autocmds("TextChanged", { buffer = mapper_a_buf, modeline = false })
local after_edit = xml_diagnostics(mapper_a_buf)
assert_equal(#after_edit, 1, "unsaved definitions should resolve includes immediately")
assert_equal(after_edit[1].code, "unused-mybatis-sql-fragment", "only the unused warning remains")

vim.cmd.edit(vim.fn.fnameescape(mapper_b))
local mapper_b_buf = vim.api.nvim_get_current_buf()
vim.bo.filetype = "xml"
vim.api.nvim_exec_autocmds("FileType", { buffer = mapper_b_buf, modeline = false })
assert_equal(#xml_diagnostics(mapper_b_buf), 0, "locally used fragments are clean in another namespace")
vim.api.nvim_buf_set_lines(mapper_b_buf, 5, 5, false, { '  <include refid="com.example.A.unused"/>' })
vim.api.nvim_exec_autocmds("TextChanged", { buffer = mapper_b_buf, modeline = false })
assert_equal(#xml_diagnostics(mapper_a_buf), 0, "a qualified unsaved include should clear another buffer's warning")
assert_equal(#xml_diagnostics(mapper_b_buf), 0, "qualified unsaved includes should resolve")
assert_equal(#vim.fn.readfile(mapper_a), 8, "project indexing should use unsaved buffers without writing disk")
assert_equal(#vim.fn.readfile(mapper_b), 6, "editing another buffer should remain unsaved")

local mapper_c = xml_root .. "/mapper/C.xml"
vim.api.nvim_buf_set_lines(mapper_b_buf, 6, 6, false, { '  <include refid="com.example.A.late"/>' })
vim.api.nvim_exec_autocmds("TextChanged", { buffer = mapper_b_buf, modeline = false })
local late_diagnostics = xml_diagnostics(mapper_b_buf)
assert_equal(#late_diagnostics, 1, "a missing qualified definition should be diagnosed")
assert_equal(late_diagnostics[1].code, "unresolved-mybatis-include", "expected unresolved qualified include")
vim.fn.writefile({
  '<mapper namespace="com.example.A">',
  '  <sql id="late">id</sql>',
  "</mapper>",
}, mapper_c)
diagnostics.refresh_xml(mapper_b_buf)
assert_equal(#xml_diagnostics(mapper_b_buf), 0, "disk definitions should resolve an open buffer's include")
assert_equal(vim.fn.bufnr(mapper_c), -1, "the definition file should not need to be loaded")
vim.fn.writefile({
  '<mapper namespace="com.example.A">',
  "</mapper>",
}, mapper_c)
diagnostics.refresh_xml(mapper_b_buf)
assert_equal(#xml_diagnostics(mapper_b_buf), 1, "disk changes should invalidate cached XML analysis")
-- Discarding the unsaved definition must refresh other open mapper buffers.
vim.cmd.edit(vim.fn.fnameescape(mapper_c))
local mapper_c_buf = vim.api.nvim_get_current_buf()
vim.bo.filetype = "xml"
vim.api.nvim_exec_autocmds("FileType", { buffer = mapper_c_buf, modeline = false })
vim.api.nvim_buf_set_lines(mapper_c_buf, 1, 1, false, { '  <sql id="late">id</sql>' })
vim.api.nvim_exec_autocmds("TextChanged", { buffer = mapper_c_buf, modeline = false })
assert_equal(#xml_diagnostics(mapper_b_buf), 0, "unsaved definition resolves another mapper's include")
vim.cmd("new")
vim.api.nvim_buf_delete(mapper_c_buf, { force = true, unload = true })
assert(vim.wait(1000, function()
  return #xml_diagnostics(mapper_b_buf) == 1
end), "discarding the unsaved definition must restore the unresolved include diagnostic")
assert_equal(xml_diagnostics(mapper_b_buf)[1].code, "unresolved-mybatis-include")

vim.fn.delete(xml_root, "rf")

print("mybatis-diagnostics-tests: ok")
