-- Cerebras Inference: fast chat, reasoning, tools, structured outputs, vision.
local plugin = require("plugin")
local ui = require("ui")
local errors = require("errors")
local attempt = require("attempt")
local openai = require("openai")
local t = ui.t

local ICON = "https://cdn.sanity.io/images/e4qjo92p/production/e7a55ae5ab7e2c4fdfd4e66a51f628d1f2f44207-967x967.png?w=128&h=128&fit=max&auto=format"

plugin.manifest {
  id = "theslopmachine/cerebras",
  name = "Cerebras",
  version = "3.0.0",
  api = "3.0",
  description = "Fast cloud model inference.",
  hosts = { "api.cerebras.ai" },
  icon = ICON,
}

plugin.locales {
  en = {
    ["cerebras.subtitle"] = "Get your API key from the Cerebras Cloud console.",
    ["cerebras.open_console"] = "Open Cerebras Cloud",
    ["cerebras.api_key"] = "API key",
  },
  ru = {
    ["cerebras.subtitle"] = "Получите API-ключ в консоли Cerebras Cloud.",
    ["cerebras.open_console"] = "Открыть Cerebras Cloud",
    ["cerebras.api_key"] = "API-ключ",
  },
}

local BASE_URL = "https://api.cerebras.ai/v1"
-- Keyless catalog with context, output cap, capabilities and parameters.
local PUBLIC_MODELS_URL = "https://api.cerebras.ai/public/v1/models"

-- Cerebras limits bind to the organization and the model, so a 429 cools
-- the key for that model only. A daily limit is the "requests" meter.
local function rate_limited(response, try)
  local message = errors.from_response(response).message
  local wait = tonumber(response:header("retry-after")) or openai.wait(response)
  if string.lower(message):find("day", 1, true) then
    try:observe("requests", { exhausted = true, resets_in = wait })
    return try:next_credential { reason = "daily requests spent", error = errors.quota(message, { retry_after = wait }) }
  end
  wait = wait or 60
  return try:cool(wait, { reason = "rate limited", error = errors.rate_limit(message, { retry_after = wait }) })
end

local POLICY = attempt.policy {
  -- The account ran out of credit: topping up needs a person.
  [402] = function(response, try)
    return try:cool(nil, { scope = "credential", reason = "credit exhausted", error = errors.payment("Cerebras key has no credit left: " .. errors.from_response(response).message) })
  end,
  [429] = rate_limited,
}

-- Router efforts onto Cerebras reasoning_effort (checked live 2026-11-12):
-- gpt-oss takes high, medium, low and always reasons; qwen-3 adds none and
-- defaults to high.
local function reasoning_of(model)
  local lower = string.lower(model)
  if lower:find("gpt%-oss") then
    return { efforts = { "high", "medium", "low" }, default_effort = "medium", enabled_by_default = true, mandatory = true }
  end
  if lower:find("^qwen%-3") then
    return { efforts = { "high", "medium", "low", "none" }, default_effort = "high", enabled_by_default = true }
  end
  return nil
end

-- Cerebras rejects every property it does not know, so the body keeps
-- known fields only. Earlier chain-of-thought goes back as `reasoning`.
local PASS_FIELDS = {
  "model", "stream", "stream_options", "tools", "tool_choice", "parallel_tool_calls", "max_completion_tokens",
  "temperature", "top_p", "n", "stop", "seed", "frequency_penalty", "presence_penalty",
  "logprobs", "top_logprobs", "response_format", "user", "prompt_cache_key", "reasoning_effort",
}
local MESSAGE_FIELDS = { "role", "content", "name", "tool_calls", "tool_call_id" }

local function cerebras_body(body, request, ctx)
  local reasoning = reasoning_of(request.model)
  if request.reasoning_effort ~= nil and reasoning then
    local supported = false
    for _, level in ipairs(reasoning.efforts) do
      if level == request.reasoning_effort then supported = true end
    end
    if not supported then
      error(errors.invalid_request("reasoning_effort " .. request.reasoning_effort .. " is not supported by model " .. request.model
        .. "; supported: " .. table.concat(reasoning.efforts, ", "), { param = "reasoning_effort" }))
    end
  end
  local out = {}
  for _, field in ipairs(PASS_FIELDS) do out[field] = body[field] end
  if out.prompt_cache_key == nil and ctx.session and ctx.session.id then
    out.prompt_cache_key = ctx.session.id
  end
  local messages = {}
  for index, message in ipairs(request.messages) do
    local copy = {}
    for _, field in ipairs(MESSAGE_FIELDS) do copy[field] = message[field] end
    if message.role == "assistant" and type(message.reasoning_content) == "string" and message.reasoning_content ~= "" then
      copy.reasoning = message.reasoning_content
    end
    messages[index] = copy
  end
  out.messages = messages
  return out
end

local SAMPLING = { "temperature", "top_p", "seed", "stop", "max_completion_tokens", "logprobs", "top_logprobs", "frequency_penalty", "presence_penalty" }

local function card_of(id, meta)
  meta = meta or {}
  local capabilities = type(meta.capabilities) == "table" and meta.capabilities or {}
  local limits = type(meta.limits) == "table" and meta.limits or {}
  local sampling = type(meta.supported_parameters) == "table" and meta.supported_parameters or {}
  local parameters = {}
  for _, name in ipairs(SAMPLING) do
    if sampling[name] == true then parameters[#parameters + 1] = name end
  end
  if capabilities.tools == true or capabilities.function_calling == true then
    parameters[#parameters + 1] = "tools"
    parameters[#parameters + 1] = "tool_choice"
  end
  if capabilities.parallel_tool_calls == true then parameters[#parameters + 1] = "parallel_tool_calls" end
  if capabilities.response_format == true or capabilities.json_mode == true then parameters[#parameters + 1] = "response_format" end
  if capabilities.structured_outputs == true then parameters[#parameters + 1] = "structured_outputs" end
  local card = {
    name = id,
    display_name = (type(meta.name) == "string" and meta.name ~= "") and meta.name or id,
    description = type(meta.description) == "string" and meta.description or nil,
    parameters = parameters,
    input_modalities = capabilities.vision == true and { "text", "image" } or { "text" },
    output_modalities = { "text" },
  }
  if tonumber(limits.max_context_length) then card.context_window = math.floor(limits.max_context_length) end
  if tonumber(limits.max_completion_tokens) then card.max_output_tokens = math.floor(limits.max_completion_tokens) end
  if capabilities.reasoning == true or reasoning_of(id) then
    card.reasoning = reasoning_of(id) or { efforts = {} }
  end
  return card
end

-- The keyed /v1/models says which models a key may use (ids only); the
-- keyless public catalog describes them. A model the public catalog does
-- not describe is still listed.
local function list_models(ctx)
  local credential = ctx.credentials:usable()[1]
  if credential == nil then return {} end
  local response = ctx.http:get(BASE_URL .. "/models", { bearer = credential.data.api_key, timeout = "20s" })
  if not response.ok then error(errors.from_response(response)) end
  local described = {}
  local public = errors.try(function() return ctx.http:get(PUBLIC_MODELS_URL, { timeout = "20s" }) end)
  if public and public.ok then
    for _, entry in ipairs(public:json().data or {}) do
      if type(entry) == "table" and type(entry.id) == "string" then described[entry.id] = entry end
    end
  else
    ctx.log:warn("public catalog unavailable", { status = public and public.status or nil })
  end
  local cards = {}
  for _, entry in ipairs(response:json().data or {}) do
    if type(entry.id) == "string" then cards[#cards + 1] = card_of(entry.id, described[entry.id]) end
  end
  table.sort(cards, function(left, right) return left.name < right.name end)
  return cards
end

local cerebras = openai.provider {
  proxy = {},
  base_url = BASE_URL,
  cooldown = "model",
  policy = POLICY,
  rate_limit_meters = true,
  request = cerebras_body,
  models = false,

  credentials = {
    ui.credential_form { id = "api_key", label = t"cerebras.api_key",
      ui.text(t"cerebras.subtitle"),
      ui.link { t"cerebras.open_console", url = "https://cloud.cerebras.ai/platform" },
      ui.secret { bind = "api_key", label = t"cerebras.api_key", required = true } },
    validate = function(ctx, data)
      local key = type(data.api_key) == "string" and data.api_key:match("^%s*(.-)%s*$") or ""
      if #key < 20 then error(errors.invalid_request("api_key: minimum 20 characters", { param = "api_key" })) end
      if key:find("%s") then error(errors.invalid_request("api_key must not contain whitespace", { param = "api_key" })) end
      return { api_key = key }
    end,
  },
}
-- The keyed listing has ids only; the public catalog describes them.
cerebras.models = list_models
plugin.provider("cerebras", cerebras)
