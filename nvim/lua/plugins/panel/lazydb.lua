local state = vim.env.XDG_STATE_HOME
if not state or state == "" then
  state = vim.fn.expand("~/.local/state")
elseif state:sub(1, 1) ~= "/" then
  vim.notify("LazyDB: XDG_STATE_HOME must be an absolute path", vim.log.levels.ERROR)
  return {}
end

return {
  "yelog/lazydb.nvim",
  dev = true,
  ft = { "sql", "xml" },
  cmd = {
    "LazyDB",
    "LazyDBToggle",
    "LazyDBHide",
    "LazyDBStop",
    "LazyDBRestart",
    "LazyDBLspRestart",
  },
  keys = {
    {
      "<D-d>",
      function()
        require("custom.panel_switch").switch("lazydb")
      end,
      mode = "n",
      desc = "Toggle LazyDB",
    },
  },
  opts = {
    -- Keep the symlink so new TUI and LSP jobs follow lazydb-use without reloading.
    executable = vim.fs.joinpath(state, "lazydb", "launcher", "lazydb"),
    -- profile = "lssc-uat",
    theme = { follow = false },
    window = { width = 0.92, height = 0.90, border = "rounded" },
    lsp = {
      enabled = true,
      filetypes = { "sql", "xml" },
      diagnostics = {
        enabled = true,
        debounce_ms = 300,
      },
    },
  },
  config = function(_, opts)
    vim.api.nvim_create_autocmd("LspAttach", {
      group = vim.api.nvim_create_augroup("lazydb_diagnostics", { clear = true }),
      callback = function(args)
        require("custom.lazydb_diagnostics").attach(vim.lsp.get_client_by_id(args.data.client_id))
      end,
    })
    require("lazydb").setup(opts)
  end,
}
