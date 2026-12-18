local config_root = vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:gsub("^@", "")))
vim.opt.rtp:prepend(config_root)
vim.opt.rtp:append(vim.fn.stdpath("data") .. "/lazy/snacks.nvim")
_G.Snacks = require("snacks")

local definitions = require("custom.lsp_definitions")
local lsp_source = require("snacks.picker.source.lsp")

local original_get_locations = lsp_source.get_locations
local original_definitions = lsp_source.definitions

local java_buf = vim.api.nvim_create_buf(false, true)
vim.bo[java_buf].filetype = "java"
local lua_buf = vim.api.nvim_create_buf(false, true)
vim.bo[lua_buf].filetype = "lua"

local function context(buf)
  return { filter = { current_buf = buf, current_win = vim.api.nvim_get_current_win() } }
end

local requested, invocations, results

local function stub_lsp(definition_items, declaration_items)
  requested, invocations = {}, {}
  results = {
    ["textDocument/definition"] = definition_items or {},
    ["textDocument/declaration"] = declaration_items or {},
  }
  lsp_source.get_locations = function(method, opts)
    requested[method] = opts
    return function(cb)
      invocations[method] = (invocations[method] or 0) + 1
      for _, item in ipairs(results[method] or {}) do
        cb(vim.deepcopy(item))
      end
    end
  end
end

local function collect(finder)
  local items = {}
  finder(function(item)
    items[#items + 1] = item
  end)
  return items
end

stub_lsp(
  { { file = "/repo/SysUserServiceImpl.java", pos = { 98, 10 } } },
  { { file = "/repo/SysUserService.java", pos = { 21, 10 } } }
)
local finder = definitions.finder({ include_current = true }, context(java_buf))
assert(requested["textDocument/definition"] and requested["textDocument/declaration"],
  "Java definition and declaration finders should be built before async callbacks run")
local items = collect(finder)
assert(#items == 1 and items[1].file == "/repo/SysUserServiceImpl.java",
  "Java definitions should use non-current definition results")
assert(invocations["textDocument/definition"] == 1,
  "Java definitions should query textDocument/definition first")
assert(invocations["textDocument/declaration"] == nil,
  "Java definitions should skip declaration when a definition target exists")
assert(requested["textDocument/definition"].include_current == false,
  "Java definition probing should ignore the current location")

stub_lsp({}, { { file = "/repo/SysUserService.java", pos = { 21, 10 } } })
items = collect(definitions.finder({}, context(java_buf)))
assert(#items == 1 and items[1].file == "/repo/SysUserService.java",
  "Java definitions should fall back to interface declarations when definition only finds self")
assert(invocations["textDocument/definition"] == 1,
  "Java declaration fallback should start from the definition query")
assert(invocations["textDocument/declaration"] == 1,
  "Java definitions should query textDocument/declaration after an empty definition result")
assert(requested["textDocument/declaration"].include_current == false,
  "Java declaration probing should ignore the current location")

stub_lsp({}, {})
items = collect(definitions.finder({}, context(java_buf)))
assert(#items == 0, "Java definitions should return no items when both queries are empty")

local default_opts, default_ctx
lsp_source.definitions = function(opts, ctx)
  default_opts, default_ctx = opts, ctx
  return function(cb)
    cb({ file = "/repo/init.lua", pos = { 1, 0 } })
  end
end
requested, invocations = {}, {}
local non_java_opts = { include_current = true }
local non_java_ctx = context(lua_buf)
items = collect(definitions.finder(non_java_opts, non_java_ctx))
assert(default_opts == non_java_opts and default_ctx == non_java_ctx,
  "non-Java definitions should delegate to Snacks' default finder")
assert(#items == 1 and items[1].file == "/repo/init.lua",
  "non-Java definitions should preserve definition results")
assert(next(requested) == nil, "non-Java definitions should not query declarations")
lsp_source.definitions = original_definitions
lsp_source.get_locations = original_get_locations

local original_picker_definitions = Snacks.picker.lsp_definitions
local picker_opts
Snacks.picker.lsp_definitions = function(opts)
  picker_opts = opts
  return "picker"
end
assert(definitions.open() == "picker", "opening definitions should use the Snacks definitions picker")
assert(picker_opts.finder == definitions.finder,
  "the definitions picker should use the Java-aware finder")
Snacks.picker.lsp_definitions = original_picker_definitions

print("lsp-definitions-tests: ok")
