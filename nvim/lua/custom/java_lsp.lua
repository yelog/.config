local M = {}

local uv = vim.uv or vim.loop
local GRACEFUL_SHUTDOWN_MS = 10000
local JAVA_LSP_NAMES = {
  jdtls = true,
  ["spring-boot"] = true,
}
local JAVA_LSP_MARKERS = {
  "org.eclipse.jdt.ls.core.id1",
  "org.springframework.ide.vscode.boot.app.BootLanguageServerBootApp",
  "/packages/jdtls/bin/jdtls",
  "spring-boot-language-server",
  "vscode-spring-boot-tools",
}
local ASYNC_CLASSPATH_COMMANDS = {
  ["sts.java.addClasspathListener"] = true,
  ["sts.java.removeClasspathListener"] = true,
}
local setup_done = false

local function module_root()
  local source = debug.getinfo(1, "S").source:gsub("^@", "")
  source = vim.fn.fnamemodify(source, ":p")
  return vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(source)))
end

function M.cleanup_script()
  return vim.fs.joinpath(module_root(), "scripts", "java_lsp_cleanup.sh")
end

local function is_java_lsp(command)
  for _, marker in ipairs(JAVA_LSP_MARKERS) do
    if command:find(marker, 1, true) then
      return true
    end
  end
  return false
end

function M.process_targets(lines, parent_pid)
  local children = {}
  local roots = {}
  for _, line in ipairs(lines) do
    local pid, ppid, pgid, command = line:match("^%s*(%d+)%s+(%d+)%s+(%d+)%s+(.+)$")
    if pid then
      local process = {
        pid = tonumber(pid),
        ppid = tonumber(ppid),
        pgid = tonumber(pgid),
        command = command,
      }
      children[process.ppid] = children[process.ppid] or {}
      table.insert(children[process.ppid], process)
      if process.ppid == parent_pid and is_java_lsp(process.command) then
        table.insert(roots, process)
      end
    end
  end

  table.sort(roots, function(left, right)
    return left.pid < right.pid
  end)

  local targets = {}
  local seen = {}
  local function add_target(target)
    if not seen[target] then
      seen[target] = true
      table.insert(targets, target)
    end
  end
  local function add_process(process)
    if process.pgid == process.pid then
      add_target("g:" .. process.pgid)
      return
    end
    add_target("p:" .. process.pid)
    for _, child in ipairs(children[process.pid] or {}) do
      add_process(child)
    end
  end

  for _, root in ipairs(roots) do
    add_process(root)
  end
  return targets
end

function M.read_processes()
  local ok, result = pcall(function()
    return vim.system({ "ps", "-axo", "pid=,ppid=,pgid=,args=" }, { text = true }):wait(1000)
  end)
  if not ok or not result or result.code ~= 0 then
    return nil
  end
  return vim.split(result.stdout or "", "\n")
end

function M.build_cleanup_args(targets, grace_ms)
  local args = { M.cleanup_script(), tostring(grace_ms or GRACEFUL_SHUTDOWN_MS) }
  vim.list_extend(args, targets)
  return args
end

function M.spawn_cleanup(targets, grace_ms)
  if vim.fn.has("win32") == 1 then
    return nil, "POSIX cleanup is unavailable on Windows"
  end

  local handle
  local ok, spawn_error = pcall(function()
    local pid_or_error
    handle, pid_or_error = uv.spawn("/bin/sh", {
      args = M.build_cleanup_args(targets, grace_ms),
      detached = true,
      stdio = { nil, nil, nil },
    }, function()
      if handle and not handle:is_closing() then
        handle:close()
      end
    end)
    if not handle then
      error(pid_or_error)
    end
  end)
  if not ok or not handle then
    return nil, spawn_error
  end
  handle:unref()
  return handle
end

function M.prepare_exit(options)
  options = options or {}
  local clients = options.clients or vim.lsp.get_clients({ _uninitialized = true })
  local java_clients = {}
  for _, client in ipairs(clients) do
    if JAVA_LSP_NAMES[client.name] then
      table.insert(java_clients, client)
    end
  end

  local processes = options.processes
  if processes == nil then
    processes = M.read_processes()
  end
  if not processes then
    return nil
  end

  local targets = M.process_targets(processes, options.parent_pid or vim.fn.getpid())
  if #targets == 0 then
    return nil
  end

  local spawn = options.spawn or M.spawn_cleanup
  local handle = spawn(targets, options.grace_ms or GRACEFUL_SHUTDOWN_MS)
  if not handle then
    return nil
  end

  for _, client in ipairs(java_clients) do
    if client.initialized then
      client.exit_timeout = false
    else
      pcall(client.stop, client)
    end
  end
  return handle
end

function M.setup()
  if setup_done then
    return
  end
  setup_done = true
  local group = vim.api.nvim_create_augroup("JavaLspExit", { clear = true })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      M.prepare_exit()
    end,
  })
end

function M.install_spring_boot_classpath_forwarding()
  local bridge = require("spring_boot.jdtls")
  if bridge._nvim_async_classpath_forwarding then
    return
  end
  local execute_command = bridge.execute_command
  bridge.execute_command = function(command, param, timeout_ms)
    if not ASYNC_CLASSPATH_COMMANDS[command] then
      return execute_command(command, param, timeout_ms)
    end

    local client = bridge.get_jdtls_client()
    if not client then
      vim.notify("spring_boot: no jdtls client for " .. command, vim.log.levels.WARN)
      return vim.NIL
    end

    require("spring_boot.util").execute_command(client, command, param, function(err)
      if err then
        vim.schedule(function()
          vim.notify("spring_boot: " .. command .. " failed: " .. vim.inspect(err), vim.log.levels.WARN)
        end)
      end
    end)
    return vim.NIL
  end
  bridge._nvim_async_classpath_forwarding = true
end

return M
