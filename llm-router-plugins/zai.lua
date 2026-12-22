-- (beta) Z.ai (Zhipu GLM, international platform): chat, thinking switch,
-- tools, vision. GLM Flash models are free.
local plugin = require("plugin")
local ui = require("ui")
local errors = require("errors")
local attempt = require("attempt")
local openai = require("openai")
local t = ui.t

local ICON = "https://z-cdn.chatglm.cn/z-ai/static/logo.svg"

plugin.manifest {
  id = "theslopmachine/z-ai",
  name = "Z.ai",
  version = "2.0.0",
  api = "3.0",
  description = "(beta) Z.ai (Zhipu GLM, international platform): chat, thinking switch, tools, vision; GLM Flash models are free",
  hosts = { "api.z.ai" },
  icon = ICON,
}

plugin.locales {
  en = {
    ["zai.subtitle"] = "Create an API key on the Z.ai platform. GLM Flash models are free.",
    ["zai.open_console"] = "Open Z.ai API keys",
    ["zai.api_key"] = "API key",
    ["zai.meter.usage"] = "Usage limit",
  },
  ru = {
    ["zai.subtitle"] = "Создайте API-ключ на платформе Z.ai. Модели GLM Flash бесплатны.",
    ["zai.open_console"] = "Открыть ключи Z.ai",
    ["zai.api_key"] = "API-ключ",
    ["zai.meter.usage"] = "Лимит использования",
  },
}

local BASE_URL = "https://api.z.ai/api/paas/v4"
-- A key without balance or access for one model stays out of that model.
local MODEL_ACCESS_COOLDOWN = "1h"

-- Z.ai business codes (seen live unless marked): 1000 auth failed, 1211
-- unknown model, 1214 bad input, 1210 bad parameter, 1305 overloaded (sent
-- with HTTP 429, but it is the backend's load, not the key's limit).
-- Documented: 1113 no balance, 1220 no access to the model, 1308/1310
-- usage quota.
local CODE_UNKNOWN_MODEL = { ["1211"] = true, ["1212"] = true }
local CODE_NO_BALANCE = { ["1113"] = true, ["1112"] = true, ["1309"] = true }
local CODE_NO_ACCESS = { ["1220"] = true, ["1221"] = true, ["1222"] = true }
local CODE_QUOTA = { ["1308"] = true, ["1310"] = true, ["1304"] = true }
local CODE_AUTH = { ["1000"] = true, ["1001"] = true, ["1002"] = true, ["1003"] = true, ["1004"] = true }

-- Z.ai errors: {"error": {"code": "1305", "message": "..."}} with a string
-- code; the legacy flat {"code": 1305, "message": "..."} is read too.
local function business_code(response)
  local parsed = errors.try(function() return response:json() end)
  if type(parsed) ~= "table" then return nil end
  local code = type(parsed.error) == "table" and parsed.error.code or parsed.code
  if code == nil then return nil end
  return tostring(code)
end

local function classify(response, try)
  local status = response.status
  local code = business_code(response)
  local message = errors.from_response(response).message
  if status == 401 or (code and CODE_AUTH[code]) then
    return try:reject("Z.ai rejected the key: " .. message)
  end
  if code and CODE_UNKNOWN_MODEL[code] then
    return try:fail(errors.model_not_found("Z.ai: " .. message))
  end
  local lowered = string.lower(message)
  if (code and CODE_NO_BALANCE[code]) or status == 402 or lowered:find("insufficient balance", 1, true)
      or lowered:find("no resource package", 1, true) then
    return try:cool(MODEL_ACCESS_COOLDOWN, { reason = "no balance for model", error = errors.payment("Z.ai key has no balance or package for this model: " .. message) })
  end
  if (code and CODE_NO_ACCESS[code]) or (status == 403 and code ~= nil) then
    return try:cool(MODEL_ACCESS_COOLDOWN, { reason = "no access to model", error = errors.permission("Z.ai key has no access to this model: " .. message) })
  end
  if status == 403 then
    return try:next_proxy { reason = "access denied" }
  end
  if code == "1305" then
    -- Overload is the backend's: other keys would hit the same wall.
    return try:fail(errors.overloaded("Z.ai is overloaded: " .. message, { retry_after = "5s" }))
  end
  if status == 429 then
    local wait = tonumber(response:header("retry-after")) or 60
    if code and CODE_QUOTA[code] then
      try:observe("usage", { exhausted = true, resets_in = tonumber(response:header("retry-after")) })
      return try:cool(wait, { reason = "usage quota", error = errors.quota(message, { retry_after = wait }) })
    end
    return try:cool(wait, { reason = "rate limited", error = errors.rate_limit(message, { retry_after = wait }) })
  end
  if status == 503 then
    return try:fail(errors.overloaded(message, { retry_after = tonumber(response:header("retry-after")) or 5 }))
  end
  if status >= 500 then
    return try:upstream_fault(errors.from_response(response))
  end
  return try:fail(errors.from_response(response))
end

local POLICY = attempt.policy {
  [400] = classify, [401] = classify, [402] = classify, [403] = classify, [404] = classify,
  [413] = classify, [422] = classify, [429] = classify, [503] = classify, ["4xx"] = classify,
}

-- Z.ai has a thinking switch, not an effort scale (checked live
-- 2026-11-12): max turns thinking on, none turns it off. Without a setting
-- the model default applies, which thinks.
local THINKING = { max = "enabled", none = "disabled" }

-- Z.ai validates the fields it knows (temperature range, stop count), so the
-- body keeps the documented fields only.
local MESSAGE_FIELDS = { "role", "content", "name", "tool_calls", "tool_call_id" }

-- Vision models take no response_format (docs: text models only).
local function is_vision_only(model)
  local lower = string.lower(model)
  return lower:find("^glm%-%d+%.?%d*v") ~= nil or (lower:find("flash", 1, true) ~= nil and lower:find("^glm%-5") ~= nil)
end

local function zai_body(body, request)
  local out = {
    model = body.model, stream = body.stream, tools = body.tools, tool_choice = body.tool_choice,
    temperature = body.temperature, top_p = body.top_p, response_format = body.response_format,
    max_tokens = body.max_tokens,
  }
  if is_vision_only(request.model) then out.response_format = nil end
  if type(request.stop) == "string" then out.stop = { request.stop } elseif type(request.stop) == "table" then out.stop = request.stop end
  if type(request.user) == "string" and #request.user >= 6 and #request.user <= 128 then out.user_id = request.user end
  if request.reasoning_effort ~= nil then
    local thinking = THINKING[request.reasoning_effort]
    if thinking == nil then
      error(errors.invalid_request("reasoning_effort " .. request.reasoning_effort .. " is not supported by model "
        .. request.model .. "; supported: max, none", { param = "reasoning_effort" }))
    end
    out.thinking = { type = thinking }
  end
  local messages = {}
  for index, message in ipairs(request.messages) do
    local copy = {}
    for _, field in ipairs(MESSAGE_FIELDS) do copy[field] = message[field] end
    messages[index] = copy
  end
  out.messages = messages
  return out
end

-- GET /models lists only the models a key may call on the paid tiers, with
-- no metadata; the free Flash models are missing. They are added when a
-- zero-cost probe (an empty prompt, no generation) shows the model exists.
-- Limits below are the ones in docs.z.ai.
local FREE_MODELS = { "glm-4.7-flash", "glm-4.5-flash", "glm-4.6v-flash" }
local FREE = {}
for _, id in ipairs(FREE_MODELS) do FREE[id] = true end

local SPECS = {
  ["glm-4.7-flash"] = { context = 200000, output = 131072 },
  ["glm-4.7"] = { context = 200000, output = 131072 },
  ["glm-4.6"] = { context = 200000, output = 131072 },
  ["glm-4.5-flash"] = { context = 128000, output = 98304 },
  ["glm-4.5"] = { context = 128000, output = 98304 },
  ["glm-4.5-air"] = { context = 128000, output = 98304 },
  ["glm-4.6v-flash"] = { context = 128000, vision = true },
  ["glm-5.3-flash"] = { vision = true },
  ["glm-5.3-flashx"] = { vision = true },
  ["glm-5.3-flashx-legal"] = { vision = true },
}

local function card_of(id)
  local spec = SPECS[id] or {}
  local parameters = { "temperature", "top_p", "max_tokens", "stop", "tools", "tool_choice" }
  if not is_vision_only(id) then parameters[#parameters + 1] = "response_format" end
  return {
    name = id,
    context_window = spec.context,
    max_output_tokens = spec.output,
    input_modalities = spec.vision and { "text", "image" } or { "text" },
    parameters = parameters,
    reasoning = { efforts = { "max", "none" }, enabled_by_default = true },
    pricing = FREE[id] and { input = 0, output = 0 } or nil,
  }
end

-- Zero-cost existence probe: an empty prompt fails validation after the
-- model lookup. Returns true, false or nil (inconclusive).
local function model_exists(ctx, key, model)
  local response = errors.try(function()
    return ctx.http:post(BASE_URL .. "/chat/completions", {
      bearer = key, json = { model = model, messages = { { role = "user", content = "" } } }, timeout = "15s",
    })
  end)
  if response == nil then return nil end
  local code = business_code(response)
  if code and CODE_UNKNOWN_MODEL[code] then return false end
  -- 1305 (overloaded) and 1302 (rate limit) also come after the lookup.
  if code == "1213" or code == "1214" or code == "1305" or code == "1302" then return true end
  return nil
end

local function list_models(ctx)
  local credential = ctx.credentials:usable()[1]
  if credential == nil then return {} end
  local response = ctx.http:get(BASE_URL .. "/models", { bearer = credential.data.api_key, timeout = "20s" })
  if not response.ok then error(errors.from_response(response)) end
  local seen, ids = {}, {}
  for _, entry in ipairs(response:json().data or {}) do
    if type(entry.id) == "string" and not seen[entry.id] then
      seen[entry.id] = true
      ids[#ids + 1] = entry.id
    end
  end
  for _, id in ipairs(FREE_MODELS) do
    if not seen[id] and model_exists(ctx, credential.data.api_key, id) == true then
      seen[id] = true
      ids[#ids + 1] = id
    end
  end
  table.sort(ids)
  local cards = {}
  for _, id in ipairs(ids) do cards[#cards + 1] = card_of(id) end
  return cards
end

-- Zero generation spend: an empty prompt tells a missing model from an
-- existing one. Balance for a paid model shows only at generation.
local function test_model(ctx, model)
  if model.family ~= "chat" then return "unknown", "no probe for " .. tostring(model.family) end
  local tried, missing = 0, 0
  for _, credential in ipairs(ctx.credentials:usable()) do
    tried = tried + 1
    local exists = model_exists(ctx, credential.data.api_key, model.name)
    if exists == true then return "healthy", nil, "ok" end
    if exists == false then missing = missing + 1 end
  end
  if tried > 0 and missing == tried then return "unhealthy", "model not found upstream" end
  return "unknown", "Z.ai gave no verdict on the model"
end

local zai = openai.provider {
  base_url = BASE_URL,
  cooldown = "model",
  policy = POLICY,
  max_tokens_field = "max_tokens",
  request = zai_body,
  models = false,
  test_model = test_model,

  -- Z.ai names a spent usage limit, but no numbers.
  meters = {
    usage = { title = t"zai.meter.usage", unit = "percent", scope = "credential_model", window = "none" },
  },

  credentials = {
    ui.credential_form { id = "api_key", label = t"zai.api_key",
      ui.text(t"zai.subtitle"),
      ui.link { t"zai.open_console", url = "https://z.ai/manage-apikey/apikey-list" },
      ui.secret { bind = "api_key", label = t"zai.api_key", required = true } },
    validate = function(ctx, data)
      local key = type(data.api_key) == "string" and data.api_key:match("^%s*(.-)%s*$") or ""
      if #key < 10 then error(errors.invalid_request("api_key: minimum 10 characters", { param = "api_key" })) end
      if key:find("%s") then error(errors.invalid_request("api_key must not contain whitespace", { param = "api_key" })) end
      return { api_key = key }
    end,
    -- Keys pay from a prepaid balance that no API reports.
    billing = "prepaid",
  },
}
-- The keyed listing has no metadata and leaves out the free models.
zai.models = list_models
plugin.provider("zai", zai)
