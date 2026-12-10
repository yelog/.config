local M = {}
local icons = require("jb.icons").kind
local kinds = vim.lsp.protocol.CompletionItemKind

-- Foreground strokes from IntelliJ IDEA's expui/nodes SVGs.
local colors = {
  Class = { dark = "#548AF7", light = "#3574F0" },
  Interface = { dark = "#57965C", light = "#208A3C" },
  Enum = { dark = "#A571E6", light = "#834DF0" },
  Method = { dark = "#DB5C5C", light = "#DB3B4B" },
  Field = { dark = "#C77D55", light = "#E66D17" },
  Property = { dark = "#B589EC", light = "#834DF0" },
  Package = { dark = "#CED0D6", light = "#6C707E" },
}

local symbols = {
  [kinds.Class] = { icons.Class, "Class" },
  [kinds.Interface] = { icons.Interface, "Interface" },
  [kinds.Enum] = { icons.Enum, "Enum" },
  [kinds.Struct] = { "󰰠", "Class" }, -- JDT LS reports Java records as Struct.
  [kinds.TypeParameter] = { icons.TypeParameter, "Class" },
  [kinds.Method] = { icons.Method, "Method" },
  [kinds.Constructor] = { icons.Constructor, "Method" },
  [kinds.Function] = { icons.Function, "Method" },
  [kinds.Field] = { "󰯼", "Field" },
  [kinds.Variable] = { icons.Variable, "Field" },
  [kinds.Constant] = { icons.Constant, "Field" },
  [kinds.EnumMember] = { icons.EnumMember, "Field" },
  [kinds.Property] = { icons.Property, "Property" },
  [kinds.Module] = { icons.Package, "Package" }, -- Includes Java package proposals.
}
local annotation = { "󰁥", "Interface" }

local function apply_colors()
  for name, variants in pairs(colors) do
    vim.api.nvim_set_hl(0, "JavaCompletion" .. name, { fg = variants[vim.o.background] })
  end
end

apply_colors()
vim.api.nvim_create_autocmd("ColorScheme", {
  group = vim.api.nvim_create_augroup("JavaCompletionIcons", { clear = true }),
  callback = apply_colors,
})

local name_nodes = { identifier = true, scoped_identifier = true, ["."] = true, ["@"] = true }

local function in_annotation_name(ctx)
  local row, col = unpack(ctx.cursor)
  local node = vim.treesitter.get_node({
    bufnr = ctx.bufnr,
    pos = { row - 1, math.max(0, col - 1) },
    include_anonymous = true,
  })
  if node then
    local kind = node:type()
    if kind:find("comment", 1, true) or kind:find("string", 1, true) or kind == "character_literal" then
      return false
    end
    while node and name_nodes[node:type()] do
      node = node:parent()
      if node and (node:type() == "annotation" or node:type() == "marker_annotation") then
        return true
      end
    end
  end
  -- Also works just after typing @, before the incremental parser catches up.
  return ctx.line:sub(1, col):find("@%s*[%w_$.\128-\255]*$") ~= nil
end

function M.transform_items(ctx, items)
  local annotation_name
  for _, item in ipairs(items) do
    if item.client_name == "jdtls" then
      local symbol = symbols[item.kind]
      if item.kind == kinds.Interface then
        -- JDT LS sends the same kind for an annotation and an ordinary interface.
        if annotation_name == nil then
          annotation_name = in_annotation_name(ctx)
        end
        if annotation_name then
          symbol = annotation
        end
      end
      if symbol then
        item.kind_icon = symbol[1]
        item.kind_hl = "JavaCompletion" .. symbol[2]
      end
    end
  end
  return items
end

return M
