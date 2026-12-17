local file = debug.getinfo(1, "S").source:sub(2)
vim.opt.rtp:prepend(vim.fs.dirname(vim.fs.dirname(vim.fn.fnamemodify(file, ":p"))))
vim.opt.rtp:append(vim.fn.stdpath("data") .. "/lazy/nvim-dap")

local workspace = require("services.java_workspace")
workspace._scheduler:reset()
workspace._scheduler.batch_window_ms = 20
workspace._scheduler.startup_poll_ms = 5
workspace._scheduler.startup_timeout_ms = 160
local root = vim.fn.tempname()
vim.fn.mkdir(root .. "/.nvim", "p")
local classes = { root .. "/server/target/classes", root .. "/shared library/target/classes", "/external/dependency.jar" }
local client = {
  _services_workspace_ready = true,
  server_capabilities = { executeCommandProvider = { commands = {
    "vscode.java.resolveJavaExecutable", "vscode.java.resolveClasspath", "vscode.java.checkProjectSettings",
  } } },
  request = function(_, _, params, callback)
    local responses = {
      ["vscode.java.resolveJavaExecutable"] = "/project-jdk/bin/java",
      ["vscode.java.resolveClasspath"] = { { "/named modules" }, classes },
      ["vscode.java.checkProjectSettings"] = true,
    }
    callback(nil, responses[params.command])
    return true
  end,
}
local get_clients = vim.lsp.get_clients
vim.lsp.get_clients = function() return { client } end
local builds, launches = {}, {}
workspace.prepare_build = function(service, profile, complete, _, env, command)
  local build = { name = service.name, profile = profile, complete = complete, env = env, command = command }
  function build:kill(signal) self.signal = signal end
  table.insert(builds, build)
  return build
end
local runtime = require("services.runtime").new({
  spawn = function(command, opts, on_exit)
    table.insert(launches, { command = command, opts = opts, on_exit = on_exit })
    return { kill = function() end }
  end,
})

local function register(name, module)
  local source = root .. "/" .. name .. ".java"
  vim.fn.writefile({ "class " .. name .. " {}" }, source)
  return runtime:register({
    key = name, name = name, cwd = root, service_type = "springboot",
    prepare_launch = workspace.prepare_run,
    metadata = {
      source = source, project_root = root, module_root = root .. "/server", main_class = name, project_name = "server",
      module = module, build_cmd = { "mvn", "-pl", module, "-am", "compile" },
    },
  })
end
local first, second = register("First", "apps/first"), register("Second", "apps/second")
vim.fn.writefile({vim.json.encode({ defaults = {
  mavenProfile = "build-dev", springProfile = "app-dev", env = { REGION = "local" },
  vmArgs = '-Dlabel="two words"', programArgs = '--name "two words"',
} })}, root .. "/.nvim/services.json")

assert(runtime:start(first.key, { profile = "panel-default" }))
assert(runtime:start(second.key))
assert(vim.wait(500, function() return #builds == 1 end), "requests in the same batch window should share one build")
assert(#launches == 0, "services should wait until the shared build completes")
assert(builds[1].profile == "build-dev" and builds[1].env.REGION == "local")
assert(vim.deep_equal({ "mvn", "-Pbuild-dev", "-pl", "apps/first,apps/second", "-am", "compile" }, builds[1].command),
  vim.inspect(builds[1].command))
assert(runtime:stop(second.key), "a queued service can be stopped")
assert(runtime:restart(first.key))
assert(builds[1].signal == 15, "restart must stop the earlier compiler")
builds[1].complete(false, "terminated")
assert(vim.wait(500, function() return #builds == 2 end))
assert(builds[2].name == first.name and #launches == 0, "cancelled builds must never start a JVM")
builds[2].complete(true)
assert(#launches == 1 and first.status == "RUNNING" and second.status == "STOPPED")
local expected = { "/project-jdk/bin/java", "--enable-preview", "-Dlabel=two words", "-Dspring.profiles.active=app-dev",
  "--module-path", "/named modules", "-cp", table.concat(classes, vim.fn.has("win32") == 1 and ";" or ":"),
  "First", "--name", "two words" }
assert(vim.deep_equal(launches[1].command, expected), vim.inspect(launches[1].command))
assert(launches[1].opts.cwd == root .. "/server" and launches[1].opts.env.REGION == "local")

first.metadata.ready = true
assert(runtime:start(second.key))
assert(vim.wait(500, function() return #builds == 3 end))
builds[3].complete(false, "compiler error")
assert(second.status == "FAILED" and second.last_error == "compiler error" and #launches == 1)
launches[1].on_exit({ code = 0 })

-- Drive only the retry timers manually so the backoff and cancellation checks are deterministic.
do
  local missing = "Failed to resolve classpath: Referenced classpath provider does not exist: "
    .. "org.eclipse.m2e.launchconfig.classpathProvider"
  local request, defer = client.request, vim.defer_fn
  local attempts, delays, retry, message = 0, {}, nil, missing
  vim.defer_fn = function(fn, ms)
    if ms ~= 100 and ms ~= 300 and ms ~= 600 then return defer(fn, ms) end
    assert(not retry, "only one retry may be pending")
    table.insert(delays, ms)
    retry = fn
  end
  function client:request(method, params, callback, bufnr)
    if params.command == "vscode.java.resolveClasspath" then
      attempts = attempts + 1
      if message then
        callback({ message = message })
        return true
      end
    elseif params.command == "vscode.java.resolveJavaExecutable" then
      assert(attempts == 0, "classpath retries must not restart resolution")
    end
    return request(self, method, params, callback, bufnr)
  end
  local function tick()
    local fn = assert(retry, "expected a pending classpath retry")
    retry = nil
    fn()
  end

  local resolved
  workspace.enrich_launch_config(first, vim.fn.bufadd(first.metadata.source), function(config) resolved = config end)
  assert(not resolved and attempts == 1)
  message = nil
  tick()
  assert(resolved and resolved.classPaths == classes and attempts == 2 and not retry)

  attempts, delays, message = 0, {}, missing
  assert(runtime:start(second.key))
  for _ = 1, 3 do
    assert(second.status == "STARTING")
    tick()
  end
  assert(vim.deep_equal(delays, { 100, 300, 600 }) and attempts == 4 and not retry)
  assert(second.status == "FAILED" and second.last_error == missing, "exhausted retries must keep the original error")

  attempts, message = 0, missing .. "Other"
  assert(runtime:start(second.key))
  assert(not retry and attempts == 1 and second.last_error == message, "unrelated providers must fail immediately")
  attempts, message = 0, missing
  assert(runtime:start(second.key) and runtime:stop(second.key))
  tick()
  assert(attempts == 1 and not retry and #builds == 3, "stopping during backoff must cancel the retry")
  client.request, vim.defer_fn = request, defer
end

-- Delay the last request so a second launch cannot slip in between the three resolution steps.
local function cold_client(id)
  local server = {
    -- A new workspace can advertise only built-in commands before Java Debug loads.
    id = id, _services_workspace_ready = true,
    server_capabilities = { executeCommandProvider = { commands = { "java.project.getSettings" } } },
    started = 0, pending = {},
  }
  function server:request(method, params, callback)
    if params.command == "vscode.java.resolveJavaExecutable" then
      self.started = self.started + 1
    elseif params.command == "vscode.java.checkProjectSettings" then
      table.insert(self.pending, callback)
      return true
    end
    return client.request(self, method, params, callback)
  end
  return server
end

local third, separate = register("Third", "apps/third"), register("Separate", "apps/separate")
local separate_bufnr = vim.fn.bufadd(separate.metadata.source)
local current, other = cold_client(1), cold_client(2)
vim.lsp.get_clients = function(opts)
  if not opts then return {} end
  return { opts.bufnr == separate_bufnr and other or current }
end
assert(runtime:start(first.key) and runtime:start(second.key) and runtime:start(third.key))
assert(runtime:start(separate.key))
assert(current.started == 1 and other.started == 1, "each cold JDT LS client must resolve exactly one service")
local failure = { message = "project settings unavailable" }
other.pending[1](failure)
current.pending[1](nil, false)
assert(vim.wait(750, function() return #current.pending == 3 end), "both waiters must resolve in parallel before Maven finishes")
assert(#builds == 4 and builds[4].name == first.name)
current.pending[2](failure)
current.pending[3](failure)
builds[4].complete(false, "compiler error")

for id, action in ipairs({ "fail", "stop", "restart", "timeout" }) do
  current = cold_client(id + 2)
  local defer, expire = vim.defer_fn, nil
  if action == "timeout" then
    vim.defer_fn = function(fn, ms)
      if ms == 120000 then expire = fn end
      return defer(fn, ms)
    end
  end
  assert(runtime:start(first.key))
  vim.defer_fn = defer
  if action == "restart" then
    assert(runtime:restart(first.key))
  else
    assert(runtime:start(second.key))
    assert(current.started == 1, "a new client must start cold")
    if action == "fail" then
      current.pending[1](failure)
      assert(first.last_error == failure.message)
    elseif action == "stop" then
      assert(runtime:stop(first.key))
    else
      expire()
      assert(first.last_error:find("Timed out", 1, true))
    end
  end
  assert(vim.wait(750, function() return #current.pending == 2 end), action .. " must release the next launch")
  if action ~= "fail" then current.pending[1](nil, false) end
  assert(runtime:start(third.key))
  assert(current.started == 2, action .. " must leave the replacement launch exclusive")
  assert(runtime:stop(third.key))
  current.pending[2](failure)
  assert(#builds == 4 and #launches == 1, action .. " must ignore stale replies")
end

current = cold_client(7)
assert(runtime:start(first.key))
local respond = current.pending[1]
current = cold_client(8)
respond(nil, false)
assert(first.status == "FAILED" and first.last_error:find("JDT LS changed", 1, true))
assert(#builds == 4 and current.started == 0, "a replaced client's result must not trigger a build or reuse a new client")

function current:request(_, params, callback)
  callback({ code = -32601, message = "No delegateCommandHandler for " .. params.command })
  return true
end
assert(runtime:start(first.key))
assert(first.status == "FAILED" and first.last_error:find("java-debug-adapter", 1, true),
  "a missing Java Debug command should still explain which bundle to check")

vim.lsp.get_clients = function() return { client } end
client._services_workspace_ready = false
assert(runtime:start(second.key))
assert(runtime:restart(second.key), "restart while importing must replace the pending launch")
runtime:begin_shutdown()
client._services_workspace_ready = true
vim.wait(250, function() return #builds > 4 end)
assert(runtime:is_shutdown_complete() and #builds == 4 and #launches == 1)
vim.lsp.get_clients = get_clients
workspace._scheduler:reset()
vim.fn.delete(root, "rf")
print("services-java-workspace-tests: ok")
