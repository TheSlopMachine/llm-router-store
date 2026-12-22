-- (beta) Alibaba Cloud Model Studio (DashScope, OpenAI-compatible mode):
-- Qwen, DeepSeek, GLM and Kimi chat with thinking control, tools, image
-- input, embeddings.
local plugin = require("plugin")
local ui = require("ui")
local errors = require("errors")
local attempt = require("attempt")
local openai = require("openai")
local t = ui.t

local ICON = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAACAAAAAgBAMAAACBVGfHAAAACXBIWXMAAAsSAAALEgHS3X78AAAAKlBMVEVHcEz/agD/agD/agD/agD/agD/agD/agD/agD/agD/agD/agD/agD/agBkDl66AAAADXRSTlMAQIDgkKBgULDwENAgShlO4gAAAHxJREFUKM9jYKAPqL4LBAIMDIwgejsDAyuIvgKS8QWxAhhygeTNAJAA61wg8xqD7d27JgUQzezOd+9eZgAJwgFQOVCgASHAARZYgBDgAgsguwEmIKQEBIpIArogJ1zCJ3BQEAhkkARQDcWwFsNhaE7H8ByG9zECCCMI6QIA4hd1i6STk2oAAAAASUVORK5CYII="

plugin.manifest {
  id = "theslopmachine/alibaba-model-studio",
  name = "Alibaba Model Studio",
  version = "2.0.0",
  api = "3.0",
  description = "(beta) Alibaba Cloud Model Studio (DashScope, OpenAI-compatible mode): Qwen, DeepSeek, GLM and Kimi chat with thinking control, tools, image input, embeddings",
  hosts = { "dashscope-intl.aliyuncs.com", "dashscope.aliyuncs.com" },
  icon = ICON,
}

plugin.locales {
  en = {
    ["alibaba.subtitle"] = "Create an API key in Model Studio. Keys, models and quotas belong to one region.",
    ["alibaba.open_console"] = "Open Model Studio",
    ["alibaba.api_key"] = "API key",
    ["alibaba.region"] = "Region",
    ["alibaba.region.singapore"] = "Singapore (international)",
    ["alibaba.region.beijing"] = "China (Beijing)",
    ["alibaba.meter.free_quota"] = "Free quota",
  },
  ru = {
    ["alibaba.subtitle"] = "Создайте API-ключ в Model Studio. Ключи, модели и квоты привязаны к одному региону.",
    ["alibaba.open_console"] = "Открыть Model Studio",
    ["alibaba.api_key"] = "API-ключ",
    ["alibaba.region"] = "Регион",
    ["alibaba.region.singapore"] = "Сингапур (международный)",
    ["alibaba.region.beijing"] = "Китай (Пекин)",
    ["alibaba.meter.free_quota"] = "Бесплатная квота",
  },
}

-- Keys, model lists and quotas belong to a region, and every region has its
-- own host, so the host comes from the credential's region. The shared
-- DashScope hosts serve the same key as the workspace hosts, which hosts
-- cannot list. Only Singapore was exercised against a live key; Beijing is
-- the same API on the China-site host.
local REGIONS = {
  singapore = "https://dashscope-intl.aliyuncs.com",
  beijing = "https://dashscope.aliyuncs.com",
}
local DEFAULT_REGION = "singapore"

local function host_of(credential)
  local region = credential and credential.data.region or DEFAULT_REGION
  return REGIONS[region] or REGIONS[DEFAULT_REGION]
end

local function base_of(credential)
  return host_of(credential) .. "/compatible-mode/v1"
end

local function contains(text, ...)
  local lower = string.lower(tostring(text or ""))
  for _, needle in ipairs({ ... }) do
    if lower:find(needle, 1, true) then return true end
  end
  return false
end

-- Two error shapes: {error = {message, code}} and the flat {code, message}.
local function upstream_code(response)
  local parsed = errors.try(function() return response:json() end)
  if type(parsed) ~= "table" then return "" end
  local code = type(parsed.error) == "table" and parsed.error.code or parsed.code
  return type(code) == "string" and code or ""
end

-- Rate limits, free-tier quotas and model activation are per model, so a
-- failure cools the key for that model only. Arrears close every model.
local function classify(response, try)
  local status = response.status
  local code = upstream_code(response)
  local message = errors.from_response(response).message
  if status == 401 then
    return try:reject("Alibaba Model Studio rejected the key: " .. message)
  end
  local refused = status == 400 or status == 403 or status == 429
  if status == 402 or ((status == 400 or status == 403) and (contains(code, "arrearage") or contains(message, "good standing", "overdue", "arrear"))) then
    -- Arrears close every model until a person tops up.
    try.credential:park("1d", { reason = "account in arrears" })
    return try:next_credential { reason = "account in arrears", error = errors.payment("Alibaba Model Studio key has no credit left: " .. message) }
  end
  if refused and (contains(code, "freetier") or contains(message, "free tier", "free quota")) then
    try:observe("free_quota", { exhausted = true })
    return try:cool("1d", { reason = "free quota spent", error = errors.quota("Alibaba Model Studio key has used up the free quota of this model: " .. message, { retry_after = "1d" }) })
  end
  if (status == 400 or status == 403) and (contains(code, "accessdenied", "access_denied", "unpurchased", "notactivated")
      or contains(message, "not activated", "access denied", "no permission", "not authorized", "do not have access")) then
    return try:cool("1h", { reason = "model access denied", error = errors.permission("Alibaba Model Studio key has no access to this model: " .. message) })
  end
  if status == 403 then
    return try:next_proxy { reason = "access denied" }
  end
  if status == 429 then
    if code == "insufficient_quota" then
      return try:cool("1d", { reason = "quota spent", error = errors.quota(message, { retry_after = "1d" }) })
    end
    local wait = tonumber(response:header("retry-after")) or 60
    return try:cool(wait, { reason = "rate limited", error = errors.rate_limit(message, { retry_after = wait }) })
  end
  return try:fail(errors.from_response(response))
end

local POLICY = attempt.policy {
  [400] = classify, [401] = classify, [402] = classify, [403] = classify, [429] = classify,
}

-- Qwen thinking is not one knob. Checked live 2026-11-12:
--   effort models (qwen3.8-*): reasoning_effort none..max is honoured; it
--     cannot be combined with thinking_budget.
--   switch models (qwen3.5-3.7, qwen-plus/flash, qwen3-vl-plus,
--     deepseek-v4, glm-5.x, kimi): enable_thinking true or false, plus
--     thinking_budget except on Kimi. Only max (on) and none (off) apply.
--   forced models: thinking cannot be turned off.
-- max_tokens bounds the answer only; thinking tokens come on top.
local FORCED = {
  ["glm-5.3"] = true, ["glm-5.3-prime"] = true, ["kimi-k2.7-code"] = true,
  ["qwen3.8-2.4t-a95b"] = true, ["qwen3.7-max-preview"] = true, ["qwen3.7-max-2026-05-17"] = true,
}

local function bare_name(model)
  return (string.lower(model):gsub("^.*/", ""))
end

-- { effort, can_off, budget, default_on } or nil for a model without
-- thinking. has_capability is what the listing says, nil at request time.
local function thinking_of(model, has_capability)
  local name = bare_name(model)
  if name:find("character", 1, true) then return nil end
  local forced = FORCED[name] == true
  local effort = name:find("^qwen3%.8%-") ~= nil
  if name:find("omni", 1, true) and not effort and not has_capability then return nil end
  local switch = name:find("^qwen3%.[5-9]") ~= nil or name:find("^deepseek%-v4") ~= nil
    or name:find("^glm%-5%.") ~= nil or name:find("^kimi%-k") ~= nil
  local known = effort or forced or switch
  local by_list = name:find("^qwen%-plus") ~= nil or name:find("^qwen%-flash") ~= nil or name:find("^qwen3%-vl%-plus") ~= nil
  if by_list and has_capability ~= false then known = true end
  if not known and not has_capability then return nil end
  return { effort = effort, can_off = not forced, budget = known and name:find("^kimi") == nil, default_on = forced or switch }
end

local function efforts_of(thinking)
  local list = thinking.effort and { "max", "high", "medium", "low" } or { "max" }
  if thinking.can_off then list[#list + 1] = "none" end
  return list
end

local function reasoning_card(thinking)
  local card = {
    efforts = efforts_of(thinking),
    enabled_by_default = thinking.default_on,
    mandatory = not thinking.can_off,
    budget_tokens = thinking.budget,
  }
  if not thinking.effort then card.default_effort = thinking.default_on and "max" or "none" end
  return card
end

-- DashScope explicit caching pins prefixes with ephemeral markers (up to
-- four). Without client markers, the system turn and the last assistant
-- turn are marked.
local function mark(message)
  if type(message.content) == "string" and message.content ~= "" then
    message.content = { { type = "text", text = message.content, cache_control = { type = "ephemeral" } } }
  elseif type(message.content) == "table" and #message.content > 0 then
    local last = message.content[#message.content]
    if type(last) == "table" and (last.type == "text" or last.type == nil) then
      local parts = {}
      for index, part in ipairs(message.content) do parts[index] = part end
      local copy = {}
      for key, value in pairs(last) do copy[key] = value end
      copy.cache_control = { type = "ephemeral" }
      parts[#parts] = copy
      message.content = parts
    end
  end
end

local function mark_cache(messages)
  for _, message in ipairs(messages) do
    if type(message.content) == "table" then
      for _, part in ipairs(message.content) do
        if type(part) == "table" and part.cache_control ~= nil then return end
      end
    end
  end
  if #messages < 2 then return end
  if messages[1].role == "system" or messages[1].role == "developer" then mark(messages[1]) end
  for index = #messages, 2, -1 do
    if messages[index].role == "assistant" then
      mark(messages[index])
      return
    end
  end
end

-- The upstream ignores unknown fields, but a list keeps the contract plain.
-- max_completion_tokens does not cap the answer there (checked), so the
-- limit goes out as max_tokens.
local PASS_FIELDS = {
  "model", "stream", "stream_options", "tools", "tool_choice", "parallel_tool_calls", "temperature", "top_p",
  "n", "stop", "seed", "presence_penalty", "logprobs", "top_logprobs", "response_format", "max_tokens",
}
local MESSAGE_FIELDS = { "role", "content", "name", "tool_calls", "tool_call_id", "reasoning_content" }

local function alibaba_body(body, request)
  local out = {}
  for _, field in ipairs(PASS_FIELDS) do out[field] = body[field] end
  local messages = {}
  for index, message in ipairs(request.messages) do
    local copy = {}
    for _, field in ipairs(MESSAGE_FIELDS) do copy[field] = message[field] end
    messages[index] = copy
  end
  mark_cache(messages)
  out.messages = messages
  local effort = request.reasoning_effort
  local thinking = thinking_of(request.model, nil)
  if thinking == nil then
    if effort ~= nil and effort ~= "none" then
      error(errors.invalid_request("reasoning_effort " .. effort .. " is not supported by model " .. request.model .. "; supported: none", { param = "reasoning_effort" }))
    end
    return out
  end
  if effort ~= nil then
    local supported = false
    for _, level in ipairs(efforts_of(thinking)) do
      if level == effort then supported = true end
    end
    if not supported then
      error(errors.invalid_request("reasoning_effort " .. effort .. " is not supported by model " .. request.model
        .. "; supported: " .. table.concat(efforts_of(thinking), ", "), { param = "reasoning_effort" }))
    end
    if thinking.effort then
      out.reasoning_effort = effort
    else
      out.enable_thinking = effort ~= "none"
    end
  end
  return out
end

local function set_of(list)
  local set = {}
  for _, value in ipairs(type(list) == "table" and list or {}) do
    if type(value) == "string" then set[value] = true end
  end
  return set
end

-- A card for a chat or embedding model; nil for images, speech, realtime
-- and other families the plugin does not serve.
local function card_of(id, meta)
  local capabilities = set_of(meta.capabilities)
  local features = set_of(meta.features)
  local info = type(meta.model_info) == "table" and meta.model_info or {}
  local modal = type(meta.inference_metadata) == "table" and meta.inference_metadata or {}
  local card = {
    name = id,
    display_name = (type(meta.name) == "string" and meta.name ~= "") and meta.name or id,
    description = type(meta.description) == "string" and meta.description:sub(1, 400) or nil,
    context_window = tonumber(info.context_window) and math.floor(info.context_window) or nil,
    max_output_tokens = tonumber(info.max_output_tokens) and math.floor(info.max_output_tokens) or nil,
  }
  if capabilities.TR then
    card.serves = { "embeddings" }
    card.parameters = { "dimensions" }
    return card
  end
  if not (capabilities.TG or capabilities.VU or capabilities["Multimodal-Omni"]) then return nil end
  local parameters = { "temperature", "top_p", "max_tokens", "stop", "seed", "presence_penalty" }
  if features["function-calling"] then
    parameters[#parameters + 1] = "tools"
    parameters[#parameters + 1] = "tool_choice"
    parameters[#parameters + 1] = "parallel_tool_calls"
  end
  if features["structured-outputs"] then parameters[#parameters + 1] = "response_format" end
  card.parameters = parameters
  local thinking = thinking_of(id, capabilities.Reasoning == true)
  if thinking then card.reasoning = reasoning_card(thinking) end
  -- Audio and video input of the omni models is not wired up: image only.
  card.input_modalities = set_of(modal.request_modality).Image and { "text", "image" } or { "text" }
  return card
end

-- The keyed compatible-mode listing says which models the key may use (ids
-- only); DashScope's /api/v1/models describes them. A listed id without a
-- description is skipped: nothing says what it is.
local function list_models(ctx, credential)
  local key = credential.data.api_key
  local listed = ctx.http:get(base_of(credential) .. "/models", { bearer = key, timeout = "20s" })
  if not listed.ok then error(errors.from_response(listed)) end
  local described = {}
  for page = 1, 6 do
    local response = ctx.http:get(host_of(credential) .. "/api/v1/models", {
      bearer = key, query = { page_size = 100, page_no = page }, timeout = "20s",
    })
    if not response.ok then
      ctx.log:warn("model catalog unavailable", { status = response.status })
      break
    end
    local body = response:json()
    local models = type(body.output) == "table" and body.output.models or nil
    if type(models) ~= "table" or #models == 0 then break end
    for _, entry in ipairs(models) do
      if type(entry.model) == "string" then described[entry.model] = entry end
    end
    if #models < 100 then break end
  end
  local cards = {}
  for _, entry in ipairs(listed:json().data or {}) do
    if type(entry.id) == "string" and described[entry.id] then
      local card = card_of(entry.id, described[entry.id])
      if card then cards[#cards + 1] = card end
    end
  end
  table.sort(cards, function(left, right) return left.name < right.name end)
  return cards
end

local function test_model(ctx, model)
  if model.family ~= "chat" and model.family ~= "embeddings" then
    return "unknown", "no probe for " .. tostring(model.family)
  end
  local unknown = nil
  for _, credential in ipairs(ctx.credentials:usable()) do
    local response = ctx.http:get(base_of(credential) .. "/models/" .. model.name, { bearer = credential.data.api_key, timeout = "15s" })
    if response.ok then return "healthy", nil, "ok" end
    if response.status == 404 then return "unhealthy", "model not found upstream" end
    if response.status == 429 then return "limited", errors.from_response(response).message end
    unknown = unknown or ("status " .. tostring(response.status))
  end
  return "unknown", unknown or "no usable credential"
end

local alibaba = openai.provider {
  base_url = base_of,
  serves = { "chat", "embeddings" },
  cooldown = "model",
  policy = POLICY,
  max_tokens_field = "max_tokens",
  request = alibaba_body,
  models = false,
  test_model = test_model,

  -- A one-time allowance per model. The amount left shows only in the console.
  meters = {
    free_quota = { title = t"alibaba.meter.free_quota", unit = "tokens", scope = "credential_model", window = "none" },
  },

  credentials = {
    ui.credential_form { id = "api_key", label = t"alibaba.api_key",
      ui.text(t"alibaba.subtitle"),
      ui.link { t"alibaba.open_console", url = "https://modelstudio.console.alibabacloud.com/?tab=dashboard#/api-key" },
      ui.select { bind = "region", label = t"alibaba.region", options = {
        { "singapore", t"alibaba.region.singapore" }, { "beijing", t"alibaba.region.beijing" } } },
      ui.secret { bind = "api_key", label = t"alibaba.api_key", required = true } },
    validate = function(ctx, data)
      local key = type(data.api_key) == "string" and data.api_key:match("^%s*(.-)%s*$") or ""
      if #key < 20 then error(errors.invalid_request("api_key: minimum 20 characters", { param = "api_key" })) end
      if key:find("%s") then error(errors.invalid_request("api_key must not contain whitespace", { param = "api_key" })) end
      local region = data.region
      if region == nil or region == "" then region = DEFAULT_REGION end
      if REGIONS[region] == nil then
        error(errors.invalid_request("region must be one of: singapore, beijing", { param = "region" }))
      end
      return { api_key = key, region = region }
    end,
  },
}
-- Keys of different regions see different models.
alibaba.models_per_credential = true
alibaba.models = list_models
plugin.provider("alibaba", alibaba)
