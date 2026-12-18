local M = {}

---@type snacks.picker.finder
function M.finder(opts, ctx)
  local lsp = require("snacks.picker.source.lsp")
  if vim.bo[ctx.filter.current_buf].filetype ~= "java" then
    return lsp.definitions(opts, ctx)
  end

  local probe_opts = vim.tbl_extend("force", opts, { include_current = false })
  local definition = lsp.get_locations("textDocument/definition", probe_opts, ctx.filter)
  local declaration = lsp.get_locations("textDocument/declaration", probe_opts, ctx.filter)

  return function(cb)
    local found = false
    definition(function(item)
      found = true
      cb(item)
    end)
    if not found then
      declaration(cb)
    end
  end
end

function M.open()
  return Snacks.picker.lsp_definitions({ finder = M.finder })
end

return M
