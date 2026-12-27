-- Claude models with an Anthropic API key or with your own Claude
-- subscription. The subscription runs the official Claude Code in a
-- container.
--
-- Two kinds of credentials serve the same models:
--   API key: the plugin calls the Messages API directly.
--   Subscription: the asterisk bridge
--   (github.com/TheSlopMachine/llm-router-asterisk-bridge) runs the official
--   Claude Code signed in with the account. The bridge keeps one live Claude
--   Code per conversation, so a continued conversation sends only its new
--   messages. Client tools reach Claude Code through a relay MCP server;
--   Claude Code has no tools of its own. The sign-in stays inside the
--   container: the router holds only the account slot name.
-- Credential data: { api_key } or { account, email }.
local plugin = require("plugin")
local ui = require("ui")
local errors = require("errors")
local text = require("text")
local anthropic = require("anthropic")
local bridge_client = require("theslopmachine/bridge-client")
local t = ui.t

plugin.manifest {
  id = "theslopmachine/claude",
  name = "Claude",
  version = "2.0.2",
  api = "3.0",
  description = "Claude models with an Anthropic API key or with your own Claude subscription. The subscription runs the official Claude Code in a container.",
  license = "MIT",
  homepage = "https://github.com/TheSlopMachine/llm-router-store",
  hosts = {
    "api.anthropic.com", "downloads.claude.ai", "claude.ai", "claude.com",
    "platform.claude.com", "console.anthropic.com",
  },
  icon = "https://claude.ai/favicon.ico",
  docker = {
    images = {
      bridge = "ghcr.io/theslopmachine/asterisk-claude:v0.5.0@sha256:111b42c8eaac628d141e2274ad23aefdf1b994d716433a18e943160bf8107efc",
    },
    limits = { memory = "3GiB", cpu = 2, pids = 1024, containers = 1 },
  },
  libraries = { ["theslopmachine/bridge-client"] = "^1.0" },
}

plugin.locales {
  en = {
    ["claude.api_key"] = "API key",
    ["claude.sign_in"] = "Subscription",
    ["claude.sign_in.subtitle"] = "Claude Code signs in with your account. The sign-in stays in its container.",
    ["claude.sign_in.own_use"] = "Use only your own subscription, for yourself. Do not give other people access to this provider.",
    ["claude.settings.credential_order"] = "Credential order",
    ["claude.settings.subscription_first"] = "Subscription first",
    ["claude.settings.api_key_first"] = "API key first",
    ["claude.meter.five_hour"] = "5-hour limit",
    ["claude.meter.seven_day"] = "Weekly limit",
    ["claude.meter.seven_day_opus"] = "Weekly Opus limit",
    ["claude.meter.seven_day_sonnet"] = "Weekly Sonnet limit",
  },
  ru = {
    ["claude.api_key"] = "API-ключ",
    ["claude.sign_in"] = "Подписка",
    ["claude.sign_in.subtitle"] = "Claude Code входит в ваш аккаунт. Вход остается в его контейнере.",
    ["claude.sign_in.own_use"] = "Используйте только свою подписку и только для себя. Не давайте другим людям доступ к этому провайдеру.",
    ["claude.settings.credential_order"] = "Порядок учетных записей",
    ["claude.settings.subscription_first"] = "Сначала подписка",
    ["claude.settings.api_key_first"] = "Сначала API-ключ",
    ["claude.meter.five_hour"] = "Лимит на 5 часов",
    ["claude.meter.seven_day"] = "Недельный лимит",
    ["claude.meter.seven_day_opus"] = "Недельный лимит Opus",
    ["claude.meter.seven_day_sonnet"] = "Недельный лимит Sonnet",
  },
}

local API_URL = "https://api.anthropic.com/v1"
local API_VERSION = "2023-06-01"
-- Claude Code release the bridge installs. Every flag the bridge passes
-- exists in this release.
local CLAUDE_CODE_VERSION = "2.1.296"
-- Reply budget when the client sets none.
local DEFAULT_MAX_TOKENS = 32000
local SLOT_PATTERN = "^[a-z0-9][a-z0-9%-]*$"

-- Claude Code reports a rejected window with its type and reset. The
-- utilization it sends is not verified yet, so the meters read only the
-- rejection.
local bridge = bridge_client.new {
  label = "subscription",
  image = "bridge",
  environment = { ASTERISK_CLAUDE_VERSION = CLAUDE_CODE_VERSION },
  billing = "subscription",
  meters = {
    five_hour = { meter = "five_hour", reads = { "rejected" } },
    seven_day = { meter = "seven_day", reads = { "rejected" } },
    seven_day_opus = { meter = "seven_day_opus", reads = { "rejected" }, group = "opus" },
    seven_day_sonnet = { meter = "seven_day_sonnet", reads = { "rejected" }, group = "sonnet" },
  },
}

local function is_subscription(credential)
  return type(credential.data.account) == "string"
end

-- The weekly windows of one model family bind to the models of that family.
local function meter_group(model)
  if model:find("opus", 1, true) then
    return "opus"
  end
  if model:find("sonnet", 1, true) then
    return "sonnet"
  end
  return nil
end

-- ---------------------------------------------------------------------------
-- Messages API
-- ---------------------------------------------------------------------------

-- Models that take only tool_choice auto.
local AUTO_ONLY_TOOL_CHOICE = { "^claude%-opus%-5%-5", "^claude%-sonnet%-5%-5", "^claude%-fable%-5%-[12]", "^claude%-mythos%-5%-[12]" }

local function forced_tool_choice_allowed(model)
  for _, pattern in ipairs(AUTO_ONLY_TOOL_CHOICE) do
    if model:match(pattern) then
      return false
    end
  end
  return true
end

-- Adaptive thinking and effort exist from the 4.6 models on.
local function supports_adaptive(model)
  return not (model:match("^claude%-3") or model:match("%-4%-5") or model:match("%-4%-1")
    or model:match("%-4$") or model:match("%-4%-0"))
end

local EFFORTS = { low = "low", medium = "medium", high = "high", xhigh = "xhigh", max = "max", minimal = "low", none = "low" }

-- The kit body with the Claude rules: adaptive thinking with an effort on
-- the newer models, structured output, and tool choice limits.
local function api_body(request)
  local body = anthropic.body(request)
  local model = request.model
  if request.max_tokens == nil and request.max_completion_tokens == nil then
    body.max_tokens = DEFAULT_MAX_TOKENS
  end
  if body.tool_choice ~= nil and body.tool_choice.type ~= "auto" and body.tool_choice.type ~= "none" and not forced_tool_choice_allowed(model) then
    body.tool_choice = nil
  end
  if request.parallel_tool_calls == false and body.tools ~= nil then
    body.tool_choice = body.tool_choice or { type = "auto" }
    if body.tool_choice.type ~= "none" then
      body.tool_choice.disable_parallel_tool_use = true
    end
  end
  local output_config = {}
  if supports_adaptive(model) then
    body.thinking = nil
    local effort = EFFORTS[request.reasoning_effort or ""]
    if effort ~= nil then
      output_config.effort = effort
      if request.reasoning_effort ~= "none" and request.reasoning_effort ~= "minimal" then
        body.thinking = { type = "adaptive", display = "summarized" }
      end
    end
  end
  local format = request.response_format
  if type(format) == "table" and format.type == "json_schema" and type(format.json_schema) == "table" then
    output_config.format = { type = "json_schema", schema = format.json_schema.schema or format.json_schema }
  end
  if next(output_config) ~= nil then
    body.output_config = output_config
  end
  -- The API rejects thinking together with a forced tool call.
  if body.tool_choice ~= nil and (body.tool_choice.type == "any" or body.tool_choice.type == "tool") then
    body.thinking = nil
  end
  return body
end

local function api_headers(credential)
  return { ["x-api-key"] = credential.data.api_key, ["anthropic-version"] = API_VERSION }
end

local function api_attempt(ctx, credentials, body, read)
  return ctx:attempt {
    credentials = credentials,
    cooldown = "model",
    policy = anthropic.policy,
    send = function(try)
      return try.http:post(API_URL .. "/messages", {
        headers = api_headers(try.credential),
        json = body,
        stream = body.stream == true,
        timeout = "15m",
      })
    end,
    read = read,
  }
end

local function api_chat(ctx, request, reply, credentials)
  api_attempt(ctx, credentials, api_body(request), function(response)
    anthropic.read(response, reply)
  end)
end

local ADAPTIVE_EFFORTS = { "max", "xhigh", "high", "medium", "low" }

local function api_card(entry)
  local card = {
    name = entry.id,
    display_name = entry.display_name,
    context_window = entry.max_input_tokens,
    max_output_tokens = entry.max_tokens,
    input_modalities = { "text", "image", "file" },
    parameters = { "tools", "tool_choice", "max_tokens", "temperature", "top_p", "stop", "response_format", "reasoning_effort" },
    meter_group = meter_group(entry.id),
  }
  if supports_adaptive(entry.id) then
    card.reasoning = { efforts = ADAPTIVE_EFFORTS, enabled_by_default = false }
  else
    card.reasoning = { efforts = { "high", "medium", "low" }, budget_tokens = true }
  end
  return card
end

local function api_models(ctx, credential)
  local response = ctx.http:get(API_URL .. "/models", { headers = api_headers(credential), query = { limit = "1000" }, timeout = "30s" })
  if not response.ok then
    error(errors.from_response(response))
  end
  local cards = {}
  for _, entry in ipairs(response:json().data or {}) do
    if type(entry.id) == "string" then
      cards[#cards + 1] = api_card(entry)
    end
  end
  return cards
end

-- ---------------------------------------------------------------------------
-- Routing
-- ---------------------------------------------------------------------------

-- The usable credentials in two groups, in the order the settings name.
local function groups(ctx, model)
  local subscriptions, api_keys = {}, {}
  for _, credential in ipairs(ctx.credentials:usable { model = model }) do
    if is_subscription(credential) then
      subscriptions[#subscriptions + 1] = credential
    else
      api_keys[#api_keys + 1] = credential
    end
  end
  local order = {
    { name = "subscription", credentials = subscriptions, chat = bridge.chat },
    { name = "api_key", credentials = api_keys, chat = api_chat },
  }
  if ctx.provider.settings.credential_order == "api_key_first" then
    order = { order[2], order[1] }
  end
  return order
end

-- Runs the groups in order. The next group runs only when nothing reached
-- the client.
local function chat(ctx, request, reply)
  local last = nil
  for _, group in ipairs(groups(ctx, request.model)) do
    if #group.credentials > 0 then
      local _, failure = errors.try(group.chat, ctx, request, reply, group.credentials)
      if not failure then
        return
      end
      if reply.started then
        error(failure)
      end
      ctx.log:info("credential group fails", { group = group.name, code = failure.code, detail = failure.message })
      last = failure
    end
  end
  error(last or errors.unavailable("no usable Claude credential"))
end

-- ---------------------------------------------------------------------------
-- Tests
-- ---------------------------------------------------------------------------

local function test_credential(ctx, credential)
  if is_subscription(credential) then
    return bridge.test_credential(ctx, credential)
  end
  local response = ctx.http:get(API_URL .. "/models", { headers = api_headers(credential), query = { limit = "1" }, timeout = "15s" })
  if response.ok then
    return "healthy"
  end
  if response.status == 401 or response.status == 403 then
    return "unhealthy", errors.from_response(response).message
  end
  if response.status == 429 then
    return "limited", errors.from_response(response).message, errors.from_response(response).retry_after
  end
  return "unknown", "status " .. tostring(response.status)
end

local function api_test_model(ctx, model, credentials)
  local collected = text.buffer()
  local last_usage = nil
  local probe = {
    text = function(_, value) collected:add(value) end,
    reasoning = function() end,
    tool_call = function() return 0 end,
    tool_arguments = function() end,
    annotation = function() end,
    usage = function(_, value) last_usage = value end,
    finish = function() end,
  }
  local body = api_body { model = model.name, messages = { { role = "user", content = "Reply with OK." } }, max_tokens = 16 }
  local _, failure = errors.try(api_attempt, ctx, credentials, body, function(response)
    anthropic.read(response, probe)
  end)
  if failure then
    if errors.is(failure, "rate_limit") or errors.is(failure, "payment_required") then
      return "limited", failure.message
    end
    if errors.is(failure, "model_not_found") or errors.is(failure, "invalid_request_error") then
      return "unhealthy", failure.message
    end
    return "unknown", failure.message
  end
  local answer = collected:result()
  if answer == "" then
    return "unhealthy", "the answer has no content", nil, last_usage
  end
  return "healthy", nil, text.truncate(answer, 60), last_usage
end

-- The groups in order: the first healthy answer wins, otherwise the last
-- group's result stands.
local function test_model(ctx, model)
  local status, message, sample, usage = "unknown", "no usable Claude credential", nil, nil
  for _, group in ipairs(groups(ctx, model.name)) do
    if #group.credentials > 0 then
      if group.name == "subscription" then
        status, message, sample, usage = bridge.test_model(ctx, model, group.credentials)
      else
        status, message, sample, usage = api_test_model(ctx, model, group.credentials)
      end
      if status == "healthy" then
        return status, message, sample, usage
      end
    end
  end
  return status, message, sample, usage
end

-- ---------------------------------------------------------------------------
-- Provider
-- ---------------------------------------------------------------------------

local credentials = bridge.credentials {
  method = "claude.sign_in",
  title = "claude.sign_in.subtitle",
  own_use = "claude.sign_in.own_use",
}
table.insert(credentials, ui.credential_form {
  id = "api_key",
  label = t"claude.api_key",
  ui.secret { bind = "api_key", label = t"claude.api_key", required = true },
})
credentials.validate = function(_, data)
  if data.account ~= nil then
    if type(data.account) ~= "string" or data.account:match(SLOT_PATTERN) == nil then
      error(errors.invalid_request("account must be a bridge account slot", { param = "account" }))
    end
    return { account = data.account, email = type(data.email) == "string" and data.email or "" }
  end
  local api_key = type(data.api_key) == "string" and data.api_key:match("^%s*(.-)%s*$") or ""
  if api_key == "" then
    error(errors.invalid_request("set the API key", { param = "api_key" }))
  end
  if api_key:sub(1, 7) ~= "sk-ant-" then
    error(errors.invalid_request("an Anthropic API key starts with sk-ant-", { param = "api_key" }))
  end
  return { api_key = api_key }
end
credentials.label = function(data)
  if type(data.account) == "string" then
    return data.email ~= "" and data.email or data.account
  end
  return nil
end

plugin.provider("claude", {
  credentials = credentials,

  settings = {
    view = ui.settings_form {
      ui.select {
        bind = "credential_order",
        label = t"claude.settings.credential_order",
        options = {
          { "subscription_first", t"claude.settings.subscription_first" },
          { "api_key_first", t"claude.settings.api_key_first" },
        },
      },
    },
    defaults = { credential_order = "subscription_first" },
    validate = function(_, values)
      if values.credential_order ~= "subscription_first" and values.credential_order ~= "api_key_first" then
        error(errors.invalid_request("unknown credential order", { param = "credential_order" }))
      end
      return values
    end,
  },

  -- API keys list models with their limits. Claude Code lists the models of
  -- the subscription with the effort levels each one takes.
  models_per_credential = true,
  models = function(ctx, credential)
    if is_subscription(credential) then
      local cards = bridge.models(ctx, credential)
      for _, card in ipairs(cards) do
        card.meter_group = meter_group(card.name)
      end
      return cards
    end
    return api_models(ctx, credential)
  end,

  meters = {
    five_hour = { title = t"claude.meter.five_hour", unit = "percent", scope = "credential", window = "5h" },
    seven_day = { title = t"claude.meter.seven_day", unit = "percent", scope = "credential", window = "7d" },
    seven_day_opus = { title = t"claude.meter.seven_day_opus", unit = "percent", scope = "group", window = "7d" },
    seven_day_sonnet = { title = t"claude.meter.seven_day_sonnet", unit = "percent", scope = "group", window = "7d" },
  },

  chat = chat,
  test_credential = test_credential,
  test_model = test_model,

  jobs = {
    bridge = bridge.keep_running(),
  },
})
