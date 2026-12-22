local test_file = debug.getinfo(1, "S").source:gsub("^@", "")
local config_root = vim.fs.dirname(vim.fs.dirname(test_file))

local function read(relative_path)
  local path = config_root .. "/" .. relative_path
  local lines = vim.fn.readfile(path)
  assert(#lines > 0, "expected non-empty file: " .. path)
  return table.concat(lines, "\n")
end

local function assert_contains(text, needle, message)
  assert(text:find(needle, 1, true), message .. "\nmissing: " .. needle)
end

local function assert_not_contains(text, needle, message)
  assert(not text:find(needle, 1, true), message .. "\nunexpected: " .. needle)
end

local keymaps = read("lua/key-map.lua")
local file_picker = read("lua/custom/file_picker.lua")
local lsp_references = read("lua/custom/lsp_references.lua")
local panel_switch = read("lua/custom/panel_switch.lua")
local markdown = read("lua/plugins/style/markdown.lua")
local copilot = read("lua/plugins/complete/copilot.lua")
local lsp = read("lua/plugins/lsp/lsp.lua")
local blink = read("lua/plugins/lsp/cmp.lua")
local statusline = read("lua/plugins/panel/status-line.lua")
local snacks = read("lua/plugins/panel/snacks.lua")
local fzf_lua = read("lua/plugins/panel/fzf-lua.lua")
local grug_far = read("lua/plugins/grug-far.lua")
local indent_guides = read("lua/plugins/style/indent-blankline.lua")
local noice = read("lua/plugins/style/noice.lua")
local mini = read("lua/plugins/panel/mini.lua")
local treesitter = read("lua/plugins/lsp/treesitter.lua")
local trouble = read("lua/plugins/panel/trouble.lua")
local dap_view = read("lua/plugins/panel/dap-view.lua")
local base = read("base.vim")

assert_not_contains(keymaps, "Autosession delete", "Resession should be the only session deletion implementation")
assert_not_contains(keymaps, "local avanteApi = require", "Avante should not load while global keymaps initialize")
assert_not_contains(keymaps, 'map({ "n", "v" }, "<CR>"', "Markdown Enter should not be a global mapping")
assert_not_contains(keymaps, 'require("copilot.suggestion")', "Copilot acceptance should be owned by Blink")
assert_contains(keymaps,
  'map("n", "<c-q>", function()\n  if vim.bo.filetype == "neo-tree" then\n    vim.cmd("Neotree close")\n    return\n  end\n  Snacks.bufdelete()\nend, { desc = "Delete buffer" })',
  "Ctrl-Q should delete buffers without closing their windows")
assert_not_contains(keymaps, "local function split_type()",
  "Ctrl-Q should not infer window geometry before deleting a buffer")

assert_contains(markdown, 'vim.keymap.set({ "n", "v" }, "<CR>"', "Marklive should install its Enter mapping")
assert_contains(markdown, "buffer = args.buf", "Marklive Enter should be buffer-local")

assert_not_contains(copilot, "copilotlsp-nvim/copilot-lsp", "Disabled NES should not install copilot-lsp")
assert_contains(copilot, "enabled = false", "Copilot inline suggestions should be disabled")
assert_not_contains(copilot, 'accept = "<Tab>"', "Copilot should not compete with Blink for Tab")

assert_contains(
  lsp,
  'group = vim.api.nvim_create_augroup("lsp_codelens_',
  "CodeLens refresh should use a named per-buffer augroup"
)
assert_contains(lsp, "clear = true", "CodeLens refresh should replace prior buffer autocmds")
assert_contains(
  lsp,
  '{ desc = "i18n popup or signature help", buffer = bufnr }',
  "LSP signature help should be buffer-local"
)
assert_contains(
  lsp,
  "codelens_eol.attach(args.buf, client)",
  "Java CodeLens should use the end-of-line renderer"
)
assert_contains(
  lsp,
  "vim.lsp.codelens.enable(false, { bufnr = args.buf, client_id = client.id })",
  "Java CodeLens should disable the built-in virtual-line renderer"
)
assert_not_contains(lsp, '"copilot",', "Mason should not install a duplicate native Copilot LSP")
assert_not_contains(lsp, "vim.lsp.enable('copilot')", "Neovim should not start a duplicate native Copilot LSP")
assert_contains(lsp, '"yamlls",', "Mason should install the YAML language server")
assert_contains(lsp, "vim.lsp.enable('yamlls')", "Neovim should enable the YAML language server")

assert_contains(snacks, '{ "<leader>bS"', "Scratch selection should use the Buffer namespace")
assert_not_contains(snacks, '{ "<leader>S"', "Scratch selection should not replace the save mapping")
assert_contains(file_picker, "Snacks.picker.files(opts)", "File search should use Snacks' path-aware highlighter")
assert_contains(file_picker, 'cwd = options.cwd or vim.fs.root(0, ".git") or vim.fn.getcwd(0)',
  "File search should stay at the Git project root instead of a nested Rooter directory")
assert_contains(file_picker, 'on_show = picker_git.attach',
  "File search should initialize Git highlighting when the picker opens")
assert_contains(file_picker, 'format = M.format',
  "File search should map path matches onto its filename-first display")
assert_contains(file_picker, "function M.format_path",
  "File search should expose its filename-first renderer for reuse")
assert_contains(file_picker, 'on_match = M.on_match',
  "File search should prioritize high-quality filename matches")
assert_contains(file_picker, "pattern = options.query", "File search should preserve its initial query")
assert_contains(keymaps, 'require("custom.lsp_references").open()',
  "gu should open the Snacks usage picker")
assert_contains(keymaps, 'require("custom.lsp_definitions").open()',
  "gd should use definition with Java declaration fallback")
assert_contains(keymaps, "require('snacks').picker.lsp_implementations()",
  "gD should open LSP implementations")
assert_not_contains(keymaps, 'require("fzf-lua").lsp_references',
  "gu should not use fzf-lua for LSP references")
assert_not_contains(keymaps, 'require("fzf-lua").buffers()',
  "buffer search should use Snacks")
assert_not_contains(keymaps, 'require("fzf-lua").keymaps()',
  "keymap search should use Snacks")
assert_not_contains(keymaps, 'require("fzf-lua").tags()',
  "tag search should use Snacks")
assert_not_contains(keymaps, 'require("fzf-lua").marks()',
  "mark search should use Snacks")
assert_not_contains(keymaps, 'require("fzf-lua").builtin()',
  "picker search should use Snacks")
assert_not_contains(keymaps, 'require("fzf-lua").lsp_document_symbols()',
  "document symbol search should use Snacks")
assert_not_contains(keymaps, 'require("fzf-lua").treesitter()',
  "Tree-sitter symbol search should use Snacks")
assert_contains(keymaps, 'Snacks.picker.buffers()', "buffer search should use Snacks")
assert_contains(keymaps, 'Snacks.picker.keymaps()', "keymap search should use Snacks")
assert_contains(keymaps, 'Snacks.picker.tags()', "tag search should use Snacks")
assert_contains(keymaps, 'Snacks.picker.marks()', "mark search should use Snacks")
assert_contains(keymaps, 'Snacks.picker.pickers()', "picker search should use Snacks")
assert_contains(keymaps, 'Snacks.picker.lsp_symbols({\n        filter = { default = true, lua = true },',
  "document symbol search should show all Snacks symbol kinds")
assert_contains(keymaps, 'Snacks.picker.treesitter({\n        filter = { default = true },',
  "Tree-sitter symbol search should show all Snacks symbol kinds")
assert_contains(keymaps, 'require("kulala").search()',
  "HTTP buffers should keep using Kulala for request search")
assert_contains(lsp_references, "Snacks.picker.lsp_references",
  "Usage search should use Snacks' LSP references source")
assert_contains(lsp_references, "include_declaration = false",
  "Usage search should exclude declarations")
assert_contains(lsp_references, "include_current = true",
  "Usage search should keep the current location")
assert_contains(lsp_references, "auto_confirm = true",
  "Usage search should jump directly when only one result remains")
assert_contains(lsp_references, "tagstack = true",
  "Usage search should preserve the tag stack when jumping")
assert_contains(lsp_references, "reuse_win = true",
  "Usage search should reuse a window already showing the target file")
assert_contains(lsp_references, "on_show = picker_git.attach",
  "Usage search should initialize Git highlighting when the picker opens")
assert_contains(lsp_references, "format = M.format",
  "Usage search should reuse the filename-first path renderer")
assert_contains(panel_switch, "M.configure_picker", "Search pickers should install panel shortcuts")
assert_contains(panel_switch, "M.attach_terminal", "Terminal panels should install buffer-local shortcuts")
assert_not_contains(fzf_lua, 'formatter = "path.dirname_first"',
  "fzf-lua should not override the file layout owned by Snacks")
assert_not_contains(base, "noremap <LEADER>sw", "Snacks should be the sole wrap toggle")
assert_contains(keymaps, '{ "<leader>x", group = "Tasks" }', "Which-Key should expose the Tasks namespace")

assert_contains(snacks, "notifier = {\n      enabled = true", "Snacks should own vim.notify")
assert_contains(snacks, "indent = { enabled = true }", "Snacks should own indent guides")
assert_contains(snacks, 'i_esc = {\n            "<esc>",\n            { "cmp_close", "cancel" },',
  "Snacks input should cancel with one Esc in insert mode")
assert_contains(noice, "notify = { enabled = false }", "Noice should not compete with Snacks for vim.notify")
assert_contains(noice, "lsp_doc_border = true", "Noice LSP documentation should use the shared rounded border")
assert_contains(blink, 'documentation = {\n          auto_show = true,\n          auto_show_delay_ms = 500,\n          window = { border = "rounded" },',
  "Blink completion documentation should use the shared rounded border")
assert_contains(lsp, 'float = {\n          border = "rounded",\n          source = "if_many",\n          focusable = true,\n        },',
  "Diagnostic floats should use the shared rounded border")
assert_contains(statusline, "Snacks.lazygit()", "Statusline clicks should open the Snacks LazyGit terminal")
assert_not_contains(statusline, 'vim.cmd("LazyGit")',
  "Statusline clicks should not open a separate LazyGit implementation")
local i18n_spec = dofile(config_root .. "/lua/plugins/lsp/i18n.lua")
local original_i18n = package.loaded["i18n"]
local captured_i18n
package.loaded["i18n"] = {
  setup = function(opts) captured_i18n = opts end,
}
i18n_spec.config()
package.loaded["i18n"] = original_i18n
assert(captured_i18n and captured_i18n.usage.popup_type == "snacks",
  "i18n usage search should use Snacks")
assert(captured_i18n and captured_i18n.i18n_keys.popup_type == "snacks",
  "i18n key search should use Snacks")
assert_contains(noice, 'view = "mini"', "Noice messages should use an auto-hiding mini view")
assert_contains(noice, 'view_error = "mini"', "Errors should not create persistent Noice popup windows")
assert_contains(noice, 'timeout = 2000', "Noice mini messages should auto-hide quickly")
assert_contains(noice, 'progress = {\n          enabled = true,\n          view = "mini"',
  "LSP progress should use a transient mini view instead of a large popup")
assert_contains(noice, 'message = {\n          enabled = true,\n          view = "mini"',
  "LSP status messages should use the same transient mini view")
local _, lsp_config_count = noice:gsub("      lsp = {", "")
assert(lsp_config_count == 1, "Noice should use one merged LSP configuration block")
assert_contains(indent_guides, "indent = {\n          enable = false", "hlchunk should retain chunks without duplicate indent guides")
assert_contains(mini, 'F = ai.gen_spec.treesitter({ a = "@function.outer", i = "@function.inner" })',
  "Mini.ai should own Tree-sitter function-definition textobjects")
assert_contains(mini, 'C = ai.gen_spec.treesitter({ a = "@class.outer", i = "@class.inner" })',
  "Mini.ai should own Tree-sitter class textobjects")
assert_contains(mini, 'pattern = "markdown"', "Markdown code-block textobjects should be buffer-local")
assert_contains(mini, 'vim.b[args.buf].miniai_config = {', "Markdown textobjects should not override global Mini.ai objects")
local global_ai_textobjects = mini:match("custom_textobjects = {(.-)\n      },")
assert(global_ai_textobjects, "Mini.ai should declare its global textobjects")
assert_not_contains(global_ai_textobjects, "c =", "The Markdown `c` textobject should not be global")
assert_not_contains(treesitter, 'select_textobject("@function.outer"',
  "Tree-sitter textobjects should not override Mini.ai function mappings")
assert_not_contains(treesitter, 'select_textobject("@class.outer"',
  "Tree-sitter textobjects should not override Mini.ai class mappings")
assert_contains(treesitter, 'select_textobject("@local.scope"', "Tree-sitter local-scope selection should remain available")
assert(not vim.uv.fs_stat(config_root .. "/lua/plugins/style/cursorword.lua"),
  "vim-cursorword should be removed because vim-illuminate already highlights the word under the cursor")
assert_contains(trouble, '"<leader>xx"', "Trouble should expose workspace diagnostics")
assert_contains(trouble, '"<leader>xX"', "Trouble should expose buffer diagnostics")
assert_contains(dap_view, '"<leader>du"', "nvim-dap-view should have a dedicated toggle mapping")
assert_contains(dap_view, '"mfussenegger/nvim-dap"', "nvim-dap-view should reuse the configured DAP client")

assert_contains(grug_far, '"MagicDuck/grug-far.nvim"', "grug-far should provide project-wide replacement")
assert_contains(grug_far, '"<D-S-R>"', "Cmd+Shift+R should open grug-far")
assert_contains(grug_far, '"--fixed-strings"', "grug-far should default to literal matching")
assert_contains(grug_far, '"--ignore-case"', "grug-far should support case-insensitive matching")
assert_contains(grug_far, 'visualSelectionUsage = "prefill-search"',
  "Visual selections should prefill the replacement search")
assert_contains(grug_far, 'style = "float"',
  "grug-far should open in a Snacks floating window")
assert_contains(grug_far, "grug_far._createWindow = function(context)",
  "grug-far should bind its buffer to the Snacks floating window")
assert_contains(grug_far, "fixbuf = false", "Snacks should allow grug-far to replace its temporary buffer")
assert_not_contains(grug_far, "windowCreationCommand =", "grug-far should not depend on an Ex split command")

print("config-correctness-tests: ok")
