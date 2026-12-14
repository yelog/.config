local config_root = vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:gsub("^@", "")))
vim.opt.rtp:prepend(config_root)
local git = require("custom.picker_git")

local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp .. "/repo/src", "p")
local root = vim.uv.fs_realpath(tmp) .. "/repo"
vim.fn.writefile({}, root .. "/.git") -- A worktree can have a .git file.
local buf = vim.api.nvim_get_current_buf()
vim.api.nvim_buf_set_name(buf, root .. "/src/open.lua")
package.loaded.igit = {
  status = function(id)
    if id == buf then return { file_state = "modified", modified = true } end
  end,
}

local requests = {}
vim.system = function(cmd, opts, callback)
  requests[#requests + 1] = { cmd = cmd, cwd = opts.cwd, callback = callback }
end

local function picker_at(cwd)
  local picker = { cwd = function() return cwd end, draws = 0 }
  picker.list = {
    win = {
      on = function(_, event, callback, opts)
        assert(event == "User" and opts.pattern == "IgitUpdated")
        picker.update_buffer = function(status)
          callback(nil, { data = { buf = buf, status = status } })
        end
      end,
    },
    update = function(_, opts)
      assert(opts.force and not picker.closed)
      picker.draws = picker.draws + 1
    end,
  }
  return picker
end

local picker = picker_at(root .. "/src")
local function color(file, cwd)
  return git.highlight({ file = file, cwd = cwd, text = "unrelated match" }, picker)
end
local add, change = "IgitHunkAdd", "IgitHunkChange"
assert(color("open.lua") == nil, "the first render can precede on_show")
local titles = 0
git.attach(picker, function(p)
  assert(p == picker)
  titles = titles + 1
end)
git.attach(picker)
assert(#requests == 1 and requests[1].cwd == root, "query the worktree once per picker")
local cmd = requests[1].cmd
assert(vim.tbl_contains(cmd, "-z") and vim.tbl_contains(cmd, "--untracked-files=all"))
assert(color("open.lua") == change, "unsaved edits should be visible before Git responds")
local before = titles
requests[1].callback({ code = 0, stdout = table.concat({
  " M src/example.lua", "?? other/example.lua", "AM src/带 空格.lua", "A  src/open.lua",
  "R  src/renamed.lua", " M src/old.lua", "C  src/copy.lua", "?? src/original.lua",
  "M  src/staged.lua", "AA src/conflict.lua", "AU src/other.lua", "!! src/ignored.lua", "",
}, "\0") })
assert(vim.wait(1000, function() return titles > before end), "refresh the preview title after the Git query")
assert(picker.draws == titles, "list and preview should refresh together")
assert(color("./example.lua") == change and color("example.lua", root .. "/other") == add)
assert(color(root .. "/src/带 空格.lua") == add and color("staged.lua") == change)
assert(color("renamed.lua") == add and color("copy.lua") == add)
assert(not color("old.lua") and not color("original.lua"), "skip the original paths of renames and copies")
assert(color("conflict.lua") == change and color("other.lua") == change)
assert(not color("ignored.lua") and not color("clean.lua"))
assert(color("open.lua") == change, "IGit takes precedence over the disk status")
picker.update_buffer({ ignored = true, modified = true })
assert(not color("open.lua"))
picker.update_buffer({ file_state = "added", modified = true })
assert(color("open.lua") == add)
picker.update_buffer({ file_state = "clean" })
assert(not color("open.lua"))
picker.update_buffer(nil)
assert(color("open.lua") == add, "fall back to Git when IGit has no cached status")
git.attach(picker_at(tmp))
assert(#requests == 1, "non-Git directories and buffer updates should not start a query")

local closed, failed = picker_at(root), picker_at(root)
git.attach(closed)
git.attach(failed)
local draws = closed.draws
closed.closed = true
requests[2].callback({ code = 0, stdout = "?? late.lua\0" })
requests[3].callback({ code = 1, stdout = "?? late.lua\0" })
local done = false
vim.schedule(function() done = true end)
assert(vim.wait(1000, function() return done end))
assert(closed.draws == draws and not git.highlight({ file = "late.lua" }, closed))
assert(not git.highlight({ file = "late.lua" }, failed))
vim.fn.delete(tmp, "rf")
print("picker-git-tests: ok")
