local root = vim.fs.dirname(vim.fs.dirname(vim.fs.normalize(debug.getinfo(1, "S").source:sub(2))))
vim.opt.rtp:prepend(root)
vim.opt.rtp:append(root .. "/after")
vim.cmd("filetype plugin on")

local api = vim.api
local shortcuts = {
  { "<D-C-h>", "\27[104;13u" }, { "<D-C-S-h>", "\27[104;14u" },
  { "<D-C-j>", "\27[106;13u" }, { "<D-C-S-j>", "\27[106;14u" },
  { "<D-C-k>", "\27[107;13u" }, { "<D-C-S-k>", "\27[107;14u" },
  { "<D-C-l>", "\27[108;13u" }, { "<D-C-S-l>", "\27[108;14u" },
}
local function outer() error("unexpected outer split action") end
vim.keymap.set({ "t", "n" }, "<D-C-f>", outer)
for _, pair in ipairs(shortcuts) do
  vim.keymap.set({ "t", "n" }, pair[1], outer)
end

local function check_terminal(filetype, maximize)
  local recorded = vim.fn.tempname()
  local buf = api.nvim_create_buf(false, true)
  api.nvim_set_current_buf(buf)
  local channel = vim.fn.jobstart({
    "/bin/sh", "-c", 'stty raw -echo; echo READY; exec cat > "$1"', "sh", recorded,
  }, { term = true })
  assert(channel > 0 and vim.wait(2000, function()
    return api.nvim_buf_get_lines(buf, 0, 1, false)[1]:find("READY", 1, true)
  end), "test terminal did not start")
  assert(vim.fn.maparg("<D-C-h>", "t", false, true).callback == outer)
  assert(vim.fn.maparg("<D-C-f>", "t", false, true).callback == outer)
  vim.bo[buf].filetype = filetype
  local expected = ""
  for _, pair in ipairs(shortcuts) do
    local key, bytes = unpack(pair)
    local mapping = vim.fn.maparg(key, "t", false, true)
    assert(mapping.buffer == 1, filetype .. " must override " .. key)
    assert(vim.fn.maparg(key, "n", false, true).callback == outer)
    mapping.callback()
    expected = expected .. bytes
  end
  local zoom = vim.fn.maparg("<D-C-f>", "t", false, true)
  assert(zoom.buffer == 1 and vim.fn.maparg("<D-C-f>", "n", false, true).callback == outer)
  zoom.callback()
  assert(require("custom.terminal_panes").toggle_maximize(), "Kitty must be able to restore the same pane")
  expected = expected .. maximize .. maximize
  assert(vim.wait(1000, function()
    return vim.fn.filereadable(recorded) == 1 and vim.fn.readfile(recorded, "b")[1] == expected
  end), filetype .. " must receive each pane shortcut exactly once with all modifiers")
  assert(api.nvim_get_current_buf() == buf)
  vim.fn.jobstop(channel)
  vim.fn.jobwait({ channel }, 1000)
  api.nvim_buf_delete(buf, { force = true })
  vim.fn.delete(recorded)
end

check_terminal("igit", "\27[102;13u")
check_terminal("lazydb", "\27[24;7~")
vim.bo.filetype = "lazydb"
assert(vim.fn.maparg("<D-C-h>", "t", false, true).callback == outer, "skip non-terminal buffers")
assert(not require("custom.terminal_panes").toggle_maximize(), "do not zoom non-terminal buffers")
print("terminal-pane-tests: ok")
