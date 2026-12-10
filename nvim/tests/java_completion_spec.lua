local root = vim.fs.dirname(vim.fs.dirname(vim.fs.normalize(debug.getinfo(1, "S").source:sub(2))))
vim.opt.rtp:prepend(root)
for _, plugin in ipairs({ "blink.cmp", "jb.nvim" }) do
  vim.opt.rtp:append(vim.fn.stdpath("data") .. "/lazy/" .. plugin)
end

local opts = dofile(root .. "/lua/plugins/lsp/cmp.lua")[1].opts
local transform = assert(opts.sources.providers.lsp.transform_items, "Java icons should use the LSP provider")
local kinds = vim.lsp.protocol.CompletionItemKind
local buf = vim.api.nvim_create_buf(false, true)
vim.bo[buf].filetype = "java"

local function complete(line, items, column)
  local lines = vim.split(line, "\n", { plain = true })
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local parser = vim.treesitter.get_parser(buf, "java")
  if parser then
    parser:parse()
  end
  local ctx = { bufnr = buf, line = lines[#lines], cursor = { #lines, column or #lines[#lines] } }
  assert(transform(ctx, items) == items)
  return items[1]
end

local function item(kind)
  return { kind = kinds[kind], label = "Example", client_name = "jdtls" }
end

local interface = item("Interface")
for _, line in ipairs({ "@", "    @Dep", "@中文注", "@java.lang.Dep", "@Outer.Inner", "@A(value = @Nested" }) do
  assert(complete(line, { interface }).kind_icon == "󰁥", line)
end
assert(complete("@java.lang.\n  Dep", { interface }).kind_icon == "󰁥", "qualified annotation across lines")
assert(complete("@Dep() void next()", { interface }, 4).kind_icon == "󰁥", "use the cursor, including mid-line edits")
for _, line in ipairs({ "import example.Ex", "@Marker Ex", "@A(value = Ex", "/** @see Ex", "class C {} // @Ex" }) do
  assert(complete(line, { interface }).kind_icon == "󰰅", line)
end
assert(complete('class C { String s = "@Ex"; }', { interface }, #'class C { String s = "@Ex').kind_icon == "󰰅")

local get_node = vim.treesitter.get_node
local lookups = 0
vim.treesitter.get_node = function()
  lookups = lookups + 1
  return nil
end
assert(
  complete("    @java.lang.Dep", { interface, item("Interface") }).kind_icon == "󰁥",
  "annotation before parsing"
)
assert(lookups == 1, "inspect the syntax once per batch of interfaces")
assert(complete("    @Deprecated List", { interface }).kind_icon == "󰰅", "ordinary type before parsing")
vim.treesitter.get_node = get_node

local groups = {}
for kind, glyph in pairs({
  Class = "󰯳",
  Interface = "󰰅",
  Enum = "󰯹",
  Struct = "󰰠",
  Method = "󰰑",
  Constructor = "󰰏",
  Field = "󰯼",
  Variable = "󰰬",
  Constant = "󰯱",
  EnumMember = "󰯱",
  Module = "",
}) do
  local candidate = item(kind)
  candidate.data = { rid = "10", pid = "3" }
  candidate.tags = { 1 }
  local start = { line = 0, character = 0 }
  candidate.textEdit = { newText = "Example", range = { start = start, ["end"] = { line = 0, character = 2 } } }
  candidate.additionalTextEdits =
    { { newText = "import sample.Example;\n", range = { start = start, ["end"] = start } } }
  local original = vim.deepcopy(candidate)
  complete("Ex", { candidate })
  assert(candidate.kind_icon == glyph and vim.fn.strdisplaywidth(glyph) == 1, kind)
  groups[kind] = assert(candidate.kind_hl)
  candidate.kind_icon, candidate.kind_hl = nil, nil
  assert(vim.deep_equal(original, candidate), kind .. " changed completion data")
end

local copilot = { label = "@Example", kind = kinds.Interface, source_id = "copilot", kind_icon = "AI" }
local spring = { label = "Example", kind = kinds.Class, client_name = "spring-boot", kind_hl = "OtherIcon" }
local sql = { label = "Example", kind = kinds.Class, client_name = "lazydb" }
local mixed = { copilot, spring, sql, item("Snippet"), item("Keyword") }
local original = vim.deepcopy(mixed)
complete("@", mixed)
assert(vim.deep_equal(original, mixed), "preserve other sources, clients and unmapped kinds")
local draw_icon = opts.completion.menu.draw.components.kind_icon.text
package.preload["lazydb.completion"] = function()
  return {
    blink_kind_icon = function(ctx)
      assert(ctx.item.client_name == "lazydb")
      return "DB" .. ctx.icon_gap
    end,
  }
end
assert(draw_icon({ item = interface, kind_icon = "󰰅", icon_gap = " " }) == "󰰅 ")
assert(not package.loaded["lazydb.completion"], "drawing Java icons should not load LazyDB")
assert(draw_icon({ item = sql, kind_icon = "󰯳", icon_gap = " " }) == "DB ")
vim.bo[buf].filetype = "lua"
local other = { item("Class") }
complete("Ex", other)
assert(other[1].kind_icon == nil, "icons must be scoped to Java buffers")

for _, bg in ipairs({ "dark", "light", "dark" }) do
  vim.o.background = bg
  vim.cmd.colorscheme("jb")
  local function fg(kind)
    return vim.api.nvim_get_hl(0, { name = groups[kind], link = false }).fg
  end
  assert(fg("Class") == (bg == "dark" and 0x548AF7 or 0x3574F0))
  assert(fg("Interface") == (bg == "dark" and 0x57965C or 0x208A3C))
  assert(fg("Enum") == (bg == "dark" and 0xA571E6 or 0x834DF0))
  assert(fg("Struct") == fg("Class") and fg("Constructor") == fg("Method"))
end
print("java-completion-tests: ok")
