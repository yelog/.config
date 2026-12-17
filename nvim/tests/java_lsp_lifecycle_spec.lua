local test_file = debug.getinfo(1, "S").source:gsub("^@", "")
local config_root = vim.fs.dirname(vim.fs.dirname(test_file))
package.path = config_root .. "/lua/?.lua;" .. config_root .. "/lua/?/init.lua;" .. package.path

local function assert_equal(expected, actual, message)
  message = message or "values differ"
  assert(
    vim.deep_equal(expected, actual),
    message .. "\nexpected: " .. vim.inspect(expected) .. "\nactual: " .. vim.inspect(actual)
  )
end

local java_lsp = require("custom.java_lsp")
local uv = vim.uv or vim.loop

local processes = {
  "    1     0     1 /sbin/launchd",
  "  100     1   100 nvim",
  "  101   100   101 /jdk25/bin/java -Declipse.application=org.eclipse.jdt.ls.core.id1 -data /tmp/workspace",
  "  102   100   102 /jdk25/bin/java -jar /spring/spring-boot-language-server.jar org.springframework.ide.vscode.boot.app.BootLanguageServerBootApp",
  "  103   100   100 /jdk25/bin/java -cp app.jar com.example.App",
  "  104   101   101 /jdk25/bin/java org.eclipse.jdt.internal.compiler.batch.Main",
  "  105   200   105 /jdk25/bin/java -Declipse.application=org.eclipse.jdt.ls.core.id1 -data /tmp/other",
  "  106   100   106 /bin/sh /mason/packages/jdtls/bin/jdtls --jvm-arg=-Xmx2G",
  "  107   100   107 /jdk25/bin/java -Xmx1G -jar /mason/share/vscode-spring-boot-tools/language-server.jar",
}

assert_equal(
  { "g:101", "g:102", "g:106", "g:107" },
  java_lsp.process_targets(processes, 100),
  "only this editor's Java LSP process groups should be targeted"
)
assert_equal(
  { "p:101", "p:104" },
  java_lsp.process_targets({
    "  100     1   100 nvim",
    "  101   100   100 /jdk25/bin/java -Declipse.application=org.eclipse.jdt.ls.core.id1",
    "  104   101   100 /bin/sh /lsp-helper",
  }, 100),
  "a server outside its own process group must target its descendants without signalling the editor's group"
)

local calls = {}
local callbacks = {}
local fake_client = { id = 7 }
local original_execute = function(command, param, timeout_ms)
  table.insert(calls, { kind = "original", command = command, param = param, timeout_ms = timeout_ms })
  return "original"
end
local bridge = {
  get_jdtls_client = function()
    return fake_client
  end,
  execute_command = original_execute,
}
package.loaded["spring_boot.jdtls"] = bridge
package.loaded["spring_boot.util"] = {
  execute_command = function(client, command, param, callback)
    table.insert(calls, { kind = "async", client = client, command = command, param = param })
    callbacks[command] = callback
  end,
}

local original_wait = vim.wait
vim.wait = function()
  error("classpath forwarding must not wait on the main thread")
end
java_lsp.install_spring_boot_classpath_forwarding()
java_lsp.install_spring_boot_classpath_forwarding()
assert_equal(
  vim.NIL,
  bridge.execute_command("sts.java.addClasspathListener", { callbackCommandId = "cb1" }, 8000),
  "classpath listener addition should acknowledge Spring Boot immediately"
)
assert_equal(
  vim.NIL,
  bridge.execute_command("sts.java.removeClasspathListener", { callbackCommandId = "cb1" }, 8000),
  "classpath listener removal should acknowledge Spring Boot immediately"
)
vim.wait = original_wait

assert_equal(2, #calls, "both classpath listener commands should be forwarded once")
assert_equal("async", calls[1].kind)
assert_equal(fake_client, calls[1].client)
assert_equal("sts.java.addClasspathListener", calls[1].command)
assert_equal({ callbackCommandId = "cb1" }, calls[1].param)
assert_equal("sts.java.removeClasspathListener", calls[2].command)
assert_equal("original", bridge.execute_command("sts.java.other", {}, 100), "other commands should keep the original adapter")
assert_equal("original", calls[3].kind)

local notifications = {}
local original_notify = vim.notify
vim.notify = function(message, level)
  table.insert(notifications, { message = message, level = level })
end
callbacks["sts.java.addClasspathListener"](nil, true)
callbacks["sts.java.removeClasspathListener"]({ message = "jdtls closed" })
assert(vim.wait(500, function()
  return #notifications == 1
end, 10), "asynchronous command failures should be reported")
vim.notify = original_notify
assert_equal(vim.log.levels.WARN, notifications[1].level)
assert(notifications[1].message:find("jdtls closed", 1, true), "the warning should retain the server error")

local function fake_clients()
  return {
    { name = "jdtls", initialized = true, exit_timeout = 10000 },
    { name = "spring-boot", initialized = true, exit_timeout = 10000 },
    { name = "yamlls", initialized = true, exit_timeout = 700 },
  }
end

local clients = fake_clients()
local spawned
local fake_handle = {}
assert_equal(
  fake_handle,
  java_lsp.prepare_exit({
    clients = clients,
    processes = processes,
    parent_pid = 100,
    grace_ms = 12500,
    spawn = function(targets, grace_ms)
      spawned = { targets = targets, grace_ms = grace_ms }
      return fake_handle
    end,
  }),
  "successful cleanup setup should be reported"
)
assert_equal(false, clients[1].exit_timeout, "editor exit should not wait on initialized JDTLS")
assert_equal(false, clients[2].exit_timeout, "editor exit should not wait on initialized Spring Boot LS")
assert_equal(700, clients[3].exit_timeout, "other language servers should keep their exit behavior")
assert_equal({ "g:101", "g:102", "g:106", "g:107" }, spawned.targets)
assert_equal(12500, spawned.grace_ms)

clients = fake_clients()
assert_equal(
  nil,
  java_lsp.prepare_exit({
    clients = clients,
    processes = processes,
    parent_pid = 100,
    spawn = function()
      return nil, "spawn failed"
    end,
  }),
  "a failed cleanup helper must not disable the built-in exit bound"
)
assert_equal(10000, clients[1].exit_timeout)
assert_equal(10000, clients[2].exit_timeout)

clients = fake_clients()
assert_equal(
  nil,
  java_lsp.prepare_exit({
    clients = clients,
    processes = { processes[1], processes[2], processes[5] },
    parent_pid = 100,
    spawn = function()
      error("must not spawn without Java LSP targets")
    end,
  }),
  "missing process targets should retain the built-in exit path"
)
assert_equal(10000, clients[1].exit_timeout)

local uninitialized
assert(
  java_lsp.prepare_exit({
    clients = {
      {
        name = "jdtls",
        initialized = false,
        stop = function(client)
          uninitialized = client
        end,
      },
    },
    processes = processes,
    parent_pid = 100,
    spawn = function()
      return fake_handle
    end,
  }),
  "an uninitialized Java server should also be handed to cleanup"
)
assert_equal("jdtls", uninitialized.name, "uninitialized servers should be terminated through the LSP client")

java_lsp.setup()
java_lsp.setup()
local group = vim.api.nvim_create_augroup("JavaLspExit", { clear = false })
assert_equal(1, #vim.api.nvim_get_autocmds({ group = group, event = "VimLeavePre" }), "exit setup should be idempotent")
vim.api.nvim_del_augroup_by_id(group)

local helper = java_lsp.cleanup_script()
assert_equal(1, vim.fn.filereadable(helper), "cleanup helper should be installed beside the Neovim config")

local function group_alive(pgid)
  return vim.system({ "/bin/kill", "-s", "0", "-" .. pgid }, { stdout = false, stderr = false }):wait(500).code == 0
end

local function start_group(command)
  local exited = false
  local handle
  handle = assert(uv.spawn("/bin/sh", {
    args = { "-c", command },
    detached = true,
    stdio = { nil, nil, nil },
  }, function()
    exited = true
    if handle and not handle:is_closing() then
      handle:close()
    end
  end))
  local pid = handle:get_pid()
  return pid, function()
    if not exited then
      vim.fn.system({ "/bin/kill", "-s", "KILL", "-" .. pid })
    end
  end
end

local function run_helper(pgid, grace_ms)
  local started = uv.hrtime()
  local result = vim.system({ "/bin/sh", helper, tostring(grace_ms), "g:" .. pgid }, {
    stdout = false,
    stderr = false,
  }):wait(5000)
  assert_equal(0, result.code, "cleanup helper should complete")
  assert(
    vim.wait(1000, function()
      return not group_alive(pgid)
    end, 20),
    "cleanup helper should leave no process in the Java LSP group"
  )
  return (uv.hrtime() - started) / 1e6
end

local grace_pid, stop_grace = start_group("sleep 30 & wait")
local ok, elapsed_or_error = pcall(run_helper, grace_pid, 100)
stop_grace()
assert(ok, elapsed_or_error)
assert(elapsed_or_error >= 100, "the helper should allow the grace period before terminating")
assert(elapsed_or_error < 1800, "a responsive server should stop shortly after the grace period")

local timed_pid, stop_timed = start_group("sleep 30 & wait")
ok, elapsed_or_error = pcall(run_helper, timed_pid, 1000)
stop_timed()
assert(ok, elapsed_or_error)
assert(elapsed_or_error >= 1000, "the helper should honor a longer grace period")
assert(elapsed_or_error < 1700, "the helper should not significantly overshoot its grace period")

local stubborn_pid, stop_stubborn = start_group("trap '' TERM; sleep 30 & wait")
ok, elapsed_or_error = pcall(run_helper, stubborn_pid, 100)
stop_stubborn()
assert(ok, elapsed_or_error)
assert(elapsed_or_error >= 850, "the helper should wait for TERM before sending KILL")
assert(elapsed_or_error < 3000, "the helper should escalate an ignored TERM and reap the group")

print("java-lsp-lifecycle-tests: ok")
