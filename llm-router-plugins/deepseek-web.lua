-- DeepSeek web chat through ds-web-server in a Docker container: thinking,
-- streaming, tools, files, web search.
--
-- ds-web-server (github.com/TheSlopMachine/ds-web-server, a ds-free-api
-- fork) serves the DeepSeek web chat as an OpenAI API. One container holds
-- every DeepSeek account of the provider. The router owns the accounts:
-- they are its credentials. A job pushes them into the container account
-- pool, and each request names its account in X-DS-Account, so a failure
-- cools or rejects exactly that credential.
local plugin = require("plugin")
local ui = require("ui")
local errors = require("errors")
local json = require("json")
local crypto = require("crypto")
local encoding = require("encoding")
local t = ui.t

plugin.manifest {
  id = "theslopmachine/deepseek-web",
  name = "DeepSeek Web",
  version = "2.0.0",
  api = "3.0",
  description = "DeepSeek web chat through ds-web-server in a Docker container: thinking, streaming, tools, files, web search",
  license = "MIT",
  hosts = { "chat.deepseek.com", "fe-static.deepseek.com", "hif-leim.deepseek.com", "hif-dliq.deepseek.com" },
  icon = "https://www.deepseek.com/favicon.ico",
  docker = {
    images = {
      server = "ghcr.io/theslopmachine/ds-free-api:v0.6.0@sha256:ec6a23a4e50961e1eb929efefa68d9facb05a286926c4bdbd2aa2393dccb8887",
    },
    limits = { memory = "512MiB", cpu = 1, containers = 1 },
  },
}

plugin.locales {
  en = {
    ["deepseek.sign_in"] = "Sign in",
    ["deepseek.sign_in.subtitle"] = "The router stores the account and keeps the container in sync.",
    ["deepseek.sign_in.step_browser"] = "1. Sign in at chat.deepseek.com in Chrome, Edge or Firefox. Use a separate browser profile for each account.",
    ["deepseek.sign_in.open"] = "Open DeepSeek",
    ["deepseek.sign_in.step_console"] = "2. On that page press F12, open Console and run this command. It copies the device ID. If the console blocks pasting, type allow pasting first.",
    ["deepseek.sign_in.submit"] = "Sign in",
    ["deepseek.field.login"] = "Email or phone",
    ["deepseek.field.area_code"] = "Area code",
    ["deepseek.field.password"] = "Password",
    ["deepseek.field.device_id"] = "Device ID",
    ["deepseek.error.missing_fields"] = "Enter the email or phone, the password and the device ID.",
    ["deepseek.error.preparing"] = "The ds-web-server image is downloading. Try again in a minute.",
    ["deepseek.error.container"] = "The ds-web-server container is not ready.",
    ["deepseek.error.sign_in_failed"] = "DeepSeek rejected the sign-in.",
    ["deepseek.error.invalid_credentials"] = "Wrong email, phone or password.",
    ["deepseek.error.device_rejected"] = "DeepSeek rejected the device ID. Copy it again from the browser where you signed in.",
    ["deepseek.error.muted"] = "DeepSeek muted this account. Try again after the mute ends.",
    ["deepseek.error.banned"] = "DeepSeek banned this account.",
    ["deepseek.error.blocked"] = "DeepSeek blocked the sign-in from this network.",
    ["deepseek.error.unavailable"] = "DeepSeek did not answer. Try again.",
  },
  ru = {
    ["deepseek.sign_in"] = "Вход",
    ["deepseek.sign_in.subtitle"] = "Роутер хранит аккаунт и синхронизирует его с контейнером.",
    ["deepseek.sign_in.step_browser"] = "1. Войдите на chat.deepseek.com в Chrome, Edge или Firefox. Для каждого аккаунта используйте отдельный профиль браузера.",
    ["deepseek.sign_in.open"] = "Открыть DeepSeek",
    ["deepseek.sign_in.step_console"] = "2. На этой странице нажмите F12, откройте Console и выполните команду. Она копирует ID устройства. Если консоль запрещает вставку, сначала введите allow pasting.",
    ["deepseek.sign_in.submit"] = "Войти",
    ["deepseek.field.login"] = "Email или телефон",
    ["deepseek.field.area_code"] = "Код страны",
    ["deepseek.field.password"] = "Пароль",
    ["deepseek.field.device_id"] = "ID устройства",
    ["deepseek.error.missing_fields"] = "Введите email или телефон, пароль и ID устройства.",
    ["deepseek.error.preparing"] = "Образ ds-web-server загружается. Повторите через минуту.",
    ["deepseek.error.container"] = "Контейнер ds-web-server не готов.",
    ["deepseek.error.sign_in_failed"] = "DeepSeek отклонил вход.",
    ["deepseek.error.invalid_credentials"] = "Неверный email, телефон или пароль.",
    ["deepseek.error.device_rejected"] = "DeepSeek отклонил ID устройства. Скопируйте его заново в браузере, где вы вошли.",
    ["deepseek.error.muted"] = "DeepSeek ограничил этот аккаунт. Повторите после окончания ограничения.",
    ["deepseek.error.banned"] = "DeepSeek заблокировал этот аккаунт.",
    ["deepseek.error.blocked"] = "DeepSeek заблокировал вход из этой сети.",
    ["deepseek.error.unavailable"] = "DeepSeek не ответил. Повторите попытку.",
  },
}

local PORT = 22217
local CONFIG_PATH = "/app/config/config.toml"
local SEARCH_SUFFIX = "-search"
local SIGN_IN_URL = "https://chat.deepseek.com/sign_in"
local DEVICE_ID_COMMAND = "copy(SMSdk.getDeviceId())"
local DEFAULT_AREA_CODE = "+86"
local ACCOUNT_FIELDS = { "email", "mobile", "area_code", "password", "device_id" }
-- A cooldown lasts at most 90 days; a mute can last longer.
local MAX_WAIT_SECONDS = 90 * 24 * 3600

-- The Android app identity: from a European address the CloudFront WAF
-- challenges the web identity at sign-in and lets the app identity through.
-- Container traffic routes through the router's egress. Search runs only on
-- request.
local CORE_SETTINGS = {
  { "emulation", "okhttp4_12" },
  { "user_agent", "DeepSeek/2.5.0 Android/35" },
  { "client_platform", "android" },
  { "client_os", "android" },
  { "default_search_enabled", false },
}

-- ---------------------------------------------------------------------------
-- Container
-- ---------------------------------------------------------------------------

-- The container's API key and admin token, made once per plugin.
local function complete_secrets(stored)
  return type(stored) == "table" and stored.api_key ~= nil and stored.admin_token ~= nil
end

local function secrets(ctx)
  local store = ctx.storage("container")
  local stored = store:get("secrets")
  if complete_secrets(stored) then
    return stored
  end
  store:update("secrets", function(current)
    if complete_secrets(current) then
      return current
    end
    return { api_key = "sk-" .. crypto.random(24, "hex"), admin_token = crypto.random(32, "hex") }
  end)
  return store:get("secrets")
end

local function toml_value(value)
  if type(value) == "boolean" then
    return tostring(value)
  end
  return "\"" .. value .. "\""
end

local function config_toml(keys)
  local lines = {
    "[server]",
    "host = \"0.0.0.0\"",
    "port = " .. PORT,
    "",
    "[[api_keys]]",
    "key = \"" .. keys.api_key .. "\"",
    "description = \"llm-router\"",
    "",
    "[admin]",
    "api_token = \"" .. keys.admin_token .. "\"",
    "",
    "[ds_core]",
  }
  for _, setting in ipairs(CORE_SETTINGS) do
    lines[#lines + 1] = setting[1] .. " = " .. toml_value(setting[2])
  end
  return table.concat(lines, "\n") .. "\n"
end

local function server(ctx)
  return ctx.docker:container("deepseek", {
    image = "server",
    ports = { PORT },
    files = { [CONFIG_PATH] = config_toml(secrets(ctx)) },
    restart = "on_failure",
    -- The port opens before the server answers. "-Y off": the health probe
    -- hits loopback directly.
    health = {
      command = { "wget", "-q", "-Y", "off", "-O", "/dev/null", "http://127.0.0.1:" .. PORT .. "/health" },
      interval = "2s",
      timeout = "2s",
      start_period = "2s",
      retries = 15,
    },
  })
end

-- One request to the container. A stopped container starts once and the
-- request repeats.
local function container_request(ctx, method, path, options)
  local container = server(ctx)
  local response, failure = errors.try(function()
    return container:http(PORT):request(method, path, options)
  end)
  if failure then
    if not (errors.is(failure, "docker") and (failure.reason == "not_running" or failure.reason == "not_found")) then
      error(failure)
    end
    container:up { port = PORT, timeout = "60s" }
    response = container:http(PORT):request(method, path, options)
  end
  return response
end

-- The container answers {"error": "text"} on the admin API and
-- {"error": {"message", "code"}} on /v1.
local function decode_error(body)
  local decoded_ok, decoded = pcall(json.decode, body or "")
  if decoded_ok and type(decoded) == "table" then
    if type(decoded.error) == "table" then
      return decoded.error.message or "", decoded.error.code
    end
    if type(decoded.error) == "string" then
      return decoded.error, nil
    end
  end
  return string.sub(body or "", 1, 1000), nil
end

-- ---------------------------------------------------------------------------
-- Accounts
-- ---------------------------------------------------------------------------

local function account_of(data)
  local account = {}
  for _, field in ipairs(ACCOUNT_FIELDS) do
    account[field] = (data or {})[field] or ""
  end
  return account
end

local function account_id(account)
  if account.email ~= "" then
    return account.email
  end
  return account.mobile
end

local function admin_call(ctx, method, path, body, timeout)
  local response = container_request(ctx, method, path, {
    bearer = secrets(ctx).admin_token,
    json = body,
    timeout = timeout or "30s",
  })
  if response.status ~= 200 then
    error(
      errors.upstream(
        "ds-web-server " .. method .. " " .. path .. " answered " .. tostring(response.status) .. ": " .. decode_error(response.body)
      )
    )
  end
  return response:json()
end

-- Makes the container pool hold exactly these accounts. Unchanged accounts
-- keep their session; new and changed ones sign in before the call returns.
local function replace_accounts(ctx, accounts)
  return admin_call(ctx, "PUT", "/admin/api/accounts", { accounts = json.array(accounts) }, "15m")
end

-- Adds or updates one account and returns its pool status.
local function put_account(ctx, account)
  return admin_call(ctx, "PUT", "/admin/api/accounts/" .. encoding.url.encode(account_id(account)), account, "5m")
end

local function delete_account(ctx, id)
  return admin_call(ctx, "DELETE", "/admin/api/accounts/" .. encoding.url.encode(id))
end

local function account_status(ctx, id)
  for _, entry in ipairs(admin_call(ctx, "GET", "/admin/api/accounts").accounts or {}) do
    if entry.id == id then
      return entry
    end
  end
  return nil
end

local function signed_in(status)
  return status.state == "idle" or status.state == "busy"
end

-- ---------------------------------------------------------------------------
-- Chat
-- ---------------------------------------------------------------------------

-- Error codes of a request pinned with X-DS-Account. "cool": transient, the
-- credential waits Retry-After. "dead": DeepSeek rejects the account itself.
local ACCOUNT_OUTCOMES = {
  account_not_found = "sync",
  account_busy = "cool",
  account_quota_exhausted = "cool",
  account_muted = "cool",
  account_recovering = "cool",
  account_unavailable = "cool",
  account_blocked = "cool",
  account_invalid_credentials = "dead",
  account_banned = "dead",
  account_device_rejected = "dead",
  account_rejected = "dead",
  account_health_check_failed = "dead",
  account_invalid_config = "dead",
}

-- "<model>-search" is the same model with DeepSeek web search on.
local function upstream_model(model)
  if #model > #SEARCH_SUFFIX and model:sub(-#SEARCH_SUFFIX) == SEARCH_SUFFIX then
    return model:sub(1, #model - #SEARCH_SUFFIX), true
  end
  return model, false
end

-- Thinking is on unless reasoning_effort is "none". Every other effort
-- turns it on: DeepSeek has no effort levels.
local function chat_payload(request)
  local model, search = upstream_model(request.model)
  local payload = {
    model = model,
    messages = request.messages,
    tools = request.tools,
    tool_choice = request.tool_choice,
    parallel_tool_calls = request.parallel_tool_calls,
    max_tokens = request.max_tokens,
    max_completion_tokens = request.max_completion_tokens,
    stop = request.stop,
    response_format = request.response_format,
    reasoning_effort = request.reasoning_effort,
    stream = request.stream == true,
  }
  if request.stream then
    payload.stream_options = { include_usage = true }
  end
  if search then
    payload.web_search_options = { search_context_size = "high" }
  end
  return payload
end

-- A failure that is not about the account.
local function request_failure(response, try)
  local text = decode_error(response.body)
  local message = "ds-web-server status " .. tostring(response.status) .. ": " .. text
  if response.status == 429 then
    return try:fail(errors.rate_limit(message, { retry_after = response:header("retry-after") }))
  end
  if response.status == 400 then
    -- ds-web-server names an unknown model with this text.
    if text:find("不支持的模型", 1, true) ~= nil then
      return try:fail(errors.model_not_found(message))
    end
    return try:fail(errors.invalid_request(message))
  end
  return try:fail(errors.upstream(message))
end

local function decide(ctx)
  local synced = {}
  return function(response, try)
    local _, code = decode_error(response.body)
    local outcome = ACCOUNT_OUTCOMES[code or ""]
    if outcome == nil then
      return request_failure(response, try)
    end
    if outcome == "sync" then
      -- The container lost the account (a fresh container): add it and send
      -- again once. Lost again right after the sync, it waits.
      local status = put_account(ctx, account_of(try.credential.data))
      if signed_in(status) and not synced[try.credential.id] then
        synced[try.credential.id] = true
        return try:retry()
      end
      outcome = signed_in(status) and "cool" or "dead"
      code = signed_in(status) and code or ("account_" .. tostring(status.failure and status.failure.kind or "rejected"))
    end
    if outcome == "cool" then
      local wait = tonumber(response:header("retry-after"))
      wait = wait and math.min(math.max(wait, 1), MAX_WAIT_SECONDS)
      return try:cool(wait, {
        reason = code,
        error = errors.rate_limit("no DeepSeek account accepted the request", { retry_after = wait }),
      })
    end
    return try:reject(code)
  end
end

local function call(ctx, payload, read, timeout)
  local policy = decide(ctx)
  return ctx:attempt {
    -- The container's egress carries every account: one exit per attempt.
    proxies = 1,
    policy = { ["4xx"] = policy, ["5xx"] = policy, [400] = policy, [401] = policy, [403] = policy, [404] = policy, [429] = policy, [503] = policy },
    send = function(try)
      return container_request(ctx, "POST", "/v1/chat/completions", {
        bearer = secrets(ctx).api_key,
        headers = { ["x-ds-account"] = account_id(account_of(try.credential.data)) },
        json = payload,
        stream = payload.stream,
        timeout = timeout or "15m",
      })
    end,
    read = read,
  }
end

local function chat(ctx, request, reply)
  call(ctx, chat_payload(request), function(response)
    if not request.stream then
      reply:response(response:json())
      return
    end
    for event in response:events("sse") do
      if event.data == "[DONE]" then
        break
      end
      if event.data ~= "" then
        local chunk = event:json()
        if (chunk.choices ~= nil and #chunk.choices > 0) or chunk.usage ~= nil then
          reply:chunk(chunk)
        end
      end
    end
  end)
end

-- ---------------------------------------------------------------------------
-- Model cards
-- ---------------------------------------------------------------------------

local function display_name(model)
  local kind = model:gsub("^deepseek%-", "")
  return "DeepSeek " .. kind:sub(1, 1):upper() .. kind:sub(2)
end

local function model_card(entry, search)
  local card = {
    name = entry.id,
    display_name = display_name(entry.id),
    description = "DeepSeek web chat.",
    context_window = entry.context_window,
    max_output_tokens = entry.max_tokens,
    input_modalities = { "text", "image", "file" },
    parameters = { "tools" },
    reasoning = { efforts = { "high", "none" }, default_effort = "high", enabled_by_default = true },
  }
  if search then
    card.name = entry.id .. SEARCH_SUFFIX
    card.display_name = card.display_name .. " Search"
    card.description = "DeepSeek web chat with web search."
  end
  return card
end

local function list_models(ctx)
  local response = container_request(ctx, "GET", "/v1/models", { bearer = secrets(ctx).api_key, timeout = "30s" })
  if not response.ok then
    error(errors.from_response(response))
  end
  local cards = {}
  -- The list repeats each model under its bare name: keep the deepseek- ids.
  for _, entry in ipairs(response:json().data or {}) do
    if entry.id:find("^deepseek%-") ~= nil then
      cards[#cards + 1] = model_card(entry, false)
      cards[#cards + 1] = model_card(entry, true)
    end
  end
  return cards
end

-- ---------------------------------------------------------------------------
-- Sign-in
-- ---------------------------------------------------------------------------

local function trim(value)
  if type(value) ~= "string" then
    return ""
  end
  return (value:match("^%s*(.-)%s*$"))
end

-- The console prints the ID in quotes. Users paste either form.
local function clean_device_id(value)
  local text = trim(value)
  return text:match("^[\"'](.*)[\"']$") or text
end

local function account_from_form(state)
  local login = trim(state.login)
  local password = state.password
  local device_id = clean_device_id(state.device_id)
  if login == "" or type(password) ~= "string" or password == "" or device_id == "" then
    return nil
  end
  local account = { email = "", mobile = "", area_code = "", password = password, device_id = device_id }
  if login:find("@", 1, true) ~= nil then
    account.email = login
  else
    account.mobile = (login:gsub("[%s%-]", ""))
    account.area_code = trim(state.area_code)
    if account.area_code == "" then
      account.area_code = DEFAULT_AREA_CODE
    end
  end
  return account
end

-- Sign-in failure kinds with their own explanation.
local FAILURE_KEYS = {
  invalid_credentials = "deepseek.error.invalid_credentials",
  device_rejected = "deepseek.error.device_rejected",
  muted = "deepseek.error.muted",
  banned = "deepseek.error.banned",
  blocked = "deepseek.error.blocked",
  unavailable = "deepseek.error.unavailable",
}

local sign_in = ui.view("sign_in", {
  init = function()
    return { area_code = DEFAULT_AREA_CODE }
  end,

  render = function(view)
    local state = view.state
    return ui.vstack {
      ui.when(state.problem ~= nil, ui.banner { t(state.problem or "deepseek.error.sign_in_failed"), tint = "danger" }),
      ui.when(state.detail ~= nil, ui.code { state.detail or "" }),
      ui.text { t"deepseek.sign_in.subtitle", tint = "neutral" },
      ui.text(t"deepseek.sign_in.step_browser"),
      ui.link { t"deepseek.sign_in.open", url = SIGN_IN_URL },
      ui.text(t"deepseek.sign_in.step_console"),
      ui.code { DEVICE_ID_COMMAND, copy = true },
      ui.grid {
        columns = 2,
        ui.input { bind = "login", label = t"deepseek.field.login", placeholder = "you@example.com", required = true },
        ui.input { bind = "area_code", label = t"deepseek.field.area_code", placeholder = DEFAULT_AREA_CODE },
      },
      ui.secret { bind = "password", label = t"deepseek.field.password", required = true },
      ui.input { bind = "device_id", label = t"deepseek.field.device_id", required = true },
      ui.button { t"deepseek.sign_in.submit", style = "primary", on_click = "sign_in", busy = true },
    }
  end,

  actions = {
    sign_in = function(view, ctx)
      local state = view.state
      state.problem, state.detail = nil, nil
      local account = account_from_form(state)
      if account == nil then
        state.problem = "deepseek.error.missing_fields"
        return
      end
      local _, failure = errors.try(function()
        server(ctx):up { port = PORT, timeout = "90s" }
      end)
      if failure then
        state.problem = failure.reason == "preparing" and "deepseek.error.preparing" or "deepseek.error.container"
        state.detail = failure.reason ~= "preparing" and failure.message or nil
        return
      end
      local status, put_failure = errors.try(put_account, ctx, account)
      if put_failure then
        state.problem, state.detail = "deepseek.error.container", put_failure.message
        return
      end
      if signed_in(status) then
        view:save_credential(account, { label = account_id(account) })
        return
      end
      -- A failed account leaves the pool: the pool holds router credentials only.
      local _, drop_failure = errors.try(delete_account, ctx, account_id(account))
      if drop_failure then
        ctx.log:warn("failed account stays in the pool", { detail = drop_failure.message })
      end
      local reason = status.failure or {}
      ctx.log:warn("account sign-in fails", { reason = reason.kind, detail = reason.message })
      state.problem = FAILURE_KEYS[reason.kind or ""] or "deepseek.error.sign_in_failed"
      state.detail = reason.message
    end,
  },
})

-- ---------------------------------------------------------------------------
-- Tests
-- ---------------------------------------------------------------------------

local function test_credential(ctx, credential)
  local account = account_of(credential.data)
  local status, failure = errors.try(function()
    return account_status(ctx, account_id(account)) or put_account(ctx, account)
  end)
  if failure then
    return "unknown", failure.message
  end
  if signed_in(status) then
    return "healthy"
  end
  local reason = status.failure or {}
  if status.state == "error" or reason.kind == "unavailable" then
    return "unknown", "sign-in is being retried: " .. (reason.message or "no detail")
  end
  if reason.kind == "muted" then
    return "limited", "muted: " .. (reason.message or "no detail")
  end
  return "unhealthy", (reason.kind or "invalid") .. ": " .. (reason.message or "no detail")
end

local function test_model(ctx, model)
  if model.family ~= "chat" then
    return "unknown", "no probe for " .. tostring(model.family)
  end
  local payload = chat_payload {
    model = model.name,
    messages = { { role = "user", content = "hi" } },
    max_tokens = 8,
    reasoning_effort = "none",
  }
  local body, failure = errors.try(call, ctx, payload, function(response)
    return response:json()
  end, "2m")
  if failure then
    if errors.is(failure, "rate_limit") then
      return "limited", failure.message
    end
    if errors.is(failure, "model_not_found") or errors.is(failure, "upstream_error") then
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

-- ---------------------------------------------------------------------------
-- Provider
-- ---------------------------------------------------------------------------

plugin.provider("deepseek-web", {
  credentials = {
    { id = "sign_in", label = t"deepseek.sign_in", view = sign_in, reauth = true },
    validate = function(_, data)
      local account = account_of(data)
      if account_id(account) == "" then
        error(errors.invalid_request("set an email or a phone number"))
      end
      if account.password == "" then
        error(errors.invalid_request("set the password", { param = "password" }))
      end
      if account.device_id == "" then
        error(errors.invalid_request("set the device ID", { param = "device_id" }))
      end
      return account
    end,
    label = function(data)
      return account_id(account_of(data))
    end,
    billing = "free",
    on_update = function(ctx, credential)
      put_account(ctx, account_of(credential.data))
    end,
    on_delete = function(ctx, credential)
      delete_account(ctx, account_id(account_of(credential.data)))
    end,
  },

  models = list_models,
  chat = chat,
  test_credential = test_credential,
  test_model = test_model,

  jobs = {
    -- Keeps the container running and its pool equal to the credentials.
    sync = {
      every = "1m",
      on_start = true,
      timeout = "15m",
      run = function(ctx)
        local _, failure = errors.try(function()
          server(ctx):up { port = PORT, timeout = "2m" }
        end)
        if failure then
          if failure.reason == "preparing" then
            return
          end
          error(failure)
        end
        local accounts = {}
        for _, credential in ipairs(ctx.credentials:all()) do
          local account = account_of(credential.data)
          if account_id(account) ~= "" then
            accounts[#accounts + 1] = account
          end
        end
        for _, entry in ipairs(replace_accounts(ctx, accounts).accounts or {}) do
          if entry.failure ~= nil then
            ctx.log:warn("account not signed in", { reason = entry.failure.kind, detail = entry.failure.message })
          end
        end
      end,
    },
  },
})
