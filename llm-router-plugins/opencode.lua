--- @plugin OpenCode
--- @author TheSlopMachine
--- @version 0.1.0
--- @plugin_api 1.9
--- @description The free OpenCode models through the official OpenCode in a container. No key required.
--- @license MIT
--- @allow_host opencode.ai
--- @allow_host models.dev
--- @require_api docker
--- @docker.image ghcr.io/theslopmachine/asterisk-opencode:v0.3.0
--- @docker.memory_limit_mb 3072
--- @docker.cpu_limit 2
--- @docker.pids_limit 1024
--- @docker.container_limit 1

-- The asterisk bridge (github.com/TheSlopMachine/llm-router-asterisk-bridge)
-- runs the official OpenCode for its free models. The bridge keeps one live
-- OpenCode per conversation, so a continued conversation sends only its new
-- messages. Client tools reach OpenCode through a relay MCP server; every
-- built-in tool of OpenCode is denied. The free models need no sign-in, so
-- the provider has no credentials. Their usage limit counts for every model
-- at once: when it hits, the provider waits until it resets.

local IMAGE = "ghcr.io/theslopmachine/asterisk-opencode:v0.3.0"
local BRIDGE_ENVIRONMENT = {}
local STREAM_TIMEOUT_MS = 900000
local COOLDOWN_SCOPE = "rate_limit"
local COOLDOWN_KEY = "free"
local DEFAULT_WAIT_SECONDS = 60
-- The bridge account of the free models.
local ACCOUNT = "free"

-- ── Shared helpers ──

local function is_empty_table(value)
  return type(value) == "table" and next(value) == nil
end

local function decode(body)
  local ok, decoded = pcall(json.decode, body or "")
  if ok and type(decoded) == "table" then return decoded end
  return nil
end

-- JSON Schema keywords that hold arrays. An empty Lua table encodes as an
-- object, so these turn back into arrays before a schema leaves the plugin.
local SCHEMA_ARRAYS = { required = true, enum = true, anyOf = true, oneOf = true, allOf = true, prefixItems = true, examples = true, type = true }

local function normalize_schema(schema)
  if type(schema) ~= "table" then return schema end
  local result = {}
  for key, value in pairs(schema) do
    if SCHEMA_ARRAYS[key] and is_empty_table(value) then
      result[key] = json.array({})
    elseif type(value) == "table" then
      result[key] = normalize_schema(value)
    else
      result[key] = value
    end
  end
  return result
end

local function object_schema(parameters)
  local schema = normalize_schema(parameters or {})
  if schema.type == nil then schema.type = "object" end
  if schema.type == "object" and schema.properties == nil then schema.properties = {} end
  return schema
end

local function tool_spec(tool)
  local spec = tool["function"] or tool
  return {
    name = spec.name,
    description = spec.description,
    parameters = object_schema(spec.parameters or spec.input_schema),
  }
end

-- The free limit binds to the provider: it counts for every model.
local function cool_down(seconds)
  seconds = math.max(math.floor(seconds or DEFAULT_WAIT_SECONDS), 1)
  local stored, problem = pcall(llm_router.storage.set, COOLDOWN_SCOPE, COOLDOWN_KEY, { ["until"] = os.time() + seconds }, { ttl = seconds })
  if not stored then
    llm_router.log("error", "cooldown not stored", { error = tostring(problem) })
    return
  end
  llm_router.log("warn", "free limit reached", { code = "rate_limit", wait = seconds })
end

-- Seconds left on the free limit, or nil when free.
local function cooldown_remaining()
  local read, value = pcall(llm_router.storage.get, COOLDOWN_SCOPE, COOLDOWN_KEY)
  if not read or type(value) ~= "table" then return nil end
  local remaining = (tonumber(value["until"]) or 0) - os.time()
  if remaining > 0 then return remaining end
  return nil
end

-- ── Asterisk bridge container ──
-- The container part of the bridge section of claude.lua and codex.lua.

local docker = llm_router.docker
local BRIDGE_KEY = "bridge"
local BRIDGE_PORT = 8080
local BRIDGE_SCOPE = "container"

local function bridge_token()
  local stored = llm_router.storage.get(BRIDGE_SCOPE, "token")
  if type(stored) ~= "string" or #stored < 32 then
    stored = llm_router.random_hex(32)
    llm_router.storage.set(BRIDGE_SCOPE, "token", stored)
  end
  return stored
end

local function container_spec()
  local environment = { ASTERISK_TOKEN = bridge_token() }
  for name, value in pairs(BRIDGE_ENVIRONMENT) do environment[name] = value end
  return {
    image = IMAGE,
    ports = { BRIDGE_PORT },
    environment = environment,
    volumes = { ["bridge-data"] = "/data" },
    restart = "on_failure",
  }
end

local function stopped(fault)
  return fault ~= nil and fault.docker and (fault.reason == "not_running" or fault.reason == "not_found")
end

-- Creates, starts and waits for the container. Every step is idempotent.
local function ensure_running(timeout_ms)
  local status, fault = docker.ensure(BRIDGE_KEY, container_spec())
  if fault ~= nil then return fault end
  if status.state == "preparing" then
    return {
      message = "the bridge image is downloading, try again in a minute",
      code = "server_error", status = 503, docker = true, reason = "preparing",
    }
  end
  if status.state ~= "running" then
    local _, start_fault = docker.start(BRIDGE_KEY)
    if start_fault ~= nil then return start_fault end
  end
  local _, wait_fault = docker.wait(BRIDGE_KEY, { port = BRIDGE_PORT, timeout_ms = timeout_ms or 60000 })
  return wait_fault
end

local function bridge_headers()
  return { authorization = "Bearer " .. bridge_token(), ["content-type"] = "application/json" }
end

-- Runs one call against the container and starts a stopped container once.
local function with_container(run)
  local result, fault = run()
  if not stopped(fault) then return result, fault end
  local start_fault = ensure_running()
  if start_fault ~= nil then return nil, start_fault end
  return run()
end

local function bridge_call(method, path, body, timeout_ms)
  local response, fault = with_container(function()
    local client = docker.open_http(BRIDGE_KEY, BRIDGE_PORT, { timeout_ms = timeout_ms or 60000 })
    return client:request({ method = method, url = path, headers = bridge_headers(), body = body })
  end)
  if fault ~= nil then return nil, nil, fault end
  return decode(response.body) or {}, response.status, nil
end

-- The bridge answers {"error": {code, message, account, reset_at}}.
local function bridge_failure(decoded, status)
  if type(decoded) == "table" and type(decoded.error) == "table" then return decoded.error end
  return { code = "upstream_error", message = "the bridge answered status " .. tostring(status) }
end

-- ── Requests ──

local function router_error(failure)
  local code = failure.code
  local message = "opencode: " .. tostring(failure.message or code)
  if code == "rate_limit" then
    local wait = DEFAULT_WAIT_SECONDS
    if type(failure.reset_at) == "number" and failure.reset_at > os.time() then wait = failure.reset_at - os.time() end
    cool_down(wait)
    return { message = message, code = "rate_limit", status = 429, headers = { ["Retry-After"] = tostring(wait) } }
  end
  if code == "invalid_request" then return { message = message, code = "invalid_request_error", status = 400 } end
  if code == "busy" or code == "overloaded" then return { message = message, code = "overloaded", status = 503 } end
  if code == "not_ready" then return { message = message, code = "server_error", status = 503 } end
  return { message = message, code = "upstream_error", status = 502 }
end

-- The free limit answer while it lasts, or nil.
local function limited()
  local remaining = cooldown_remaining()
  if remaining == nil then return nil end
  return {
    message = "the free OpenCode limit is reached",
    code = "rate_limit",
    status = 429,
    headers = { ["Retry-After"] = tostring(remaining) },
  }
end

local function bridge_body(request, stream)
  local messages = {}
  for _, message in ipairs(request.messages or {}) do
    local copy = {}
    for key, value in pairs(message) do copy[key] = value end
    if is_empty_table(copy.content) then copy.content = "" end
    if is_empty_table(copy.tool_calls) then copy.tool_calls = nil end
    table.insert(messages, copy)
  end
  local tools = nil
  if type(request.tools) == "table" and #request.tools > 0 then
    tools = {}
    for _, tool in ipairs(request.tools) do
      table.insert(tools, { type = "function", ["function"] = tool_spec(tool) })
    end
  end
  return json.encode({
    model = request.model_name,
    messages = messages,
    tools = tools,
    tool_choice = request.tool_choice,
    response_format = request.response_format,
    reasoning_effort = request.reasoning_effort,
    stream = stream or nil,
    accounts = json.array({ ACCOUNT }),
  })
end

local function complete(request)
  local waiting = limited()
  if waiting ~= nil then return nil, waiting end
  local decoded, status, fault = bridge_call("POST", "/v1/chat/completions", bridge_body(request, false), STREAM_TIMEOUT_MS)
  if fault ~= nil then return nil, fault end
  decoded.account_failures = nil
  if status == 200 then return decoded, nil end
  return nil, router_error(bridge_failure(decoded, status))
end

local function complete_stream(request, emit)
  local waiting = limited()
  if waiting ~= nil then return waiting end
  local failure = nil
  local body = bridge_body(request, true)
  local _, fault = with_container(function()
    local client = docker.open_http(BRIDGE_KEY, BRIDGE_PORT, { timeout_ms = STREAM_TIMEOUT_MS })
    return client:stream({
      method = "POST", url = "/v1/chat/completions", headers = bridge_headers(), body = body,
      on_response = function(head)
        if head.status ~= 200 then
          failure = bridge_failure(decode(head.body), head.status)
          return router_error(failure)
        end
      end,
      on_line = function(line)
        local data = string.match(line, "^data: (.*)$")
        if data == nil or data == "[DONE]" then return end
        local chunk = decode(data)
        if chunk == nil then return end
        if type(chunk.error) == "table" then
          failure = chunk.error
          return
        end
        if (chunk.choices ~= nil and #chunk.choices > 0) or chunk.usage ~= nil then emit(chunk) end
      end,
    })
  end)
  if failure ~= nil then return router_error(failure) end
  return fault
end

-- ── Registration ──

llm_router.register("opencode", {
  icon = "https://opencode.ai/favicon.ico",

  jobs = {
    -- Brings the bridge back after a router restart.
    bridge = {
      interval_seconds = 300,
      run_on_startup = true,
      timeout_ms = 120000,
      run = function()
        local fault = ensure_running(90000)
        if fault ~= nil and fault.reason ~= "preparing" then return fault end
        return true
      end,
    },
  },

  check_model = function(_, model_ref)
    if model_ref.endpoint ~= "chat" and model_ref.endpoint ~= "vision" then
      return { status = "unknown", message = "endpoint not supported: " .. tostring(model_ref.endpoint) }
    end
    local _, failure = complete({
      model = model_ref.model, model_name = model_ref.model_name,
      messages = { { role = "user", content = "Reply with one word: ok" } },
    })
    if failure == nil then return { status = "healthy", response = "ok" } end
    if failure.code == "rate_limit" then return { status = "quota_exceeded", message = "free limit reached" } end
    if failure.code == "invalid_request_error" then return { status = "unhealthy", message = failure.message } end
    return { status = "unknown", message = failure.message }
  end,

  get_model_infos = function()
    local decoded, status, fault = bridge_call("GET", "/models?accounts=" .. ACCOUNT, nil, 180000)
    if fault ~= nil then return nil, fault end
    if status ~= 200 then return nil, router_error(bridge_failure(decoded, status)) end
    return json.array(decoded.models or {}), nil
  end,

  complete = function(_, request)
    return complete(request)
  end,

  complete_stream = function(_, request, emit)
    return nil, complete_stream(request, emit)
  end,
})
