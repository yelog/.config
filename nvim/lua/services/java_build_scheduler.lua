local M = {}

local Scheduler = {}
Scheduler.__index = Scheduler

local defaults = {
  batch_window_ms = 350,
  startup_poll_ms = 100,
  startup_timeout_ms = 120000,
}

local terminal_statuses = {
  STOPPED = true,
  FAILED = true,
  RESTART_PENDING = true,
}

function M.new(opts)
  opts = opts or {}
  return setmetatable({
    batch_window_ms = opts.batch_window_ms or defaults.batch_window_ms,
    startup_poll_ms = opts.startup_poll_ms or defaults.startup_poll_ms,
    startup_timeout_ms = opts.startup_timeout_ms or defaults.startup_timeout_ms,
    compile = opts.compile,
    defer = opts.defer or vim.defer_fn,
    schedule = opts.schedule or vim.schedule,
    now = opts.now or function() return vim.uv.now() end,
    roots = {},
  }, Scheduler)
end

function Scheduler:_enqueue(root, batch)
  batch.state = "queued"
  table.insert(root.queue, batch)
end

function Scheduler:_flush(root)
  local batch = root.pending
  if not batch then return end
  root.pending = nil
  if batch.state ~= "collecting" then return end
  self:_enqueue(root, batch)
  self:_pump(root)
end

function Scheduler:submit(root_key, request)
  assert(type(root_key) == "string" and root_key ~= "", "Java build scheduler requires a reactor root")
  assert(type(request) == "table" and type(request.key) == "string", "Java build request requires a group key")

  local root = self.roots[root_key]
  if not root then
    root = {
      key = root_key,
      pending = nil,
      queue = {},
      current = nil,
      waiters = {},
      polling = false,
    }
    self.roots[root_key] = root
  end

  local pending = root.pending
  if pending and pending.key == request.key then
    table.insert(pending.requests, request)
    return
  end
  if pending then self:_flush(root) end

  local batch = {
    key = request.key,
    requests = { request },
    state = "collecting",
  }
  root.pending = batch
  self.defer(function()
    if self.roots[root_key] ~= root or root.pending ~= batch or batch.state ~= "collecting" then return end
    root.pending = nil
    self:_enqueue(root, batch)
    self:_pump(root)
  end, self.batch_window_ms)
end

function Scheduler:_request_active(request)
  return type(request.active) ~= "function" or request.active() == true
end

function Scheduler:_finish_now(request, built, err)
  if request.finished then return false end
  request.finished = true
  if type(request.finish) ~= "function" then return true end
  return pcall(request.finish, built, err)
end

function Scheduler:_finish_later(request, built, err)
  if request.finished then return end
  request.finished = true
  local finish = request.finish
  if type(finish) ~= "function" then return end
  self.schedule(function() pcall(finish, built, err) end)
end

function Scheduler:_prune_requests(batch)
  local requests = {}
  for _, request in ipairs(batch.requests) do
    if not request.finished then
      if request.cancelled or not self:_request_active(request) then
        self:_finish_later(request, false, "build cancelled")
      else
        table.insert(requests, request)
      end
    end
  end
  batch.requests = requests
  return requests
end

function Scheduler:_prune_waiters(root)
  local now = self.now()
  local waiters = {}
  for _, waiter in ipairs(root.waiters) do
    local service = waiter.service
    local settled = type(service) ~= "table"
      or service.disposed
      or service.generation ~= waiter.generation
      or (type(service.metadata) == "table" and service.metadata.ready == true)
      or terminal_statuses[service.status] == true
    if not settled and now - waiter.launched_at < self.startup_timeout_ms then
      table.insert(waiters, waiter)
    end
  end
  root.waiters = waiters
end

function Scheduler:_schedule_poll(root)
  if root.polling then return end
  root.polling = true
  self.defer(function()
    root.polling = false
    if self.roots[root.key] ~= root then return end
    self:_pump(root)
  end, self.startup_poll_ms)
end

function Scheduler:_kill(batch, signal)
  if batch.killed or not batch.process then return end
  batch.killed = true
  if type(batch.process.kill) == "function" then pcall(batch.process.kill, batch.process, signal or 15) end
end

function Scheduler:_cancel_request(batch, request, signal)
  if request.finished or request.cancelled then return end
  request.cancelled = true
  batch.interested = math.max(0, batch.interested - 1)
  self:_finish_later(request, false, "build cancelled")
  if batch.interested == 0 then self:_kill(batch, signal or 15) end
end

function Scheduler:_track_requests(batch)
  local process = batch.process
  for _, request in ipairs(batch.requests) do
    if not request.finished then
      if request.cancelled or not self:_request_active(request) then
        self:_cancel_request(batch, request, 15)
      else
        local proxy = {
          group_id = process.group_id or process.pid,
          pid = process.pid,
          _scheduler = self,
          _batch = batch,
          _request = request,
        }
        function proxy:kill(signal)
          self._scheduler:_cancel_request(self._batch, self._request, signal)
          return true
        end
        local tracked = type(request.track) ~= "function" or pcall(request.track, proxy)
        if tracked then
          request.proxy = proxy
        else
          self:_cancel_request(batch, request, 15)
        end
      end
    end
  end
  if batch.interested == 0 then self:_kill(batch, 15) end
end

function Scheduler:_finish_build(root, batch, built, err)
  if batch.done then return end
  batch.done = true
  batch.state = "finished"
  batch.process = nil

  for _, request in ipairs(batch.requests) do
    if not request.finished then
      if built and (request.cancelled or not self:_request_active(request)) then
        self:_finish_later(request, false, "build cancelled")
      elseif built then
        local service = request.service
        local generation = type(service) == "table" and service.generation or nil
        if self:_finish_now(request, true, nil) and type(service) == "table" then
          table.insert(root.waiters, {
            service = service,
            generation = generation,
            launched_at = self.now(),
          })
        end
      else
        self:_finish_now(request, false, err)
      end
    end
  end
  if root.current == batch then root.current = nil end
  self:_pump(root)
end

function Scheduler:_start_build(root, batch)
  batch.interested = #batch.requests
  batch.returned = false
  batch.result = nil
  local function complete(built, err)
    if batch.result then return end
    batch.result = { built == true, built and nil or (err or "build failed") }
    if batch.returned then self:_finish_build(root, batch, batch.result[1], batch.result[2]) end
  end

  local ok, process = pcall(self.compile, batch.requests, complete)
  batch.returned = true
  if not ok then
    self:_finish_build(root, batch, false, tostring(process))
  elseif batch.result then
    self:_finish_build(root, batch, batch.result[1], batch.result[2])
  elseif process then
    batch.process = process
    self:_track_requests(batch)
  else
    self:_finish_build(root, batch, false, "could not start the Maven build")
  end
end

function Scheduler:_pump(root)
  if self.roots[root.key] ~= root or root.current then return end
  while true do
    local batch = root.queue[1]
    if not batch then return end
    if #self:_prune_requests(batch) == 0 then
      table.remove(root.queue, 1)
      batch.state = "finished"
    else
      self:_prune_waiters(root)
      if #root.waiters > 0 then
        self:_schedule_poll(root)
        return
      end
      table.remove(root.queue, 1)
      root.current = batch
      batch.state = "building"
      self:_start_build(root, batch)
      return
    end
  end
end

function Scheduler:reset()
  for _, root in pairs(self.roots) do
    if root.pending then root.pending.state = "finished" end
    if root.current then root.current.done = true end
    root.pending = nil
    root.queue = {}
    root.current = nil
    root.waiters = {}
    root.polling = false
  end
  self.roots = {}
end

return M
