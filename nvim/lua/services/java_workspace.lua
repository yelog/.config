local M = {}
local build_scheduler = require("services.java_build_scheduler")

function M.launch_config(service)
  local metadata = service.metadata or {}
  return {
    type = "java",
    request = "launch",
    name = "Debug " .. (service.name or vim.fs.basename(metadata.main_class or "Java")),
    mainClass = metadata.main_class,
    projectName = metadata.project_name,
    cwd = metadata.project_root,
    console = "internalConsole",
  }
end

function M.build_command(service, profile)
  local metadata = service.metadata or {}
  local command = vim.deepcopy(metadata.build_cmd or metadata.debug_build_cmd)
  if type(command) ~= "table" or not command[1] then return nil end

  local executable = vim.fs.basename(tostring(command[1]))
  if profile and profile ~= "" and (executable == "mvn" or executable == "mvnw" or executable == "mvn.cmd") then
    table.insert(command, 2, "-P" .. profile)
  end
  return command
end

local function supports_process_groups()
  local uname = vim.uv.os_uname()
  return uname and uname.sysname ~= "Windows_NT"
end

local function signal_process_group(group_id, signal)
  if not group_id then return false end
  local ok, result = pcall(vim.uv.kill, -group_id, signal)
  return ok and result == 0
end

local function default_build_runner(command, opts, done)
  local system = vim.system(command, opts, done)
  if not opts.detach then return system end

  return {
    pid = system.pid,
    group_id = system.pid,
    system = system,
    kill = function(_, signal)
      if signal_process_group(system.pid, signal) then return true end
      return pcall(system.kill, system, signal)
    end,
  }
end

local function execute_build(command, service, callback, runner, env)
  if not command then
    callback(true)
    return
  end

  runner = runner or default_build_runner
  return runner(command, {
    cwd = service.metadata.project_root,
    env = env,
    text = true,
    detach = supports_process_groups(),
  }, function(result)
    vim.schedule(function()
      if result.code == 0 then
        callback(true)
        return
      end

      local detail = vim.trim((result.stdout or "") .. "\n" .. (result.stderr or ""))
      if detail == "" then detail = "build exited with code " .. result.code end
      callback(false, detail)
    end)
  end)
end

function M.prepare_build(service, profile, callback, runner, env, command)
  command = command and vim.deepcopy(command) or M.build_command(service, profile)
  return execute_build(command, service, callback, runner, env)
end

local function parse_maven_compile(command)
  if type(command) ~= "table" or not command[1] then return nil end
  local executable = vim.fs.basename(tostring(command[1]))
  if executable ~= "mvn" and executable ~= "mvnw" and executable ~= "mvn.cmd" then return nil end
  local last = #command
  if command[last] ~= "compile" then return nil end

  local prefix = {}
  local module = nil
  local all_modules = true
  if last >= 5 and command[last - 3] == "-pl" and command[last - 1] == "-am" then
    module = command[last - 2]
    if type(module) ~= "string" or module == "" then return nil end
    all_modules = false
    for index = 2, last - 4 do
      table.insert(prefix, command[index])
    end
  else
    for index = 2, last - 1 do
      table.insert(prefix, command[index])
    end
  end
  return {
    executable = command[1],
    prefix = prefix,
    module = module,
    all_modules = all_modules,
  }
end

local function maven_signature(parsed)
  local parts = { "maven", tostring(parsed.executable) }
  for _, argument in ipairs(parsed.prefix) do
    table.insert(parts, tostring(argument))
  end
  return table.concat(parts, "\0")
end

local function env_signature(env)
  if type(env) ~= "table" then return "" end
  local keys = {}
  for key, value in pairs(env) do
    if type(key) == "string" and value ~= nil then
      table.insert(keys, key)
    end
  end
  table.sort(keys)
  local parts = {}
  for _, key in ipairs(keys) do
    local value = tostring(env[key])
    table.insert(parts, #key .. ":" .. key .. "=" .. #value .. ":" .. value)
  end
  return table.concat(parts, ";")
end

function M.batch_command(requests)
  if type(requests) ~= "table" or #requests == 0 then return nil end
  if #requests == 1 then return vim.deepcopy(requests[1].command) end

  local executable, prefix
  local modules = {}
  local seen = {}
  local all_modules = false
  for _, request in ipairs(requests) do
    local parsed = parse_maven_compile(request.command)
    if not parsed then return nil end
    if not executable then
      executable = parsed.executable
      prefix = vim.deepcopy(parsed.prefix)
    elseif not vim.deep_equal(executable, parsed.executable) or not vim.deep_equal(prefix, parsed.prefix) then
      return nil
    end
    if parsed.all_modules then
      all_modules = true
    elseif not seen[parsed.module] then
      seen[parsed.module] = true
      table.insert(modules, parsed.module)
    end
  end

  local command = { executable }
  vim.list_extend(command, prefix)
  if all_modules then
    table.insert(command, "compile")
  else
    table.sort(modules)
    vim.list_extend(command, { "-pl", table.concat(modules, ","), "-am", "compile" })
  end
  return command
end

local single_request_id = 0

local function build_group(command, profile, env)
  local parsed = parse_maven_compile(command)
  if not parsed then
    single_request_id = single_request_id + 1
    return "single\0" .. single_request_id
  end
  return table.concat({
    "maven",
    profile or "",
    env_signature(env),
    maven_signature(parsed),
  }, "\0")
end

local scheduler = build_scheduler.new({
  compile = function(requests, callback)
    local command = M.batch_command(requests)
    if not command or not command[1] then
      callback(true)
      return nil
    end
    local first = requests[1]
    return M.prepare_build(first.service, first.profile, callback, nil, first.env, command)
  end,
})

M._scheduler = scheduler

local function java_client(bufnr)
  return vim.lsp.get_clients({ name = "jdtls", bufnr = bufnr })[1]
end

local function execute_command(client, params, callback, bufnr)
  -- On a fresh workspace, Java Debug can register after JDT LS advertises its command list.
  local function on_response(err, ...)
    if err and err.code == vim.lsp.protocol.ErrorCodes.MethodNotFound then
      err = vim.tbl_extend("force", err, { message = err.message .. ". Check the java-debug-adapter bundle." })
    end
    callback(err, ...)
  end
  if not client or not client:request("workspace/executeCommand", params, on_response, bufnr) then
    callback({ message = "JDT LS stopped while resolving the service launch." })
  end
end

function M.execute(params, callback, bufnr)
  execute_command(java_client(bufnr), params, callback, bufnr)
end

local missing_provider = "Referenced classpath provider does not exist: org.eclipse.m2e.launchconfig.classpathProvider"
local retry_delays = { 100, 300, 600 }

local function resolve_classpath(execute, bufnr, arguments, callback)
  local params = { command = "vscode.java.resolveClasspath", arguments = arguments }
  local attempt = 1
  local function request()
    execute(params, function(err, paths)
      local delay = retry_delays[attempt]
      if delay and err and type(err.message) == "string" and vim.endswith(vim.trim(err.message), missing_provider) then
        attempt = attempt + 1
        vim.defer_fn(request, delay)
        return
      end
      callback(err, paths)
    end, bufnr)
  end
  request()
end

function M.enrich_launch_config(service, bufnr, callback, execute)
  local config = M.launch_config(service)
  local main_class = config.mainClass
  local project_name = config.projectName
  execute = execute or M.execute

  local function fail(err, fallback)
    callback(nil, (err and (err.message or tostring(err))) or fallback)
  end

  execute({ command = "vscode.java.resolveJavaExecutable", arguments = { main_class, project_name } }, function(java_err, java_exec)
    if java_err or type(java_exec) ~= "string" or java_exec == "" then
      fail(java_err, "could not resolve Java executable for " .. main_class)
      return
    end
    config.javaExec = java_exec

    resolve_classpath(execute, bufnr, { main_class, project_name }, function(path_err, paths)
      if path_err or type(paths) ~= "table" or (#(paths[1] or {}) == 0 and #(paths[2] or {}) == 0) then
        fail(path_err, "could not resolve classpath for " .. main_class)
        return
      end
      config.modulePaths = paths[1] or {}
      config.classPaths = paths[2] or {}

      local preview_args = vim.json.encode({
        className = main_class,
        projectName = project_name,
        inheritedOptions = true,
        expectedOptions = { ["org.eclipse.jdt.core.compiler.problem.enablePreviewFeatures"] = "enabled" },
      })
      execute({ command = "vscode.java.checkProjectSettings", arguments = { preview_args } }, function(preview_err, preview)
        if preview_err then
          fail(preview_err, "could not resolve preview-feature settings for " .. main_class)
          return
        end
        if preview then config.vmArgs = "--enable-preview" end
        callback(config, nil)
      end, bufnr)
    end)
  end, bufnr)
end

local function resolve(service, active, done)
  local bufnr = vim.fn.bufadd(service.metadata.source)
  vim.fn.bufload(bufnr)
  -- A hidden buffer loaded by the Services panel may not have run filetype detection.
  if vim.bo[bufnr].filetype == "" then
    vim.api.nvim_buf_call(bufnr, function() vim.cmd("filetype detect") end)
  end
  if #vim.lsp.get_clients({ name = "jdtls", bufnr = bufnr, _uninitialized = true }) == 0 then
    require("lazy").load({ plugins = { "nvim-jdtls" } })
    if not M.attach or not M.attach(bufnr) then
      return done(nil, "Could not start JDT LS for " .. service.name .. ". Check :LspInfo and the Java runtime.")
    end
  end
  local finished, timeout, client
  local function pending()
    return not finished and active()
  end
  local function finish(config, err)
    if finished then return end
    finished = true
    if timeout and not timeout:is_closing() then timeout:close() end
    if client and client._services_launch_owner == pending then
      client._services_launch_owner = nil
      client._services_launch_ready = config ~= nil and active()
    end
    if active() then done(config, err, bufnr) end
  end
  timeout = vim.defer_fn(function() finish(nil, "Timed out waiting for the Java workspace. Check :LspInfo and :JdtShowLogs.") end, 120000)

  local function check_client()
    if not pending() then return finish() end
    if java_client(bufnr) ~= client then
      return finish(nil, "JDT LS changed while resolving the service launch. Please retry.")
    end
    return true
  end

  local function execute(params, callback)
    if not check_client() then return end
    execute_command(client, params, function(err, result)
      if check_client() then callback(err, result) end
    end, bufnr)
  end

  local function when_ready()
    if not pending() then return finish() end
    client = java_client(bufnr)
    -- JDT can expose a partially populated provider map on concurrent first lookups.
    -- An inactive owner can be replaced even if its LSP request never responds.
    local owner = client and client._services_launch_owner
    if not client or not client._services_workspace_ready or (owner and owner()) then
      vim.defer_fn(when_ready, 200)
      return
    end
    if not client._services_launch_ready then client._services_launch_owner = pending end
    M.enrich_launch_config(service, bufnr, finish, execute)
  end
  when_ready()
end

-- Both launch modes resolve against the source buffer, then build with the selected Maven profile.
-- The final compile also writes filtered resources after the initial JDT LS import has finished.
function M.prepare(service, profile, override, context, done)
  resolve(service, context.active, function(config, err, bufnr)
    if not config then return done(nil, err) end
    local env = vim.tbl_extend("force", {}, service.env or {}, type(override.env) == "table" and override.env or {})
    local command = M.build_command(service, profile)
    scheduler:submit(service.metadata.project_root, {
      key = build_group(command, profile, env),
      service = service,
      profile = profile,
      env = env,
      command = command,
      active = context.active,
      track = context.track,
      finish = function(built, build_err)
        done(built and config or nil, build_err, bufnr)
      end,
    })
  end)
end

local function add_arguments(command, value)
  if type(value) == "string" and value ~= "" then
    vim.list_extend(command, require("dap.utils").splitstr(value))
  end
end

function M.run_command(config, override)
  local cmd = { config.javaExec }
  add_arguments(cmd, config.vmArgs)
  add_arguments(cmd, override.vmArgs)
  if type(override.springProfile) == "string" and override.springProfile ~= "" then
    table.insert(cmd, "-Dspring.profiles.active=" .. override.springProfile)
  end
  local separator = vim.fn.has("win32") == 1 and ";" or ":"
  if #config.modulePaths > 0 then vim.list_extend(cmd, { "--module-path", table.concat(config.modulePaths, separator) }) end
  if #config.classPaths > 0 then vim.list_extend(cmd, { "-cp", table.concat(config.classPaths, separator) }) end
  table.insert(cmd, config.mainClass)
  add_arguments(cmd, override.programArgs)
  return cmd
end

function M.prepare_run(service, profile, override, context, done)
  M.prepare(service, profile, override, context, function(config, err)
    if not config then return done(nil, err) end
    local ok, cmd = pcall(M.run_command, config, override)
    if not ok then return done(nil, tostring(cmd)) end
    done(cmd, nil, service.metadata.module_root)
  end)
end

return M
