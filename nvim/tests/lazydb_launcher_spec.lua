local root = vim.fs.dirname(vim.fs.dirname(vim.fs.normalize(debug.getinfo(1, "S").source:sub(2))))
local panel = root .. "/lua/plugins/panel/lazydb.lua"
local home = vim.fn.tempname()
vim.env.HOME = home

local fallback = home .. "/.local/state/lazydb/launcher/lazydb"
vim.env.XDG_STATE_HOME = nil
assert(dofile(panel).opts.executable == fallback, "use the user's state directory by default")
vim.env.XDG_STATE_HOME = ""
assert(dofile(panel).opts.executable == fallback, "an empty XDG_STATE_HOME is unset")

local notify, error_level = vim.notify
vim.notify = function(_, level) error_level = level end
vim.env.XDG_STATE_HOME = "relative"
assert(not dofile(panel).opts and error_level == vim.log.levels.ERROR, "reject relative state directories")
vim.notify = notify

vim.env.XDG_STATE_HOME = home .. "/custom state"
local launcher = vim.env.XDG_STATE_HOME .. "/lazydb/launcher/lazydb"
vim.fn.mkdir(vim.fs.dirname(launcher), "p")
local function select_build(name)
  local target = home .. "/" .. name
  vim.fn.writefile({ "#!/bin/sh", 'echo ' .. name .. ' "${1:-tui}"' }, target)
  assert(vim.fn.setfperm(target, "rwx------") == 1)
  assert(vim.uv.fs_symlink(target, launcher .. ".new"))
  assert(vim.uv.fs_rename(launcher .. ".new", launcher))
end

select_build("installed")
local configured
package.loaded.lazydb = { setup = function(opts) configured = opts end }
local spec = dofile(panel)
spec.config(nil, spec.opts)
assert(configured.executable == launcher, "keep the launcher path even when its target exists")
assert(configured.lsp.enabled, "LazyDB LSP shares the configured executable")

local function check_build(name)
  local tui = vim.system({ configured.executable }):wait()
  local lsp = vim.system({ configured.executable, "lsp", "--stdio" }):wait()
  assert(tui.code == 0 and tui.stdout == name .. " tui\n", "new TUI should use " .. name)
  assert(lsp.code == 0 and lsp.stdout == name .. " lsp\n", "new LSP should use " .. name)
end

check_build("installed")
select_build("dev")
check_build("dev")
vim.fn.delete(home, "rf")
print("lazydb-launcher-tests: ok")
