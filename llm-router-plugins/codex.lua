--- @plugin Codex
--- @author TheSlopMachine
--- @version 1.1.0
--- @plugin_api 2.4.0
--- @description OpenAI models with your own ChatGPT plan. The official Codex runs in a container.
--- @license MIT
--- @allow_host chatgpt.com
--- @allow_host auth.openai.com
--- @allow_host api.openai.com
--- @allow_host openai.com
--- @require_api docker
--- @docker.image ghcr.io/theslopmachine/asterisk-codex:v0.3.0
--- @docker.memory_limit_mb 3072
--- @docker.cpu_limit 2
--- @docker.pids_limit 1024
--- @docker.container_limit 1

-- The asterisk bridge (github.com/TheSlopMachine/llm-router-asterisk-bridge)
-- runs the official Codex app server signed in with a ChatGPT account. The
-- bridge keeps one live Codex per conversation, so a continued conversation
-- sends only its new messages. Client tools reach Codex through a relay MCP
-- server; the built-in tools of Codex are off. The bridge moves to the next
-- allowed account when one hits a limit.
-- Credential data: { account, email }. The sign-in stays inside the
-- container: the router holds only the account slot name.

local IMAGE = "ghcr.io/theslopmachine/asterisk-codex:v0.3.0"
local BRIDGE_ENVIRONMENT = {}
local FLOW_SCOPE = "sign_in"
local STREAM_TIMEOUT_MS = 900000
local COOLDOWN_SCOPE = "rate_limit"
local DEFAULT_PARK_SECONDS = 60
local DEAD_PARK_SECONDS = 3600
local MAX_PARK_SECONDS = 90 * 24 * 3600

-- ── Shared helpers ──

local function trim(value)
  if type(value) ~= "string" then return "" end
  return (string.gsub(value, "^%s*(.-)%s*$", "%1"))
end

local function is_empty_table(value)
  return type(value) == "table" and next(value) == nil
end

local function decode(body)
  local ok, decoded = pcall(json.decode, body or "")
  if ok and type(decoded) == "table" then return decoded end
  return nil
end

local function park(credential_entry, seconds, reason, severity)
  seconds = math.min(math.max(math.floor(seconds or DEFAULT_PARK_SECONDS), 1), MAX_PARK_SECONDS)
  pcall(llm_router.credentials.park, credential_entry.id, seconds, reason)
  llm_router.log(severity or "info", "credential parked", { cred_id = credential_entry.id, wait = seconds, reason = reason })
end

-- A rate limit binds to the credential and the model. It never parks the
-- credential: a parked credential vanishes for every model. The cooldown
-- lives in plugin storage with a TTL, and only requests for the same model
-- skip the credential.
local function cooldown_key(credential_entry, model_name)
  return tostring(credential_entry.id) .. ":" .. tostring(model_name)
end

local function cool_down(credential_entry, model_name, seconds)
  seconds = math.min(math.max(math.floor(seconds or DEFAULT_PARK_SECONDS), 1), MAX_PARK_SECONDS)
  local stored, problem = pcall(llm_router.storage.set, COOLDOWN_SCOPE, cooldown_key(credential_entry, model_name),
    { ["until"] = os.time() + seconds }, { ttl = seconds })
  if not stored then
    llm_router.log("warn", "cooldown not stored", { cred_id = credential_entry.id, model = model_name, error = tostring(problem) })
    return
  end
  llm_router.log("info", "credential cooling down", { cred_id = credential_entry.id, model = model_name, wait = seconds })
end

-- Seconds left on the cooldown of this credential and model, or nil when free.
local function cooldown_remaining(credential_entry, model_name)
  local read, value = pcall(llm_router.storage.get, COOLDOWN_SCOPE, cooldown_key(credential_entry, model_name))
  if not read or type(value) ~= "table" then return nil end
  local remaining = (tonumber(value["until"]) or 0) - os.time()
  if remaining > 0 then return remaining end
  return nil
end

-- The credentials free for the model, and the shortest wait among the
-- cooling ones (nil when none cools).
local function available_for(model_name, credentials)
  local free, shortest = {}, nil
  for _, credential_entry in ipairs(credentials) do
    local remaining = cooldown_remaining(credential_entry, model_name)
    if remaining == nil then
      table.insert(free, credential_entry)
    elseif shortest == nil or remaining < shortest then
      shortest = remaining
    end
  end
  return free, shortest
end

-- A dead credential is disabled when the provider allows it, parked
-- otherwise.
local function retire(ctx, credential_entry, reason)
  local config = ctx.provider_config
  if type(config) == "table" and config.disable_failed_credentials == true
    and pcall(llm_router.credentials.disable, credential_entry.id, reason) then
    llm_router.log("warn", "credential disabled", { cred_id = credential_entry.id, reason = reason })
    return
  end
  park(credential_entry, DEAD_PARK_SECONDS, reason, "warn")
end

-- The signed-in accounts of the provider.
local function accounts()
  local result = {}
  for _, credential_entry in ipairs(llm_router.credentials.list()) do
    local data = credential_entry.data or {}
    if type(data.account) == "string" and data.account ~= "" then table.insert(result, credential_entry) end
  end
  return result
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

-- ── Asterisk bridge ──
-- This section is the same in claude.lua and codex.lua. Change both
-- together. It needs IMAGE, BRIDGE_ENVIRONMENT, STREAM_TIMEOUT_MS,
-- DEFAULT_PARK_SECONDS, DEAD_PARK_SECONDS, decode, tool_spec,
-- is_empty_table, park, cool_down and retire.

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

local function router_error(failure)
  local code = failure.code
  local message = "subscription: " .. tostring(failure.message or code)
  if code == "rate_limit" then
    local result = { message = message, code = "rate_limit", status = 429 }
    if type(failure.reset_at) == "number" and failure.reset_at > os.time() then
      result.headers = { ["Retry-After"] = tostring(failure.reset_at - os.time()) }
    end
    return result
  end
  if code == "not_signed_in" then return { message = message, code = "auth_error", status = 401 } end
  if code == "billing" then return { message = message, code = "payment_required", status = 402 } end
  if code == "invalid_request" then return { message = message, code = "invalid_request_error", status = 400 } end
  if code == "busy" or code == "overloaded" then return { message = message, code = "overloaded", status = 503 } end
  if code == "not_ready" then return { message = message, code = "server_error", status = 503 } end
  return { message = message, code = "upstream_error", status = 502 }
end

-- Codes after which another credential group may still answer.
local FALL_THROUGH = {
  busy = true, not_ready = true, overloaded = true, upstream_error = true,
  rate_limit = true, billing = true, not_signed_in = true,
}

-- Applies the account failures the bridge reports to their credentials.
-- The bridge already moved on to the next allowed account.
local function apply_failures(ctx, request, failures, credentials)
  if type(failures) ~= "table" then return end
  for _, failure in ipairs(failures) do
    for _, credential_entry in ipairs(credentials) do
      if type(failure.account) == "string" and credential_entry.data.account == failure.account then
        local wait = DEFAULT_PARK_SECONDS
        if type(failure.reset_at) == "number" and failure.reset_at > os.time() then wait = failure.reset_at - os.time() end
        if failure.code == "rate_limit" then
          cool_down(credential_entry, request.model_name, wait)
        elseif failure.code == "billing" then
          park(credential_entry, math.max(wait, DEAD_PARK_SECONDS), "billing")
        elseif failure.code == "not_signed_in" then
          retire(ctx, credential_entry, "sign in again")
        end
      end
    end
  end
end

local function bridge_body(request, stream, credentials)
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
  local slots = {}
  for _, credential_entry in ipairs(credentials) do table.insert(slots, credential_entry.data.account) end
  return json.encode({
    model = request.model_name,
    messages = messages,
    tools = tools,
    tool_choice = request.tool_choice,
    response_format = request.response_format,
    reasoning_effort = request.reasoning_effort,
    stream = stream or nil,
    accounts = json.array(slots),
  })
end

-- Pins the first Codex credential that did not fail in this bridge call.
local function stick_bridge_winner(failures, credentials)
  local failed = {}
  if type(failures) == "table" then
    for _, failure in ipairs(failures) do
      if type(failure.account) == "string" then failed[failure.account] = true end
    end
  end
  for _, credential_entry in ipairs(credentials) do
    local slot = credential_entry.data and credential_entry.data.account
    if type(slot) == "string" and not failed[slot] then
      llm_router.credentials.stick(credential_entry.id)
      return
    end
  end
end

-- One chat completion through the bridge. Returns the response, or the
-- failure and whether another credential group may answer.
local function bridge_complete(ctx, request, credentials)
  local decoded, status, fault = bridge_call("POST", "/v1/chat/completions", bridge_body(request, false, credentials), STREAM_TIMEOUT_MS)
  if fault ~= nil then return nil, fault, true end
  apply_failures(ctx, request, decoded.account_failures, credentials)
  local failures = decoded.account_failures
  decoded.account_failures = nil
  if status == 200 then
    stick_bridge_winner(failures, credentials)
    return decoded, nil, false
  end
  local failure = bridge_failure(decoded, status)
  return nil, router_error(failure), FALL_THROUGH[failure.code or ""] == true
end

-- One streamed chat completion through the bridge. Returns the failure and
-- whether another credential group may answer.
local function bridge_stream(ctx, request, credentials, emit)
  local rejected, stream_failure, failures = nil, nil, nil
  local started = false
  local body = bridge_body(request, true, credentials)
  local _, fault = with_container(function()
    local client = docker.open_http(BRIDGE_KEY, BRIDGE_PORT, { timeout_ms = STREAM_TIMEOUT_MS })
    return client:stream({
      method = "POST", url = "/v1/chat/completions", headers = bridge_headers(), body = body,
      on_response = function(head)
        if head.status ~= 200 then
          local decoded = decode(head.body)
          failures = type(decoded) == "table" and decoded.account_failures or nil
          rejected = bridge_failure(decoded, head.status)
          return router_error(rejected)
        end
      end,
      on_line = function(line)
        local data = string.match(line, "^data: (.*)$")
        if data == nil or data == "[DONE]" then return end
        local chunk = decode(data)
        if chunk == nil then return end
        if chunk.account_failures ~= nil then failures = chunk.account_failures end
        if type(chunk.error) == "table" then
          stream_failure = chunk.error
          return
        end
        if (chunk.choices ~= nil and #chunk.choices > 0) or chunk.usage ~= nil then
          started = true
          emit(chunk)
        end
      end,
    })
  end)
  apply_failures(ctx, request, failures, credentials)
  local failure = stream_failure or rejected
  if failure ~= nil then
    return router_error(failure), not started and FALL_THROUGH[failure.code or ""] == true
  end
  if fault ~= nil then return fault, not started end
  stick_bridge_winner(failures, credentials)
  return nil, false
end

-- Lists the models the harness offers the accounts: the union over every
-- account, since plans differ. Fails only when no account answers.
local function bridge_models(credentials)
  local slots = {}
  for _, credential_entry in ipairs(credentials) do table.insert(slots, credential_entry.data.account) end
  local decoded, status, fault = bridge_call("GET", "/models?accounts=" .. table.concat(slots, ","), nil, 120000)
  if fault ~= nil then return nil, fault end
  for _, failure in ipairs(decoded.account_failures or {}) do
    llm_router.log("warn", "account model list fails", { account = failure.account, code = failure.code, error = failure.message })
  end
  if status ~= 200 then return nil, router_error(bridge_failure(decoded, status)) end
  return decoded.models or {}, nil
end

-- Health of one subscription account.
local function bridge_health(credential_entry)
  local decoded, status, fault = bridge_call("GET", "/accounts/" .. credential_entry.data.account, nil, 60000)
  if fault ~= nil then return { status = "unknown", message = fault.message } end
  if status ~= 200 then return { status = "unknown", message = bridge_failure(decoded, status).message } end
  if type(decoded.status) == "table" and decoded.status.signed_in == true then return { status = "healthy" } end
  return { status = "unhealthy", message = "the account is not signed in: sign in again" }
end

-- ── Request entry ──

-- Runs the request on the accounts free for its model.
local function serve(request, run)
  local free, wait = available_for(request.model_name, accounts())
  if #free > 0 then return run(free) end
  if wait ~= nil then
    return nil, {
      message = "every Codex account is rate limited for this model",
      code = "rate_limit",
      status = 429,
      headers = { ["Retry-After"] = tostring(wait) },
    }
  end
  return nil, { message = "no Codex account is signed in", code = "auth_error", status = 401 }
end

-- ── Sign-in wizard ──

-- A device sign-in: the person opens the page, signs in and enters the code
-- the wizard shows. Codex completes the sign-in on its own.

local function error_nodes(error_key, detail)
  local nodes = {}
  if error_key ~= nil then
    table.insert(nodes, { type = "banner", variant = "error", text = error_key })
    if detail ~= nil and detail ~= "" then table.insert(nodes, { type = "code", text = detail }) end
  end
  return nodes
end

-- Shown when no sign-in could start.
local function retry_page(error_key, detail)
  local nodes = error_nodes(error_key, detail)
  table.insert(nodes, {
    type = "section",
    title = "codex.sign_in.title",
    subtitle = "codex.sign_in.subtitle",
    content = {
      { type = "button", text = "codex.action.try_again", form_action = "restart", variant = "primary" },
    },
  })
  return { render = nodes }
end

local function device_page(prompt, notice_key)
  local nodes = {}
  if notice_key ~= nil then table.insert(nodes, { type = "banner", variant = "info", text = notice_key }) end
  table.insert(nodes, {
    type = "section",
    title = "codex.sign_in.title",
    subtitle = "codex.sign_in.subtitle",
    content = {
      { type = "banner", variant = "info", text = "codex.sign_in.own_use" },
      { type = "text", text = "codex.sign_in.step_open" },
      { type = "link", text = "codex.sign_in.open", url = prompt.url },
      { type = "text", text = "codex.sign_in.step_code" },
      { type = "code", text = prompt.user_code },
      { type = "text", text = "codex.sign_in.step_check" },
      { type = "button", text = "codex.action.start_over", form_action = "restart", variant = "secondary" },
      { type = "button", text = "codex.action.check", form_action = "check", variant = "primary" },
    },
  })
  return { render = nodes }
end

local function flow_slot(ctx)
  return llm_router.storage.get(FLOW_SCOPE, ctx.flow_id or "")
end

-- Drops an unfinished sign-in and its empty account.
local function abandon_flow(ctx)
  local slot = flow_slot(ctx)
  if type(slot) ~= "string" then return end
  llm_router.storage.delete(FLOW_SCOPE, ctx.flow_id)
  llm_router.storage.delete(FLOW_SCOPE, ctx.flow_id .. ":prompt")
  bridge_call("DELETE", "/accounts/" .. slot, nil, 30000)
end

local function start_sign_in(ctx)
  abandon_flow(ctx)
  local fault = ensure_running(90000)
  if fault ~= nil then
    if fault.reason == "preparing" then return retry_page("codex.error.preparing") end
    return retry_page("codex.error.container", fault.message)
  end
  local slot = llm_router.random_hex(8)
  local decoded, status, call_fault = bridge_call("POST", "/accounts/" .. slot .. "/login", nil, 90000)
  if call_fault ~= nil then return retry_page("codex.error.container", call_fault.message) end
  if status ~= 200 then
    local failure = bridge_failure(decoded, status)
    if failure.code == "not_ready" then return retry_page("codex.error.preparing", failure.message) end
    return retry_page("codex.error.sign_in_failed", failure.message)
  end
  local prompt = decoded.prompt
  if type(prompt) ~= "table" or type(prompt.url) ~= "string" or type(prompt.user_code) ~= "string" then
    return retry_page("codex.error.sign_in_failed", "the bridge returned no device code")
  end
  llm_router.storage.set(FLOW_SCOPE, ctx.flow_id, slot, { ttl = 1800 })
  llm_router.storage.set(FLOW_SCOPE, ctx.flow_id .. ":prompt", { url = prompt.url, user_code = prompt.user_code }, { ttl = 1800 })
  return device_page(prompt)
end

local function check_sign_in(ctx)
  local slot = flow_slot(ctx)
  local prompt = llm_router.storage.get(FLOW_SCOPE, (ctx.flow_id or "") .. ":prompt")
  if type(slot) ~= "string" or type(prompt) ~= "table" then return retry_page("codex.error.expired") end
  local decoded, status, fault = bridge_call("GET", "/accounts/" .. slot .. "/login", nil, 60000)
  if fault ~= nil then return device_page(prompt, "codex.error.container") end
  if status ~= 200 then return retry_page("codex.error.sign_in_failed", bridge_failure(decoded, status).message) end
  if decoded.state == "waiting" then return device_page(prompt, "codex.sign_in.waiting") end
  if decoded.state ~= "succeeded" then
    abandon_flow(ctx)
    if decoded.state == "none" then return retry_page("codex.error.expired") end
    return retry_page("codex.error.sign_in_failed", decoded.message)
  end
  llm_router.storage.delete(FLOW_SCOPE, ctx.flow_id)
  llm_router.storage.delete(FLOW_SCOPE, ctx.flow_id .. ":prompt")
  local account = bridge_call("GET", "/accounts/" .. slot, nil, 60000)
  local email = ""
  if type(account) == "table" and type(account.status) == "table" and type(account.status.email) == "string" then
    email = account.status.email
  end
  llm_router.log("info", "account signed in", { operation = "auth_step" })
  return { credentials = { account = slot, email = email } }
end

-- ── Registration ──

llm_router.register("codex", {
  icon = "https://openai.com/favicon.ico",

  locales = {
    en = {
      ["codex.sign_in.title"] = "Sign In with ChatGPT",
      ["codex.sign_in.subtitle"] = "Codex signs in with your account. The sign-in stays in its container.",
      ["codex.sign_in.own_use"] = "Use only your own plan, for yourself. Do not give other people access to this provider.",
      ["codex.sign_in.step_open"] = "1. Open the sign-in page and sign in.",
      ["codex.sign_in.open"] = "Open the sign-in page",
      ["codex.sign_in.step_code"] = "2. Enter this code on the page:",
      ["codex.sign_in.step_check"] = "3. Come back and press Check.",
      ["codex.sign_in.waiting"] = "The sign-in is not complete yet.",
      ["codex.action.check"] = "Check",
      ["codex.action.start_over"] = "Start Over",
      ["codex.action.try_again"] = "Try Again",
      ["codex.error.preparing"] = "The bridge is still starting. Try again in a minute.",
      ["codex.error.container"] = "The bridge container is not available.",
      ["codex.error.sign_in_failed"] = "The sign-in failed.",
      ["codex.error.expired"] = "The sign-in expired. Start again.",
    },
    ru = {
      ["codex.sign_in.title"] = "Вход через ChatGPT",
      ["codex.sign_in.subtitle"] = "Codex входит в ваш аккаунт. Вход остается в его контейнере.",
      ["codex.sign_in.own_use"] = "Используйте только свой план и только для себя. Не давайте другим людям доступ к этому провайдеру.",
      ["codex.sign_in.step_open"] = "1. Откройте страницу входа и войдите.",
      ["codex.sign_in.open"] = "Открыть страницу входа",
      ["codex.sign_in.step_code"] = "2. Введите на странице этот код:",
      ["codex.sign_in.step_check"] = "3. Вернитесь и нажмите Проверить.",
      ["codex.sign_in.waiting"] = "Вход еще не завершен.",
      ["codex.action.check"] = "Проверить",
      ["codex.action.start_over"] = "Начать заново",
      ["codex.action.try_again"] = "Повторить",
      ["codex.error.preparing"] = "Мост еще запускается. Попробуйте через минуту.",
      ["codex.error.container"] = "Контейнер моста недоступен.",
      ["codex.error.sign_in_failed"] = "Вход не удался.",
      ["codex.error.expired"] = "Время входа истекло. Начните заново.",
    },
  },

  validate_credentials = function(data)
    if type(data.account) ~= "string" or not string.match(data.account, "^[a-z0-9][a-z0-9%-]*$") then
      return false, { message = "account must be a bridge account slot", code = "invalid_request_error" }
    end
    return true
  end,

  jobs = {
    -- Brings the bridge back after a router restart while accounts exist.
    bridge = {
      interval_seconds = 300,
      run_on_startup = true,
      timeout_ms = 120000,
      run = function()
        if #accounts() == 0 then return true end
        local fault = ensure_running(90000)
        if fault ~= nil and fault.reason ~= "preparing" then return fault end
        return true
      end,
    },
  },

  auth_initiate = function(ctx) return start_sign_in(ctx) end,

  auth_step = function(ctx, input)
    local action = input.action or ""
    if action == "check" then return check_sign_in(ctx) end
    if action == "cancel" then
      abandon_flow(ctx)
      return retry_page()
    end
    return start_sign_in(ctx)
  end,

  check_health = function(_, credential)
    return bridge_health(credential)
  end,

  -- One probe generation per account: healthy wins, quota outranks unknown.
  check_model = function(ctx, model_ref)
    if model_ref.endpoint ~= "chat" and model_ref.endpoint ~= "vision" then
      return { status = "unknown", message = "endpoint not supported: " .. tostring(model_ref.endpoint) }
    end
    local request = {
      model = model_ref.model, model_name = model_ref.model_name,
      messages = { { role = "user", content = "Reply with one word: ok" } },
    }
    local seen_quota, last = false, "no account answered"
    for _, credential_entry in ipairs(accounts()) do
      local decoded, status, fault = bridge_call("POST", "/v1/chat/completions", bridge_body(request, false, { credential_entry }), 300000)
      if fault == nil and status == 200 then return { status = "healthy", response = "ok" } end
      local failure = fault or bridge_failure(decoded, status)
      if failure.code == "rate_limit" then seen_quota = true end
      last = tostring(failure.message)
    end
    if seen_quota then return { status = "quota_exceeded", message = "quota exhausted" } end
    return { status = "unknown", message = last }
  end,

  get_model_infos = function()
    local signed_in = accounts()
    if #signed_in == 0 then return json.array({}), nil end
    local listed, fault = bridge_models(signed_in)
    if fault ~= nil then return nil, fault end
    return json.array(listed), nil
  end,

  complete = function(ctx, request)
    return serve(request, function(credentials)
      local result, failure = bridge_complete(ctx, request, credentials)
      return result, failure
    end)
  end,

  complete_stream = function(ctx, request, emit)
    local _, failure = serve(request, function(credentials)
      local stream_failure = bridge_stream(ctx, request, credentials, emit)
      return nil, stream_failure
    end)
    return nil, failure
  end,
})
