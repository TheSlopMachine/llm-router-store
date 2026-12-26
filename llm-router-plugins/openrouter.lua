-- OpenRouter API: chat, embeddings, speech-to-text, text-to-speech, image
-- and video generation, with the cost OpenRouter reports per request.
local plugin = require("plugin")
local ui = require("ui")
local errors = require("errors")
local attempt = require("attempt")
local openai = require("openai")
local time = require("time")
local t = ui.t

plugin.manifest {
  id = "llm-router/openrouter",
  name = "OpenRouter",
  version = "3.0.0",
  api = "3.0",
  description = "OpenRouter API: chat (unary and streaming), embeddings, speech-to-text, text-to-speech, image and video generation, model discovery and health probes",
  hosts = { "openrouter.ai" },
  icon = "https://openrouter.ai/favicon.ico",
}

plugin.locales {
  en = {
    ["openrouter.subtitle"] = "Get your API key from the OpenRouter keys page.",
    ["openrouter.open_keys"] = "Open OpenRouter Keys",
    ["openrouter.api_key"] = "API key",
    ["openrouter.meter.balance"] = "Key credit limit",
    ["openrouter.meter.free_requests"] = "Free model requests per day",
    ["openrouter.status.free_tier"] = "Free tier",
  },
  ru = {
    ["openrouter.subtitle"] = "Получите API-ключ на странице ключей OpenRouter.",
    ["openrouter.open_keys"] = "Открыть ключи OpenRouter",
    ["openrouter.api_key"] = "API-ключ",
    ["openrouter.meter.balance"] = "Лимит кредита ключа",
    ["openrouter.meter.free_requests"] = "Запросы к бесплатным моделям за день",
    ["openrouter.status.free_tier"] = "Бесплатный тариф",
  },
}

local BASE_URL = "https://openrouter.ai/api/v1"

-- Paid and free models draw from separate meters so an empty credit balance
-- leaves free models usable and a spent free quota leaves paid models usable.
local PAID_GROUP = "paid"
local FREE_GROUP = "free"

-- Accounts with under $10 in lifetime credit purchases get 50 free requests/day.
local FREE_TIER_DAILY_LIMIT = 50

-- A cooldown and a retry hint last at most 90 days.
local MAX_WAIT = 90 * 86400

-- The error object of a body, with OpenRouter's metadata.
local function envelope_of(response)
  local parsed = errors.try(function() return response:json() end)
  if type(parsed) == "table" and type(parsed.error) == "table" then return parsed.error end
  return {}
end

local function metadata_of(envelope)
  return type(envelope.metadata) == "table" and envelope.metadata or {}
end

-- OpenRouter wraps provider failures in "Provider returned error": the key
-- is fine, the provider is not. Its own text is in metadata.raw.
local function wrapped(response, try, default)
  local envelope = envelope_of(response)
  if envelope.message == "Provider returned error" and type(metadata_of(envelope).raw) == "string" then
    return try:upstream_fault(errors.upstream(metadata_of(envelope).raw))
  end
  return default(response, try)
end

local function seconds_until(iso)
  -- time.parse raises on bad input, so only RFC 3339 instants reach it.
  if type(iso) ~= "string" or not iso:match("^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%d") then return nil end
  return math.min(MAX_WAIT, math.max(60, math.ceil(time.parse(iso) - time.now())))
end

local function next_utc_reset(period)
  local now = time.now()
  if period == "daily" then
    return math.floor(now / 86400) * 86400 + 86400
  end
  if period == "weekly" then
    -- 1970-01-01 was Thursday (3 days after Monday).
    local day = math.floor(now / 86400)
    local days_since_monday = (day + 3) % 7
    return (day - days_since_monday + 7) * 86400
  end
  if period == "monthly" then
    local year = tonumber(time.format(now, "2006"))
    local month = tonumber(time.format(now, "01"))
    if month == 12 then year, month = year + 1, 1 else month = month + 1 end
    return time.parse(string.format("%04d-%02d-01T00:00:00Z", year, month))
  end
  return nil
end

local function rate_limit_headers(envelope)
  local headers = metadata_of(envelope).headers
  return type(headers) == "table" and headers or {}
end

local function wait_from_429(response, headers)
  local retry = tonumber(response:header("retry-after"))
  if retry and retry > 0 then return retry end
  local reset_ms = tonumber(headers["X-RateLimit-Reset"])
  if reset_ms then
    return math.min(MAX_WAIT, math.max(1, math.ceil(reset_ms / 1000 - time.now())))
  end
  return 60
end

local POLICY = attempt.policy {
  [402] = function(response, try)
    local envelope = envelope_of(response)
    local message = envelope.message or "OpenRouter credits exhausted"
    -- A request larger than the whole in-flight budget never fits.
    if metadata_of(envelope).reason == "weight_exceeds_budget" then
      return try:fail(errors.payment(message))
    end
    -- "can only afford N tokens": smaller requests still fit, the key stays.
    if message:find("can only afford", 1, true) then
      return try:next_credential { reason = "request too large for the credit", error = errors.payment(message) }
    end
    try:observe("balance", { exhausted = true, group = PAID_GROUP })
    -- A negative balance blocks free models too until the account is topped up.
    if string.lower(message):find("negative", 1, true) then
      return try:cool(nil, { scope = "credential", reason = "negative balance", error = errors.payment(message) })
    end
    return try:next_credential { reason = "credits exhausted", error = errors.payment(message) }
  end,
  [403] = function(response, try)
    local envelope = envelope_of(response)
    local metadata = metadata_of(envelope)
    -- Budget and key-limit blocks name a limit_source. Guardrail blocks do
    -- not, and another key must never bypass a guardrail.
    if metadata.limit_source ~= nil then
      local wait = seconds_until(metadata.resets_at)
      return try:cool(wait, { reason = "budget limit reached", error = errors.quota(envelope.message or "OpenRouter budget exhausted", { retry_after = wait }) })
    end
    return try:fail(errors.permission(envelope.message or "OpenRouter forbade the request"))
  end,
  [429] = function(response, try)
    return wrapped(response, try, function()
      local envelope = envelope_of(response)
      local message = tostring(envelope.message or "")
      local headers = rate_limit_headers(envelope)
      local wait = wait_from_429(response, headers)
      if message:find("free-models-per-day", 1, true) or message:find("limit_rpd", 1, true) then
        local reset_ms = tonumber(headers["X-RateLimit-Reset"])
        try:observe("free_requests", {
          exhausted = true,
          limit = tonumber(headers["X-RateLimit-Limit"]),
          remaining = tonumber(headers["X-RateLimit-Remaining"]),
          resets_at = reset_ms and reset_ms / 1000 or next_utc_reset("daily"),
          group = FREE_GROUP,
        })
        return try:next_credential { reason = "daily free requests spent", error = errors.quota(message, { retry_after = wait }) }
      end
      if message:find("free-models-per-min", 1, true) or message:find("limit_rpm", 1, true) then
        return try:cool(wait, {
          group = FREE_GROUP,
          reason = "free models rate limited",
          error = errors.rate_limit(message, { retry_after = wait }),
        })
      end
      return try:cool(wait, {
        reason = "rate limited",
        error = errors.rate_limit(envelope.message or "OpenRouter rate limited", { retry_after = wait }),
      })
    end)
  end,
  ["5xx"] = function(response, try)
    return wrapped(response, try, function() return try:upstream_fault(errors.from_response(response)) end)
  end,
  ["4xx"] = function(response, try)
    return wrapped(response, try, function() return try:fail(errors.from_response(response)) end)
  end,
}

-- Model endpoint paths onto serve families. Paths the plugin does not serve
-- (messages, responses, legacy completions) are dropped.
local FAMILIES = {
  ["/api/v1/chat/completions"] = "chat",
  ["/api/v1/embeddings"] = "embeddings",
  ["/api/v1/audio/speech"] = "speech",
  ["/api/v1/audio/transcriptions"] = "transcriptions",
  ["/api/v1/images"] = "images",
  ["/api/v1/images/generations"] = "images",
  ["/api/v1/videos"] = "videos",
}

local function is_free_model(card)
  if card.name == "openrouter/free" or card.name:sub(-5) == ":free" then return true end
  if type(card.pricing) == "table"
      and card.pricing.input == 0
      and card.pricing.output == 0
      and (card.pricing.request or 0) == 0 then
    return true
  end
  return false
end

local function fetch_models(ctx)
  local response = ctx.http:get(BASE_URL .. "/models", { timeout = "60s" })
  if not response.ok then error(errors.from_response(response)) end
  local body = response:json()
  local cards = openai.cards(body)
  local entries = {}
  for _, entry in ipairs(body.data or {}) do entries[entry.id] = entry end
  local served = {}
  for _, card in ipairs(cards) do
    local entry = entries[card.name] or {}
    if type(entry.endpoints) == "table" then
      local serves, seen = {}, {}
      for _, path in ipairs(entry.endpoints) do
        local family = FAMILIES[path]
        if family and not seen[family] then
          seen[family] = true
          serves[#serves + 1] = family
        end
      end
      card.serves = serves
    end
    card.meter_group = is_free_model(card) and FREE_GROUP or PAID_GROUP
    local reasoning = type(entry.reasoning) == "table" and entry.reasoning or nil
    if reasoning and type(reasoning.supported_efforts) == "table" and #reasoning.supported_efforts > 0 then
      card.reasoning = {
        efforts = reasoning.supported_efforts,
        default_effort = reasoning.default_effort,
        enabled_by_default = reasoning.default_enabled,
      }
    end
    if card.serves == nil or #card.serves > 0 then served[#served + 1] = card end
  end
  table.sort(served, function(left, right) return left.name < right.name end)
  return served
end

-- Inspects a key through GET /key and syncs its tier, status and meters.
local function inspect_key(ctx, credential)
  local response = errors.try(function()
    return ctx.http:get(BASE_URL .. "/key", { bearer = credential.data.api_key, timeout = "15s" })
  end)
  if response == nil or not response.ok then return response, nil end
  local body = errors.try(function() return response:json() end)
  local data = type(body) == "table" and type(body.data) == "table" and body.data or {}

  local daily = type(data.free_model_daily_requests) == "table" and data.free_model_daily_requests or nil
  if daily and (tonumber(daily.limit) or tonumber(daily.remaining) or tonumber(daily.used)) then
    credential:observe("free_requests", {
      limit = tonumber(daily.limit),
      used = tonumber(daily.used),
      remaining = tonumber(daily.remaining),
      resets_at = next_utc_reset("daily"),
    })
  elseif data.is_free_tier == true then
    credential:observe("free_requests", {
      limit = FREE_TIER_DAILY_LIMIT,
      resets_at = next_utc_reset("daily"),
    })
  end

  if data.is_free_tier == true then
    credential:billing("free")
    credential:status { text = t"openrouter.status.free_tier", tint = "info" }
    credential:observe("balance", nil)
  else
    credential:billing("prepaid")
    credential:status(nil)
    if tonumber(data.limit_remaining) then
      credential:observe("balance", {
        remaining = tonumber(data.limit_remaining),
        limit = tonumber(data.limit),
        resets_at = next_utc_reset(data.limit_reset),
      })
    else
      credential:observe("balance", nil)
    end
  end

  return response, data
end

local function list_models(ctx, credential)
  local cards = ctx.cache:remember("models", "5m", function() return fetch_models(ctx) end)
  if credential == nil then return cards end
  local _, info = inspect_key(ctx, credential)
  if type(info) == "table" and info.is_free_tier == true then
    local free_only = {}
    for _, card in ipairs(cards) do
      if card.meter_group == FREE_GROUP then free_only[#free_only + 1] = card end
    end
    return free_only
  end
  return cards
end

local function test_credential(ctx, credential)
  local response = inspect_key(ctx, credential)
  if response == nil then return "unknown", "request failed" end
  if response.ok then return "healthy" end
  if response.status == 401 then return "unhealthy", errors.from_response(response).message end
  if response.status == 402 or response.status == 429 then return "limited", errors.from_response(response).message end
  return "unknown", "status " .. tostring(response.status)
end

local function on_create(ctx, credential)
  local response = inspect_key(ctx, credential)
  if response ~= nil and response.status == 401 then
    error(errors.from_response(response))
  end
end

local function on_update(ctx, credential)
  inspect_key(ctx, credential)
end

local function job_id_of(value)
  if type(value) ~= "string" or not value:match("^[%w%-_]+$") then
    error(errors.invalid_request("job_id is invalid", { param = "job_id" }))
  end
  return value
end

-- A video job belongs to the account that created it; other keys see 404.
local function job_get(ctx, path)
  local response = ctx:attempt {
    policy = attempt.policy { [404] = "next_credential" },
    send = function(try)
      return try.http:get(BASE_URL .. path, { bearer = try.credential.data.api_key, timeout = "5m" })
    end,
  }
  return response
end

local videos = {
  create = function(ctx, request)
    local response = ctx:attempt {
      policy = POLICY,
      send = function(try)
        return try.http:post(BASE_URL .. "/videos", {
          bearer = try.credential.data.api_key,
          json = {
            model = request.model, prompt = request.prompt, duration = request.duration, resolution = request.resolution,
            aspect_ratio = request.aspect_ratio, size = request.size, seed = request.seed, generate_audio = request.generate_audio,
            frame_images = request.frame_images, input_references = request.input_references,
            previous_job_id = request.previous_job_id, user = request.user, session_id = ctx.session and ctx.session.id or nil,
          },
          timeout = "5m",
        })
      end,
    }
    local body = response:json()
    if type(body.id) ~= "string" then error(errors.upstream("OpenRouter returned no video job")) end
    return { id = body.id, status = body.status or "pending", generation_id = body.generation_id }
  end,
  poll = function(ctx, request)
    local body = job_get(ctx, "/videos/" .. job_id_of(request.job_id)):json()
    return {
      id = body.id or request.job_id, status = body.status or "pending", generation_id = body.generation_id,
      urls = body.unsigned_urls or body.urls,
      usage = tonumber(body.cost) and { cost = tonumber(body.cost) } or nil,
      error = body.error,
    }
  end,
  content = function(ctx, request)
    local index = request.index or 0
    local response = job_get(ctx, "/videos/" .. job_id_of(request.job_id) .. "/content?index=" .. string.format("%d", index))
    return { data = response.body, content_type = response:header("content-type") or "video/mp4" }
  end,
}

local openrouter = openai.provider {
  base_url = BASE_URL,
  serves = { "chat", "embeddings", "transcriptions", "speech", "images" },
  policy = POLICY,
  reported_cost = true,
  models = false,
  models_per_credential = true,
  test_credential = test_credential,
  videos = videos,

  credentials = {
    ui.credential_form { id = "api_key", label = t"openrouter.api_key",
      ui.text(t"openrouter.subtitle"),
      ui.link { t"openrouter.open_keys", url = "https://openrouter.ai/settings/keys" },
      ui.secret { bind = "api_key", label = t"openrouter.api_key", required = true } },
    validate = function(ctx, data)
      local key = type(data.api_key) == "string" and data.api_key:match("^%s*(.-)%s*$") or ""
      if #key < 20 or key:find("%s") then
        error(errors.invalid_request("api_key must be at least 20 characters without whitespace", { param = "api_key" }))
      end
      return { api_key = key }
    end,
    on_create = on_create,
    on_update = on_update,
    -- Paid OpenRouter keys draw from a prepaid credit balance; free-tier keys
    -- switch to "free" once inspected via GET /key.
    billing = "prepaid",
  },

  meters = {
    balance = { title = t"openrouter.meter.balance", unit = "USD", scope = "group", groups = { PAID_GROUP }, window = "none" },
    free_requests = { title = t"openrouter.meter.free_requests", unit = "requests", scope = "group", groups = { FREE_GROUP }, window = "day" },
  },
}
-- The public listing carries endpoints and reasoning fields beyond the
-- kit cards.
openrouter.models = list_models
plugin.provider("openrouter", openrouter)
