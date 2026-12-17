local test_file = debug.getinfo(1, "S").source:gsub("^@", "")
local config_root = vim.fs.dirname(vim.fs.dirname(test_file))
package.path = table.concat({
  config_root .. "/lua/?.lua",
  config_root .. "/lua/?/init.lua",
  package.path,
}, ";")

local function assert_equal(expected, actual, message)
  if not vim.deep_equal(expected, actual) then
    error((message or "values differ")
      .. "\nexpected: " .. vim.inspect(expected)
      .. "\nactual:   " .. vim.inspect(actual))
  end
end

local function wait_for(predicate, message)
  assert(vim.wait(1000, predicate, 5), message)
end

local workspace = require("services.java_workspace")
workspace._scheduler:reset()
workspace._scheduler.batch_window_ms = 20
workspace._scheduler.startup_poll_ms = 5
workspace._scheduler.startup_timeout_ms = 180

assert_equal({ "mvn", "-Pdev", "-pl", "apps/pay,apps/user", "-am", "compile" }, workspace.batch_command({
  { command = { "mvn", "-Pdev", "-pl", "apps/user", "-am", "compile" } },
  { command = { "mvn", "-Pdev", "-pl", "apps/pay", "-am", "compile" } },
}), "compatible Maven modules should be combined into one reactor compile")
assert_equal({ "mvn", "-Pdev", "-pl", "apps/user", "-am", "compile" }, workspace.batch_command({
  { command = { "mvn", "-Pdev", "-pl", "apps/user", "-am", "compile" } },
  { command = { "mvn", "-Pdev", "-pl", "apps/user", "-am", "compile" } },
}), "duplicate modules should be compiled once")
assert_equal({ "mvn", "-Pdev", "compile" }, workspace.batch_command({
  { command = { "mvn", "-Pdev", "-pl", "apps/user", "-am", "compile" } },
  { command = { "mvn", "-Pdev", "compile" } },
}), "a whole-project compile should subsume module selectors")
assert_equal(nil, workspace.batch_command({
  { command = { "mvn", "-Pdev", "-pl", "apps/user", "-am", "compile" } },
  { command = { "mvn", "-Pprod", "-pl", "apps/user", "-am", "compile" } },
}), "different profiles must never share one Maven command")
assert_equal(nil, workspace.batch_command({
  { command = { "./gradlew", "classes" } },
  { command = { "./gradlew", "classes" } },
}), "non-Maven compile commands should remain single-request builds")

local root = vim.fn.tempname()
vim.fn.mkdir(root .. "/.nvim", "p")
local client = {
  _services_workspace_ready = true,
  server_capabilities = { executeCommandProvider = { commands = {
    "vscode.java.resolveJavaExecutable", "vscode.java.resolveClasspath", "vscode.java.checkProjectSettings",
  } } },
  request = function(_, _, params, callback)
    local responses = {
      ["vscode.java.resolveJavaExecutable"] = "/project-jdk/bin/java",
      ["vscode.java.resolveClasspath"] = { {}, { root .. "/shared/target/classes" } },
      ["vscode.java.checkProjectSettings"] = false,
    }
    callback(nil, responses[params.command])
    return true
  end,
}
local get_clients = vim.lsp.get_clients
vim.lsp.get_clients = function() return { client } end

local builds = {}
workspace.prepare_build = function(service, profile, complete, _, env, command)
  local build = {
    service = service,
    profile = profile,
    env = env,
    command = command,
    complete = complete,
  }
  function build:kill() end
  table.insert(builds, build)
  return build
end

local function new_service(name, module, env)
  local source = root .. "/" .. name .. ".java"
  vim.fn.writefile({ "class " .. name .. " {}" }, source)
  return {
    name = name,
    service_type = "springboot",
    env = env,
    metadata = {
      source = source,
      project_root = root,
      module_root = root .. "/" .. module,
      module = module,
      project_name = name,
      main_class = name,
      build_cmd = { "mvn", "-pl", module, "-am", "compile" },
    },
  }
end

local function submit(service, profile, override, mode)
  service.status = "STARTING"
  service.generation = (service.generation or 0) + 1
  service.metadata.ready = false
  local request = { service = service, completions = {} }
  request.active = function() return service.status == "STARTING" and not request.cancelled end
  request.track = function(process) request.process = process end
  workspace.prepare(service, profile, override or {}, {
    active = request.active,
    track = request.track,
  }, function(config, err)
    table.insert(request.completions, { config = config, err = err })
    if config then service.status = mode == "debug" and "DEBUGGING" or "RUNNING" end
  end)
  return request
end

local run_user = submit(new_service("RunUser", "apps/user", { REGION = "cn" }), "dev", {}, "run")
local debug_pay = submit(new_service("DebugPay", "apps/pay", { REGION = "cn" }), "dev", {}, "debug")
wait_for(function() return #builds == 1 end, "Run and Debug requests should share one batch")
assert_equal({ "mvn", "-Pdev", "-pl", "apps/pay,apps/user", "-am", "compile" }, builds[1].command,
  "Run and Debug should compile their modules together")
assert(#run_user.completions == 0 and #debug_pay.completions == 0, "neither launch should start before compilation")
builds[1].complete(true)
assert(#run_user.completions == 1 and run_user.completions[1].config ~= nil
  and run_user.service.status == "RUNNING", "Run should launch after the shared compile")
assert(#debug_pay.completions == 1 and debug_pay.completions[1].config ~= nil
  and debug_pay.service.status == "DEBUGGING", "Debug should launch from the same completed batch")
run_user.service.metadata.ready = true
debug_pay.service.metadata.ready = true

local dev_shared = new_service("DevShared", "apps/shared", { REGION = "cn" })
local dev_shared_peer = submit(dev_shared, "dev", {}, "run")
local dev_other_region = new_service("DevOtherRegion", "apps/region", { REGION = "eu" })
local dev_region_peer = submit(dev_other_region, "dev", {}, "run")
local prod_shared = new_service("ProdShared", "apps/prod", { REGION = "cn" })
local prod_peer = submit(prod_shared, "prod", {}, "run")

-- Incompatible requests flush the pending dev/cn batch and create isolated FIFO batches.
assert_equal(2, #builds, "the first incompatible request should start the dev/cn compile")
assert_equal({ "mvn", "-Pdev", "-pl", "apps/shared", "-am", "compile" }, builds[2].command)
assert_equal("cn", builds[2].env.REGION, "the merged dev/cn build should retain its build environment")
assert_equal(0, #prod_peer.completions, "the prod request must wait for its own compile")
assert(vim.wait(60, function() return #builds > 2 end) == false,
  "queued batches must wait for services launched by the previous compile")

builds[2].complete(true)
wait_for(function() return #dev_shared_peer.completions == 1 end, "the dev/cn batch should launch its service")
assert_equal("RUNNING", dev_shared_peer.service.status)
assert(vim.wait(40, function() return #builds > 2 end) == false,
  "an unready service must block later batches even after their debounce window")

dev_shared_peer.service.metadata.ready = true
wait_for(function() return #builds == 3 end, "readiness should release the different-environment batch")
assert_equal({ "mvn", "-Pdev", "-pl", "apps/region", "-am", "compile" }, builds[3].command,
  "a different build environment must remain isolated")
assert_equal("eu", builds[3].env.REGION)
builds[3].complete(true)
wait_for(function() return #dev_region_peer.completions == 1 end, "the different-environment batch should launch")

assert(vim.wait(40, function() return #builds > 3 end) == false,
  "the prod batch must wait for the newly launched service")
dev_region_peer.service.metadata.ready = true
wait_for(function() return #builds == 4 end, "readiness should release the different-profile batch")
assert_equal({ "mvn", "-Pprod", "-pl", "apps/prod", "-am", "compile" }, builds[4].command,
  "the prod profile must remain isolated")
assert_equal("prod", builds[4].profile)
assert_equal("cn", builds[4].env.REGION)
builds[4].complete(true)
wait_for(function() return #prod_peer.completions == 1 end, "the prod batch should launch")
assert_equal("RUNNING", prod_shared.status)

vim.lsp.get_clients = get_clients
workspace._scheduler:reset()
vim.fn.delete(root, "rf")
print("services-java-workspace-scheduling-tests: ok")
