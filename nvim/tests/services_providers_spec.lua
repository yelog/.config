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

local temp_dir = vim.fn.tempname()
local project_root = temp_dir .. "/project"
local source_dir = project_root .. "/src/main/java/com/example/order"
vim.fn.mkdir(project_root .. "/.git", "p")
vim.fn.mkdir(source_dir, "p")
vim.fn.writefile({ "<project><artifactId>orders</artifactId></project>" }, project_root .. "/pom.xml")
vim.fn.writefile({
  "package com.example.order;",
  "@SpringBootApplication",
  "public class OrderApplication {}",
}, source_dir .. "/OrderApplication.java")

local springboot = require("services.providers.springboot")
local spring_definitions = springboot.discover({ dir = source_dir })
assert_equal(1, #spring_definitions, "one Spring service should be discovered")
local spring = spring_definitions[1]
assert_equal("springboot", spring.service_type, "Spring definitions should have a type")
assert_equal("OrderApplication", spring.name, "Spring definitions should use the class name")
assert_equal("springboot::" .. project_root .. "::com.example.order.OrderApplication", spring.key,
  "Spring definitions should use a stable key")
assert_equal("com.example.order.OrderApplication", spring.metadata.main_class,
  "Spring definitions should retain the main class")
assert_equal(project_root, spring.metadata.project_root, "Spring definitions should retain the project root")
assert_equal("ALWAYS", spring.env.SPRING_OUTPUT_ANSI_ENABLED,
  "Spring services should force application ANSI colors through non-TTY pipes")
local workspace = require("services.java_workspace")
assert(type(spring.prepare_launch) == "function", "Maven Run should prepare a workspace JVM")
assert_equal({ "mvn", "-Pdev", "compile" }, workspace.build_command(spring, "dev"),
  "a single-module service should compile from its project root")
local nested = project_root .. "/apps/order"
local nested_source = nested .. "/src/main/java/example"
vim.fn.mkdir(nested_source, "p")
vim.fn.writefile({ "<project><artifactId>order-server</artifactId></project>" }, nested .. "/pom.xml")
vim.fn.writefile({ "package example;", "@SpringBootApplication", "class Server {}" }, nested_source .. "/Server.java")
local definitions = springboot.discover({ dir = nested })
local server = assert(vim.iter(definitions):find(function(item) return item.name == "Server" end))
assert_equal({ "mvn", "-Pdev", "-pl", "apps/order", "-am", "compile" }, workspace.build_command(server, "dev"),
  "nested services must compile their upstream modules in the same reactor")
assert_equal("order-server", server.metadata.project_name, "JDT LS needs the artifact ID, not the directory name")
vim.fn.delete(project_root .. "/apps", "rf")

local spring_metadata = vim.deepcopy(spring.metadata)
assert(spring.parse_line(spring_metadata, "Tomcat started on port(s): 8080 (http) with context path '/api'"),
  "Spring parser should report a port update")
assert_equal("http://localhost:8080/api", spring_metadata.url, "Spring parser should build the service URL")
assert(spring.parse_line(spring_metadata, "Started OrderApplication in 1.23 seconds"),
  "Spring parser should report readiness")
assert_equal(true, spring_metadata.ready, "Spring parser should mark services ready")

vim.fn.writefile({
  '{',
  '  "name": "demo-web",',
  '  "scripts": { "dev": "vite", "build": "vite build" }',
  '}',
}, project_root .. "/package.json")
vim.fn.writefile({}, project_root .. "/package-lock.json")

local npm = require("services.providers.npm")
local npm_definitions = npm.discover({ dir = project_root })
assert_equal(2, #npm_definitions, "npm provider should discover every script")
local npm_dev
for _, definition in ipairs(npm_definitions) do
  if definition.name == "dev" then npm_dev = definition end
end
assert(npm_dev, "npm provider should expose the dev script")
assert_equal("npm", npm_dev.service_type, "npm definitions should have a type")
assert_equal({ "npm", "run", "dev" }, npm_dev.cmd, "npm provider should select npm from its lockfile")
assert_equal("npm::" .. project_root .. "::dev", npm_dev.key, "npm definitions should use a stable key")
assert_equal("1", npm_dev.env.FORCE_COLOR, "npm provider should force color through non-TTY pipes")
assert_equal({ "pnpm", "run", "dev", "--host", "0.0.0.0" },
  npm_dev.prepare(npm_dev, nil, { packageManager = "pnpm", arguments = "--host 0.0.0.0" }),
  "npm preparation should apply the configured manager and arguments")

local npm_metadata = vim.deepcopy(npm_dev.metadata)
assert(npm_dev.parse_line(npm_metadata, "VITE v8.0.0 ready in 3204 ms"),
  "npm parser should report Vite readiness")
assert(npm_dev.parse_line(npm_metadata, "  Local:   http://localhost:5174/"),
  "npm parser should report Vite port discovery")
assert_equal("http://localhost:5174", npm_metadata.url, "npm parser should build the service URL")

local vitepress_metadata = vim.deepcopy(npm_dev.metadata)
assert(npm_dev.parse_line(vitepress_metadata, "  Local:   http://localhost:5173/"),
  "npm parser should mark VitePress Local output as ready")
assert_equal(true, vitepress_metadata.ready, "VitePress Local output should mark service ready")
assert_equal("http://localhost:5173", vitepress_metadata.url, "VitePress parser should build Local URL")

package.loaded["custom.services"] = {
  load = function()
    return {
      {
        name = "redis",
        cmd = { "redis-server" },
        auto_restart = true,
        health_check = "redis-cli ping",
      },
    }
  end,
}
local custom = require("services.providers.custom")
local custom_definitions = custom.discover({ dir = project_root })
assert_equal(1, #custom_definitions, "custom provider should load project services")
assert_equal("service::redis", custom_definitions[1].key, "custom services should use name keys")
assert_equal(true, custom_definitions[1].restart.auto, "custom restart configuration should be preserved")
assert_equal("redis-cli ping", custom_definitions[1].health_check, "custom health checks should be preserved")

local providers = require("services.providers")
local all_definitions = providers.discover(project_root)
assert_equal(4, #all_definitions, "combined discovery should include every provider definition")
assert_equal("npm", all_definitions[1].service_type, "combined discovery should be sorted by type and name")

vim.fn.delete(temp_dir, "rf")
print("services-provider-tests: ok")
