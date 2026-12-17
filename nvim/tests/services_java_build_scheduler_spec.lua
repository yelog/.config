local test_file = debug.getinfo(1, "S").source:gsub("^@", "")
local config_root = vim.fs.dirname(vim.fs.dirname(test_file))
package.path = table.concat({
  config_root .. "/lua/?.lua",
  config_root .. "/lua/?/init.lua",
  package.path,
}, ";")

local Scheduler = require("services.java_build_scheduler")

local function wait_for(predicate, message)
  assert(vim.wait(1000, predicate, 5), message)
end

local function wait_without(predicate, timeout, message)
  assert(not vim.wait(timeout, predicate, 5), message)
end

local function new_scenario(opts)
  local builds = {}
  local scheduler = Scheduler.new(vim.tbl_extend("force", {
    batch_window_ms = 15,
    startup_poll_ms = 4,
    startup_timeout_ms = 160,
    compile = function(requests, complete)
      local build = {
        requests = requests,
        complete = complete,
        killed = {},
      }
      function build:kill(signal) table.insert(self.killed, signal) end
      table.insert(builds, build)
      return build
    end,
  }, opts or {}))
  return scheduler, builds
end

local function new_request(name, key, opts)
  opts = opts or {}
  local service = {
    name = name,
    status = "STARTING",
    generation = opts.generation or 1,
    metadata = { ready = false },
  }
  local request = {
    key = key,
    service = service,
    finishes = {},
  }
  request.active = function() return service.status == "STARTING" end
  request.track = function(proxy) request.proxy = proxy end
  request.finish = function(built, err)
    table.insert(request.finishes, { built = built, err = err })
    if built then
      service.status = opts.debug and "DEBUGGING" or "RUNNING"
    end
  end
  return request
end

do
  local scheduler, builds = new_scenario()
  local first, second = new_request("First", "dev"), new_request("Second", "dev")
  scheduler:submit("/repo", first)
  scheduler:submit("/repo", second)

  wait_for(function() return #builds == 1 end, "requests within the batch window should start one compile")
  assert(#builds[1].requests == 2, "compatible requests should be compiled together")
  assert(#first.finishes == 0 and #second.finishes == 0, "launches must wait for the shared compile")
  builds[1].complete(true)
  assert(#first.finishes == 1 and first.finishes[1].built == true, "the first service should launch after compilation")
  assert(#second.finishes == 1 and second.finishes[1].built == true, "the second service should launch in parallel")

  local third = new_request("Third", "dev")
  scheduler:submit("/repo", third)
  wait_without(function() return #builds > 1 end, 60, "a subsequent compile must wait for an unready JVM")
  first.service.metadata.ready = true
  wait_without(function() return #builds > 1 end, 30, "every JVM from the previous batch must settle")
  second.service.metadata.ready = true
  wait_for(function() return #builds == 2 end, "ready services should release the next compile")
  assert(#builds[2].requests == 1 and builds[2].requests[1] == third,
    "the next compile should contain only new requests")
  builds[2].complete(true)
  assert(#third.finishes == 1 and third.finishes[1].built == true)
  scheduler:reset()
end

do
  local scheduler, builds = new_scenario()
  local first = new_request("Failed", "dev")
  scheduler:submit("/repo", first)
  wait_for(function() return #builds == 1 end, "the first batch should compile")
  builds[1].complete(true)

  local second = new_request("NextProfile", "prod")
  scheduler:submit("/repo", second)
  wait_without(function() return #builds > 1 end, 60, "a different profile must wait for the running batch")
  first.service.status = "FAILED"
  wait_for(function() return #builds == 2 end, "a failed JVM should release the next batch")
  assert(#builds[2].requests == 1 and builds[2].requests[1] == second, "different profile requests must stay isolated")
  builds[2].complete(false, "compiler error")
  assert(#second.finishes == 1 and second.finishes[1].built == false
    and second.finishes[1].err == "compiler error", "build failures should reach their own batch")

  local third = new_request("AfterFailure", "dev")
  scheduler:submit("/repo", third)
  wait_for(function() return #builds == 3 end, "a failed build must not leave a startup barrier")
  builds[3].complete(true)
  assert(#third.finishes == 1 and third.finishes[1].built == true)
  scheduler:reset()
end

do
  local scheduler, builds = new_scenario({ startup_timeout_ms = 45 })
  local first = new_request("Slow", "dev")
  scheduler:submit("/repo", first)
  wait_for(function() return #builds == 1 end, "the slow batch should compile")
  builds[1].complete(true)
  local second = new_request("AfterTimeout", "prod")
  scheduler:submit("/repo", second)
  wait_for(function() return #builds == 2 end, "the startup timeout should release the next compile")
  assert(first.service.status == "RUNNING" and first.service.metadata.ready == false,
    "timeout should not require the service to report readiness")
  builds[2].complete(true)
  scheduler:reset()
end

do
  local scheduler, builds = new_scenario()
  local first = new_request("OldGeneration", "dev")
  scheduler:submit("/repo", first)
  wait_for(function() return #builds == 1 end, "the original batch should compile")
  builds[1].complete(true)
  local second = new_request("NewGeneration", "prod")
  scheduler:submit("/repo", second)
  first.service.generation = 2
  wait_for(function() return #builds == 2 end, "a newer service generation should retire the old startup barrier")
  builds[2].complete(true)
  scheduler:reset()
end

do
  local scheduler, builds = new_scenario()
  local first, second = new_request("Cancelled", "dev"), new_request("Remaining", "dev")
  scheduler:submit("/repo", first)
  scheduler:submit("/repo", second)
  wait_for(function() return #builds == 1 end, "both requests should share a compile")
  assert(first.proxy and second.proxy, "each waiting service should track a scoped compiler handle")

  first.service.status = "STOPPING"
  first.proxy:kill(15)
  wait_for(function() return #first.finishes == 1 end, "a stopped service should receive cancellation")
  assert(first.finishes[1].built == false and first.finishes[1].err == "build cancelled")
  assert(#builds[1].killed == 0 and #second.finishes == 0,
    "cancelling one waiter must keep a shared compile alive for the others")
  builds[1].complete(true)
  assert(#second.finishes == 1 and second.finishes[1].built == true, "remaining services should launch normally")
  assert(#first.finishes == 1, "cancelled services must not receive another completion")

  second.service.metadata.ready = true
  local third, fourth = new_request("CancelAllA", "dev"), new_request("CancelAllB", "dev")
  scheduler:submit("/repo", third)
  scheduler:submit("/repo", fourth)
  wait_for(function() return #builds == 2 end, "the next batch should compile after readiness")
  third.service.status, fourth.service.status = "STOPPING", "STOPPING"
  third.proxy:kill(15)
  assert(#builds[2].killed == 0, "the shared compiler should survive a partial cancellation")
  fourth.proxy:kill(9)
  assert(vim.deep_equal({ 9 }, builds[2].killed), "the shared compiler should stop when every waiter cancels")
  wait_for(function() return #third.finishes == 1 and #fourth.finishes == 1 end, "all cancelled waiters should settle")

  local next_request = new_request("AfterCancel", "prod")
  scheduler:submit("/repo", next_request)
  wait_without(function() return #builds > 2 end, 50, "a new compile must wait for the cancelled compiler to exit")
  builds[2].complete(false, "terminated")
  wait_for(function() return #builds == 3 end, "compiler exit should release the queue after cancellation")
  builds[3].complete(true)
  assert(#next_request.finishes == 1 and next_request.finishes[1].built == true)
  scheduler:reset()
end

do
  local scheduler = Scheduler.new({
    batch_window_ms = 5,
    compile = function(_, complete)
      complete(true)
      return nil
    end,
  })
  local request = new_request("Synchronous", "dev")
  scheduler:submit("/repo", request)
  wait_for(function() return #request.finishes == 1 end, "synchronous compilers should settle without a process handle")
  assert(request.finishes[1].built == true and request.proxy == nil)
  scheduler:reset()
end

print("services-java-build-scheduler-tests: ok")
