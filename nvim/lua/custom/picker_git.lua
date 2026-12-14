local M = {}
local api = vim.api

-- Porcelain -z gives the destination first, then a separate source path for R/C.
local function read_status(files, root, stdout)
  local records = stdout:gmatch("([^%z]+)%z")
  for record in records do
    local xy, file = record:match("^(..) (.+)$")
    if xy and xy ~= "!!" then
      local conflict = xy == "AA" or xy:find("U")
      local added = xy == "??" or (not conflict and xy:match("^[ACR]"))
      files[vim.fs.joinpath(root, file)] = added and "IgitHunkAdd" or "IgitHunkChange"
      if xy:find("[RC]") then
        records()
      end
    end
  end
end

-- Match Heirline, including unsaved edits. A clean or ignored buffer also
-- overrides the disk snapshot, so only a missing status falls back to Git.
local function highlight(state, path)
  local status = state.buffers[path]
  if not status then
    return state.files[path]
  end
  if status.ignored then
    return
  end
  if status.file_state == "added" then
    return "IgitHunkAdd"
  end
  if status.modified then
    return "IgitHunkChange"
  end
end

function M.highlight(item, picker)
  local state = picker._picker_git
  if state and item.file then
    local path = item.file
    if not vim.startswith(path, "/") then
      path = vim.fs.joinpath(item.cwd or picker:cwd(), path)
    end
    return highlight(state, vim.fs.normalize(path, { expand_env = false }))
  end
end

-- Keep one snapshot per open picker, even when live grep reruns its finder.
function M.attach(picker, on_update)
  if picker._picker_git then
    return
  end
  local root = vim.fs.root(picker:cwd(), ".git")
  if not root then
    return
  end
  local state = { files = {}, buffers = {} }
  picker._picker_git = state

  local function redraw()
    picker.list:update({ force = true })
    if on_update then
      on_update(picker)
    end
  end

  local loaded, igit = pcall(require, "igit")
  if loaded then
    for _, buf in ipairs(api.nvim_list_bufs()) do
      if api.nvim_buf_is_loaded(buf) then
        local path = api.nvim_buf_get_name(buf)
        if vim.startswith(path, root .. "/") then
          state.buffers[path] = igit.status(buf)
        end
      end
    end
    -- The list window owns this autocmd and removes it on close.
    picker.list.win:on("User", function(_, event)
      local data = event.data
      if picker.closed or not data or not data.buf or not api.nvim_buf_is_valid(data.buf) then
        return
      end
      local path = api.nvim_buf_get_name(data.buf)
      if vim.startswith(path, root .. "/") then
        local before = highlight(state, path)
        state.buffers[path] = data.status
        if highlight(state, path) ~= before then
          redraw()
        end
      end
    end, { pattern = "IgitUpdated" })
    if next(state.buffers) then
      redraw()
    end
  end

  local cmd = { "git", "--no-optional-locks", "status", "--porcelain=v1", "-z", "--untracked-files=all" }
  -- A missing executable or failed status query should never interrupt search.
  pcall(vim.system, cmd, { cwd = root, timeout = 15000 }, vim.schedule_wrap(function(result)
    if picker.closed or result.code ~= 0 or not result.stdout or result.stdout == "" then
      return
    end
    read_status(state.files, root, result.stdout)
    redraw()
  end))
end

return M
