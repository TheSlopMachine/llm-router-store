-- Client for asterisk-bridge containers
-- (github.com/TheSlopMachine/llm-router-asterisk-bridge).
--
-- One container runs one agent CLI and holds every account of the provider.
-- A credential is one bridge account: { account = slot, email }. The
-- sign-in stays inside the container; the router keeps only the slot name.
-- Each attempt sends exactly one account, so the router's attempt loop
-- decides failover, cooldowns and sticky conversations, and the bridge keeps
-- the live session of that account.
local library = require("library")
local ui = require("ui")
local errors = require("errors")
local json = require("json")
local crypto = require("crypto")
local encoding = require("encoding")
local time = require("time")
local t = ui.t

library.manifest {
  id = "theslopmachine/bridge-client",
  version = "1.1.0",
  api = "3.0",
  description = "Client for asterisk-bridge containers: container, chat, models, limits and sign-in.",
  license = "MIT",
  homepage = "https://github.com/TheSlopMachine/llm-router-asterisk-bridge",
}

library.locales {
  en = {
    ["bridge-client.sign_in.start"] = "Sign in",
    ["bridge-client.sign_in.step_open"] = "Open the sign-in page and sign in.",
    ["bridge-client.sign_in.open"] = "Open the sign-in page",
    ["bridge-client.sign_in.step_device_code"] = "Open the sign-in page, or scan the code, and enter this code there.",
    ["bridge-client.sign_in.device_code"] = "Code",
    ["bridge-client.sign_in.waiting"] = "Waiting for the sign-in to complete.",
    ["bridge-client.sign_in.step_paste_code"] = "The page shows a code after you sign in.",
    ["bridge-client.sign_in.code"] = "Code from the page",
    ["bridge-client.sign_in.submit"] = "Submit",
    ["bridge-client.sign_in.start_over"] = "Start over",
    ["bridge-client.error.preparing"] = "The bridge image is downloading. Try again in a minute.",
    ["bridge-client.error.container"] = "The bridge container is not available.",
    ["bridge-client.error.sign_in_failed"] = "The sign-in failed.",
    ["bridge-client.error.expired"] = "The sign-in expired. Start again.",
    ["bridge-client.error.missing_code"] = "Paste the code from the sign-in page.",
  },
  ru = {
    ["bridge-client.sign_in.start"] = "Войти",
    ["bridge-client.sign_in.step_open"] = "Откройте страницу входа и войдите.",
    ["bridge-client.sign_in.open"] = "Открыть страницу входа",
    ["bridge-client.sign_in.step_device_code"] = "Откройте страницу входа или отсканируйте QR-код и введите там этот код.",
    ["bridge-client.sign_in.device_code"] = "Код",
    ["bridge-client.sign_in.waiting"] = "Ждем завершения входа.",
    ["bridge-client.sign_in.step_paste_code"] = "После входа страница покажет код.",
    ["bridge-client.sign_in.code"] = "Код со страницы",
    ["bridge-client.sign_in.submit"] = "Отправить",
    ["bridge-client.sign_in.start_over"] = "Начать заново",
    ["bridge-client.error.preparing"] = "Образ моста загружается. Повторите через минуту.",
    ["bridge-client.error.container"] = "Контейнер моста недоступен.",
    ["bridge-client.error.sign_in_failed"] = "Вход не удался.",
    ["bridge-client.error.expired"] = "Время входа истекло. Начните заново.",
    ["bridge-client.error.missing_code"] = "Вставьте код со страницы входа.",
  },
}

local client = {}

client.PORT = 8080
local CONTAINER_KEY = "bridge"
local CHAT_TIMEOUT = "15m"
local DEFAULT_WAIT_SECONDS = 60
local MAX_WAIT_SECONDS = 90 * 24 * 3600
local SLOT_PATTERN = "^[a-z0-9][a-z0-9%-]*$"

-- ---------------------------------------------------------------------------
-- Request body
-- ---------------------------------------------------------------------------

local function is_empty_table(value)
  return type(value) == "table" and next(value) == nil
end

-- JSON Schema keywords that hold arrays. An empty Lua table encodes as an
-- object, so these turn back into arrays before a schema leaves the plugin.
local SCHEMA_ARRAYS = {
  required = true, enum = true, anyOf = true, oneOf = true, allOf = true,
  prefixItems = true, examples = true, type = true,
}

local function normalize_schema(schema)
  if type(schema) ~= "table" then
    return schema
  end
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
  if schema.type == nil then
    schema.type = "object"
  end
  if schema.type == "object" and schema.properties == nil then
    schema.properties = json.object({})
  end
  return schema
end

-- The bridge chat body: OpenAI chat plus the allowed accounts.
function client.body(request, slots, body_options)
  local messages = {}
  for _, message in ipairs(request.messages or {}) do
    local copy = {}
    for key, value in pairs(message) do
      copy[key] = value
    end
    if is_empty_table(copy.content) then
      copy.content = ""
    end
    if is_empty_table(copy.tool_calls) then
      copy.tool_calls = nil
    end
    messages[#messages + 1] = copy
  end
  local tools = nil
  if type(request.tools) == "table" and #request.tools > 0 then
    tools = {}
    for _, tool in ipairs(request.tools) do
      local spec = tool["function"] or tool
      tools[#tools + 1] = {
        type = "function",
        ["function"] = { name = spec.name, description = spec.description, parameters = object_schema(spec.parameters) },
      }
    end
  end
  return {
    model = request.model,
    messages = messages,
    tools = tools,
    tool_choice = request.tool_choice,
    response_format = request.response_format,
    reasoning_effort = request.reasoning_effort,
    stream = request.stream == true or nil,
    accounts = json.array(slots),
    anonymize_tools = body_options and body_options.anonymize_tools == true or nil,
  }
end

-- ---------------------------------------------------------------------------
-- Failures
-- ---------------------------------------------------------------------------

-- The bridge answers {"error": {code, message, account, reset_at, window}}.
local function failure_of(body, status)
  local ok, decoded = pcall(json.decode, body or "")
  if ok and type(decoded) == "table" and type(decoded.error) == "table" then
    return decoded.error
  end
  return { code = "upstream_error", message = "the bridge answered status " .. tostring(status) }
end

-- Seconds until the failure's reset, within the router's bounds, or nil when
-- the bridge names none.
local function reset_in(failure)
  if type(failure.reset_at) ~= "number" or failure.reset_at <= time.now() then return nil end
  return math.min(math.max(math.ceil(failure.reset_at - time.now()), 1), MAX_WAIT_SECONDS)
end

local function wait_of(failure)
  return reset_in(failure) or DEFAULT_WAIT_SECONDS
end

-- The router error of a bridge failure.
function client.error(failure, label)
  local message = label .. ": " .. tostring(failure.message or failure.code)
  local code = failure.code
  if code == "rate_limit" then
    return errors.rate_limit(message, { retry_after = wait_of(failure) })
  end
  if code == "not_signed_in" then
    return errors.authentication(message)
  end
  if code == "billing" then
    return errors.payment(message)
  end
  if code == "invalid_request" then
    return errors.invalid_request(message)
  end
  if code == "not_found" then
    return errors.model_not_found(message)
  end
  if code == "busy" then
    return errors.rate_limit(message, { retry_after = "5s" })
  end
  if code == "not_ready" then
    return errors.unavailable(message, { retry_after = "30s" })
  end
  if code == "overloaded" then
    return errors.overloaded(message)
  end
  return errors.upstream(message)
end

-- ---------------------------------------------------------------------------
-- Bridge
-- ---------------------------------------------------------------------------

-- client.new returns the bridge of one plugin.
--
-- options:
--   label         Name in error messages, such as "codex".
--   image         Manifest docker.images name of the bridge image.
--   environment   Extra container environment.
--   meters        Bridge window name to { meter, reads, group }. reads
--                 lists what the window reports reliably: "used_percent"
--                 and "rejected". group is the meter group of a "group"
--                 meter. Unlisted windows are not observed. A function
--                 (window) returns the entry instead, for a harness whose
--                 window names do not tell which limit they are.
--   billing       Billing kind the credential test sets on an account.
--   account       The one bridge account of a keyless provider.
--   on_rate_limit function(ctx, try, error, wait_seconds) returning a
--                 verdict, for keyless bridges that move their exit instead.
--   anonymize_tools Optional boolean or function(ctx) returning whether to
--                 anonymize client tool names in bridge chat requests.
function client.new(options)
  local bridge = {}
  local label = options.label

  local function token(ctx)
    local store = ctx.storage("container")
    local stored = store:get("token")
    if type(stored) == "string" and #stored >= 32 then
      return stored
    end
    store:update("token", function(current)
      if type(current) == "string" and #current >= 32 then
        return current
      end
      return crypto.random(32, "hex")
    end)
    return store:get("token")
  end

  function bridge.container(ctx)
    local environment = { ASTERISK_TOKEN = token(ctx) }
    for name, value in pairs(options.environment or {}) do
      environment[name] = value
    end
    return ctx.docker:container(CONTAINER_KEY, {
      image = options.image,
      ports = { client.PORT },
      environment = environment,
      volumes = { ["bridge-data"] = "/data" },
      restart = "on_failure",
    })
  end

  -- Starts the container and waits for its port.
  function bridge.up(ctx, timeout)
    bridge.container(ctx):up { port = client.PORT, timeout = timeout or "90s" }
  end

  -- One request to the bridge. A stopped container starts once and the
  -- request repeats.
  function bridge.request(ctx, method, path, request_options)
    request_options = request_options or {}
    request_options.bearer = token(ctx)
    local container = bridge.container(ctx)
    local response, failure = errors.try(function()
      return container:http(client.PORT):request(method, path, request_options)
    end)
    if failure then
      if not (errors.is(failure, "docker") and (failure.reason == "not_running" or failure.reason == "not_found")) then
        error(failure)
      end
      container:up { port = client.PORT, timeout = "90s" }
      response = container:http(client.PORT):request(method, path, request_options)
    end
    return response
  end

  -- A JSON call that must answer 200. Other answers raise the bridge error.
  -- Outside chat, not_found names a missing account, such as one whose
  -- container data was lost: it needs a new sign-in.
  function bridge.call(ctx, method, path, body, timeout)
    local response = bridge.request(ctx, method, path, { json = body, timeout = timeout or "60s" })
    if response.status ~= 200 then
      local failure = failure_of(response.body, response.status)
      if failure.code == "not_found" then
        error(errors.authentication(label .. ": " .. tostring(failure.message) .. ": sign in again"))
      end
      error(client.error(failure, label))
    end
    return response:json()
  end

  local function account_path(slot, suffix)
    return "/accounts/" .. encoding.url.encode(slot) .. (suffix or "")
  end

  -- -------------------------------------------------------------------------
  -- Limits
  -- -------------------------------------------------------------------------

  local function meter_of(window)
    if type(options.meters) == "function" then
      return options.meters(window)
    end
    return (options.meters or {})[window.name]
  end

  -- Records the windows the bridge reports as meter readings.
  function bridge.observe(credential, windows)
    for _, window in ipairs(windows or {}) do
      local meter = meter_of(window)
      if meter ~= nil then
        local resets_at = window.resets_at
        if type(resets_at) ~= "number" or resets_at <= 0 then
          resets_at = nil
        end
        local reads = {}
        for _, field in ipairs(meter.reads or {}) do
          reads[field] = true
        end
        if window.status == "rejected" and reads.rejected then
          credential:observe(meter.meter, { exhausted = true, resets_at = resets_at, group = meter.group })
        elseif reads.used_percent and type(window.used_percent) == "number" then
          credential:observe(meter.meter, { used = window.used_percent, limit = 100, resets_at = resets_at, group = meter.group })
        end
      end
    end
  end

  -- The latest windows of an account.
  function bridge.limits(ctx, slot)
    return bridge.call(ctx, "GET", account_path(slot, "/limits"), nil, "30s").windows or {}
  end

  local function refresh_limits(ctx, credential)
    if options.meters == nil then
      return
    end
    local _, failure = errors.try(function()
      bridge.observe(credential, bridge.limits(ctx, credential.data.account))
    end)
    if failure then
      ctx.log:warn("limit windows not read", { detail = failure.message })
    end
  end

  -- The meter of the window a rate limit names. A failure carries only the
  -- window name, so a meters function gets the window from the account.
  local function refused_meter(ctx, slot, name)
    if name == nil or name == "" then
      return nil
    end
    local refused = { name = name }
    if type(options.meters) == "function" then
      local windows, failure = errors.try(bridge.limits, ctx, slot)
      if failure then
        ctx.log:warn("limit windows not read", { detail = failure.message })
      end
      for _, window in ipairs(windows or {}) do
        if window.name == name then
          refused = window
        end
      end
    end
    return meter_of(refused)
  end

  -- -------------------------------------------------------------------------
  -- Chat
  -- -------------------------------------------------------------------------

  -- The verdict of a bridge failure before the reply started.
  local function verdict(ctx, failure, try)
    local routed = client.error(failure, label)
    local code = failure.code
    if code == "rate_limit" then
      if options.on_rate_limit ~= nil then
        return options.on_rate_limit(ctx, try, routed, wait_of(failure))
      end
      local meter = refused_meter(ctx, options.account or try.credential.data.account, failure.window)
      if meter ~= nil then
        -- The meter takes the account out until the window resets.
        try:observe(meter.meter, { exhausted = true, resets_in = reset_in(failure), group = meter.group })
        return try:next_credential { reason = "limit window " .. failure.window, error = routed }
      end
      return try:cool(wait_of(failure), { reason = "rate limited", error = routed })
    end
    if code == "not_signed_in" then
      return try:reject("sign in again")
    end
    if code == "billing" then
      return try:cool(nil, { scope = "credential", reason = "billing", error = routed })
    end
    if code == "busy" then
      return try:next_credential { reason = "busy", error = routed }
    end
    if code == "upstream_error" then
      return try:upstream_fault(routed)
    end
    return try:fail(routed)
  end

  -- Every bridge failure decides by its code. The default policy keys
  -- statuses one by one, and a status key beats a class key, so each one is
  -- listed.
  local POLICY_STATUSES = { 400, 401, 402, 403, 404, 408, 413, 422, 429, 503 }

  local function policy_of(ctx)
    local decide = function(response, try)
      return verdict(ctx, failure_of(response.body, response.status), try)
    end
    local policy = { ["4xx"] = decide, ["5xx"] = decide }
    for _, status in ipairs(POLICY_STATUSES) do
      policy[status] = decide
    end
    return policy
  end

  -- The credentials an attempt runs on: none for a keyless bridge, the given
  -- ones, or the usable ones.
  local function attempt_credentials(given)
    if options.account ~= nil then
      return false
    end
    return given
  end

  local function slot_of(try)
    return options.account or try.credential.data.account
  end

  -- Writes one bridge answer to reply. A failure frame before the reply
  -- started returns its verdict; after, it raises.
  local function read_answer(ctx, request, reply, response, try)
    if not request.stream then
      local body = response:json()
      body.account_failures = nil
      reply:response(body)
      return
    end
    for event in response:events("sse") do
      if event.data == "[DONE]" then
        break
      end
      if event.data ~= "" then
        local chunk = event:json()
        if type(chunk.error) == "table" then
          if not reply.started then
            return verdict(ctx, chunk.error, try)
          end
          error(client.error(chunk.error, label))
        end
        if (chunk.choices ~= nil and #chunk.choices > 0) or chunk.usage ~= nil then
          chunk.account_failures = nil
          reply:chunk(chunk)
        end
      end
    end
  end

  local function anonymize_tools(ctx)
    if type(options.anonymize_tools) == "function" then
      return options.anonymize_tools(ctx) == true
    end
    return options.anonymize_tools == true
  end

  -- The chat handler. A keyless bridge (options.account) sends its one
  -- account and rotates nothing; otherwise each credential is one account.
  -- credentials limits the attempt to these credentials.
  function bridge.chat(ctx, request, reply, credentials)
    local body_options = { anonymize_tools = anonymize_tools(ctx) }
    ctx:attempt {
      credentials = attempt_credentials(credentials),
      cooldown = "model",
      proxies = 1,
      policy = policy_of(ctx),
      send = function(try)
        return bridge.request(ctx, "POST", "/v1/chat/completions", {
          json = client.body(request, { slot_of(try) }, body_options),
          stream = request.stream == true,
          timeout = CHAT_TIMEOUT,
        })
      end,
      read = function(response, try)
        local outcome = read_answer(ctx, request, reply, response, try)
        if outcome ~= nil then
          return outcome
        end
        if options.account == nil then
          refresh_limits(ctx, try.credential)
        end
      end,
    }
  end

  -- -------------------------------------------------------------------------
  -- Models and accounts
  -- -------------------------------------------------------------------------

  -- A 3.0 card from a bridge card.
  local function card_of(entry)
    local card = {
      name = entry.name,
      display_name = entry.display_name,
      description = entry.description,
      context_window = entry.context_window,
      max_output_tokens = entry.max_tokens,
      input_modalities = entry.input_modalities,
      output_modalities = entry.output_modalities,
      parameters = { "tools", "tool_choice" },
    }
    if type(entry.reasoning) == "table" and #(entry.reasoning.supported_efforts or {}) > 0 then
      card.parameters = { "tools", "tool_choice", "reasoning_effort", "response_format" }
      card.reasoning = {
        efforts = entry.reasoning.supported_efforts,
        enabled_by_default = entry.reasoning.default_enabled == true,
      }
    end
    return card
  end

  -- The models the CLI offers one account, or the keyless account.
  function bridge.models(ctx, credential)
    local slot = options.account or credential.data.account
    local listed = bridge.call(ctx, "GET", account_path(slot, "/models"), nil, "3m").models or {}
    local cards = {}
    for _, entry in ipairs(listed) do
      cards[#cards + 1] = card_of(entry)
    end
    return cards
  end

  function bridge.account(ctx, slot)
    return bridge.call(ctx, "GET", account_path(slot), nil, "60s")
  end

  -- Health of one account: its sign-in, plus its limit windows.
  function bridge.test_credential(ctx, credential)
    local status, failure = errors.try(bridge.account, ctx, credential.data.account)
    if failure then
      return "unknown", failure.message
    end
    if type(status.status) ~= "table" or status.status.signed_in ~= true then
      return "unhealthy", "the account is not signed in: sign in again"
    end
    if status.status.plan ~= nil and status.status.plan ~= "" then
      credential:status { text = status.status.plan, tint = "neutral" }
    end
    if options.billing ~= nil then
      credential:billing(options.billing)
    end
    refresh_limits(ctx, credential)
    return "healthy"
  end

  -- A minimal generation on the model. credentials limits the test to
  -- these credentials.
  function bridge.test_model(ctx, model, credentials)
    if model.family ~= "chat" then
      return "unknown", "no probe for " .. tostring(model.family)
    end
    local probe = {
      model = model.name,
      messages = { { role = "user", content = "Reply with one word: ok" } },
    }
    local body, failure = errors.try(function()
      return ctx:attempt {
        credentials = attempt_credentials(credentials),
        cooldown = "model",
        proxies = 1,
        policy = policy_of(ctx),
        send = function(try)
          return bridge.request(ctx, "POST", "/v1/chat/completions", {
            json = client.body(probe, { slot_of(try) }),
            timeout = "5m",
          })
        end,
        read = function(response)
          return response:json()
        end,
      }
    end)
    if failure then
      if errors.is(failure, "rate_limit") or errors.is(failure, "insufficient_quota") or errors.is(failure, "payment_required") then
        return "limited", failure.message
      end
      if errors.is(failure, "model_not_found") or errors.is(failure, "invalid_request_error") then
        return "unhealthy", failure.message
      end
      return "unknown", failure.message
    end
    local message = ((body.choices or {})[1] or {}).message or {}
    local raw_usage = type(body.usage) == "table" and body.usage or nil
    local usage = raw_usage and {
      input_tokens = tonumber(raw_usage.prompt_tokens) or 0,
      output_tokens = tonumber(raw_usage.completion_tokens) or 0,
    } or nil
    return "healthy", nil, (message.content or ""):sub(1, 60), usage
  end

  -- Removes the account with its sign-in and sessions.
  function bridge.remove_account(ctx, slot)
    bridge.call(ctx, "DELETE", account_path(slot), nil, "60s")
  end

  -- -------------------------------------------------------------------------
  -- Credentials
  -- -------------------------------------------------------------------------

  -- The credentials table of the provider. keys: { method, title, own_use }
  -- are locale keys of the plugin.
  function bridge.credentials(keys)
    local view = bridge.sign_in_view("bridge_sign_in", keys)
    return {
      { id = "sign_in", label = t(keys.method), view = view, reauth = true },
      validate = function(_, data)
        if type(data.account) ~= "string" or data.account:match(SLOT_PATTERN) == nil then
          error(errors.invalid_request("account must be a bridge account slot", { param = "account" }))
        end
        return { account = data.account, email = type(data.email) == "string" and data.email or "" }
      end,
      label = function(data)
        if type(data.email) == "string" and data.email ~= "" then
          return data.email
        end
        return data.account
      end,
      -- A provider may mix bridge accounts with other credentials, such as
      -- API keys: those have no account to remove.
      on_delete = function(ctx, credential)
        if credential.data.account ~= nil then
          bridge.remove_account(ctx, credential.data.account)
        end
      end,
    }
  end

  -- -------------------------------------------------------------------------
  -- Sign-in view
  -- -------------------------------------------------------------------------

  -- The sign-in runs inside the CLI: a device sign-in shows a code to type
  -- on the vendor page; a code sign-in takes the code the page shows.
  function bridge.sign_in_view(id, keys)
    local function login_path(state, suffix)
      return account_path(state.slot, "/login" .. (suffix or ""))
    end

    local function fail(state, problem, detail)
      state.step = "start"
      state.problem = problem
      state.detail = detail
    end

    local function finish(view, ctx)
      local state = view.state
      local account = bridge.account(ctx, state.slot)
      local email = ""
      if type(account.status) == "table" and type(account.status.email) == "string" then
        email = account.status.email
      end
      state.saved = true
      ctx.log:info("account signed in")
      view:save_credential({ account = state.slot, email = email }, { label = email ~= "" and email or nil })
    end

    return ui.view(id, {
      init = function(_, props)
        local existing = props and props.credential
        return { step = "start", slot = existing and existing.data.account or nil, reauth = existing ~= nil }
      end,

      render = function(view)
        local state = view.state
        local problem = ui.when(state.problem ~= nil, ui.banner { t(state.problem or "bridge-client.error.sign_in_failed"), tint = "danger" })
        local detail = ui.when(state.detail ~= nil, ui.code { state.detail or "" })
        if state.step == "device" then
          return ui.vstack {
            gap = "group",
            ui.text { t"bridge-client.sign_in.step_device_code", tint = "neutral" },
            ui.hstack { gap = "section", align = "center",
              ui.qr { value = state.url, size = 112 },
              ui.vstack { gap = "group",
                ui.code { state.user_code, label = t"bridge-client.sign_in.device_code", copy = true },
                ui.link { t"bridge-client.sign_in.open", url = state.url, style = "button" },
              },
            },
            ui.progress { t"bridge-client.sign_in.waiting" },
            ui.interval { key = "check", every = "5s", on_tick = "check" },
            ui.button { t"bridge-client.sign_in.start_over", on_click = "restart" },
          }
        end
        if state.step == "code" then
          return ui.vstack {
            gap = "group",
            problem,
            detail,
            ui.text { t"bridge-client.sign_in.step_open", tint = "neutral" },
            ui.link { t"bridge-client.sign_in.open", url = state.url, style = "button" },
            ui.input { bind = "code", label = t"bridge-client.sign_in.code", hint = t"bridge-client.sign_in.step_paste_code", required = true },
            ui.button { t"bridge-client.sign_in.start_over", on_click = "restart" },
            ui.button { t"bridge-client.sign_in.submit", style = "primary", on_click = "submit", busy = true },
          }
        end
        return ui.vstack {
          gap = "group",
          problem,
          detail,
          ui.text { t(keys.title), tint = "neutral" },
          ui.banner { t(keys.own_use), tint = "info" },
          ui.button { t"bridge-client.sign_in.start", style = "primary", on_click = "start", busy = true },
        }
      end,

      actions = {
        start = function(view, ctx)
          local state = view.state
          state.problem, state.detail = nil, nil
          local _, failure = errors.try(bridge.up, ctx)
          if failure then
            fail(state, failure.reason == "preparing" and "bridge-client.error.preparing" or "bridge-client.error.container",
              failure.reason ~= "preparing" and failure.message or nil)
            return
          end
          if state.slot == nil then
            state.slot = crypto.random(8, "hex")
          end
          local started, start_failure = errors.try(bridge.call, ctx, "POST", login_path(state), nil, "90s")
          if start_failure then
            local preparing = errors.is(start_failure, "unavailable")
            fail(state, preparing and "bridge-client.error.preparing" or "bridge-client.error.sign_in_failed", start_failure.message)
            return
          end
          local prompt = started.prompt
          if type(prompt) ~= "table" or type(prompt.url) ~= "string" then
            fail(state, "bridge-client.error.sign_in_failed", "the bridge returned no sign-in page")
            return
          end
          state.url = prompt.url
          state.user_code = prompt.user_code
          state.step = prompt.kind == "device" and "device" or "code"
        end,

        check = function(view, ctx)
          local state = view.state
          local status = bridge.call(ctx, "GET", login_path(state), nil, "60s")
          if status.state == "waiting" then
            return
          end
          if status.state == "succeeded" then
            finish(view, ctx)
            return
          end
          fail(state, status.state == "none" and "bridge-client.error.expired" or "bridge-client.error.sign_in_failed", status.message)
        end,

        submit = function(view, ctx)
          local state = view.state
          local code = type(state.code) == "string" and state.code:match("^%s*(.-)%s*$") or ""
          if code == "" then
            state.problem = "bridge-client.error.missing_code"
            return
          end
          state.problem, state.detail = nil, nil
          local status, failure = errors.try(bridge.call, ctx, "POST", login_path(state, "/code"), { code = code }, "120s")
          if failure then
            state.problem, state.detail = "bridge-client.error.sign_in_failed", failure.message
            return
          end
          if status.state == "succeeded" then
            finish(view, ctx)
            return
          end
          state.problem, state.detail = "bridge-client.error.sign_in_failed", status.message
        end,

        restart = function(view, ctx)
          local state = view.state
          if state.slot ~= nil then
            bridge.call(ctx, "DELETE", login_path(state), nil, "30s")
          end
          view:reset { slot = state.reauth and state.slot or nil }
        end,
      },

      -- An abandoned new sign-in leaves no empty account behind. A reauth
      -- keeps its account.
      close = function(view, ctx)
        local state = view.state
        if state.slot == nil or state.saved then
          return
        end
        local _, failure = errors.try(function()
          if state.reauth then
            bridge.call(ctx, "DELETE", login_path(state), nil, "30s")
          else
            bridge.remove_account(ctx, state.slot)
          end
        end)
        if failure then
          ctx.log:warn("abandoned sign-in not cleaned up", { detail = failure.message })
        end
      end,
    })
  end

  -- -------------------------------------------------------------------------
  -- Jobs
  -- -------------------------------------------------------------------------

  -- Keeps the container running while it has accounts, and refreshes the
  -- limit windows of every account.
  function bridge.keep_running(every)
    return {
      every = every or "5m",
      on_start = true,
      timeout = "3m",
      run = function(ctx)
        local credentials = {}
        if options.account == nil then
          for _, credential in ipairs(ctx.credentials:all()) do
            if credential.data.account ~= nil then
              credentials[#credentials + 1] = credential
            end
          end
          if #credentials == 0 then
            return
          end
        end
        local _, failure = errors.try(bridge.up, ctx, "2m")
        if failure then
          if failure.reason == "preparing" then
            return
          end
          error(failure)
        end
        for _, credential in ipairs(credentials) do
          refresh_limits(ctx, credential)
        end
      end,
    }
  end

  return bridge
end

return client
