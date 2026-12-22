-- Google Gemini models through the AI Studio API: chat, streaming, tools,
-- embeddings, speech, transcription and image generation.
--
-- Layout: helpers, upstream failure policy, schema and message translation,
-- response translation, model catalogue, tests, then one handler per family.
local plugin = require("plugin")
local ui = require("ui")
local errors = require("errors")
local attempt = require("attempt")
local json = require("json")
local encoding = require("encoding")
local time = require("time")
local t = ui.t

plugin.manifest {
  id = "theslopmachine/google-ai-studio",
  name = "Google AI Studio",
  version = "8.0.0",
  api = "3.0",
  description = "Google Gemini models via the AI Studio API: chat, streaming, tools, embeddings, speech, transcription and image generation",
  hosts = { "generativelanguage.googleapis.com" },
  icon = "https://www.gstatic.com/lamda/images/favicon_v1_150160cddff7f294ce30.svg",
}

plugin.locales {
  en = {
    ["google.subtitle"] = "Get your API key from Google AI Studio.",
    ["google.open_studio"] = "Open AI Studio",
    ["google.api_key"] = "API key",
    ["google.meter.daily_requests"] = "Requests per day",
    ["google.meter.daily_tokens"] = "Input tokens per day",
    ["google.builtin_tools"] = "Built-in tools on every request",
    ["google.builtin_tools_hint"] = "Google runs these tools itself.",
    ["google.search"] = "Google Search",
    ["google.code_execution"] = "Code execution",
    ["google.url_context"] = "URL context",
    ["google.mix_builtin_tools"] = "Allow built-in tools next to function tools",
    ["google.mix_builtin_tools_hint"] = "Gemini 3 and later only.",
    ["google.signature_in_tool_id"] = "Carry thought signatures in tool call ids",
    ["google.signature_in_tool_id_hint"] = "Keeps Gemini 3 tool calls working with clients that drop unknown fields.",
  },
  ru = {
    ["google.subtitle"] = "Получите API-ключ в Google AI Studio.",
    ["google.open_studio"] = "Открыть AI Studio",
    ["google.api_key"] = "API-ключ",
    ["google.meter.daily_requests"] = "Запросы за день",
    ["google.meter.daily_tokens"] = "Входные токены за день",
    ["google.builtin_tools"] = "Встроенные инструменты в каждом запросе",
    ["google.builtin_tools_hint"] = "Эти инструменты Google выполняет сам.",
    ["google.search"] = "Google Поиск",
    ["google.code_execution"] = "Выполнение кода",
    ["google.url_context"] = "Контекст URL",
    ["google.mix_builtin_tools"] = "Разрешить встроенные инструменты рядом с функциями",
    ["google.mix_builtin_tools_hint"] = "Только Gemini 3 и новее.",
    ["google.signature_in_tool_id"] = "Передавать подписи размышлений в id вызовов инструментов",
    ["google.signature_in_tool_id_hint"] = "Сохраняет работу вызовов инструментов Gemini 3 с клиентами, которые отбрасывают неизвестные поля.",
  },
}

local BASE_URL = "https://generativelanguage.googleapis.com/v1beta"

local EMBED_BATCH_LIMIT = 100 -- batchEmbedContents accepts at most 100 requests per call
local MAX_INLINE_AUDIO_BYTES = 14 * 1024 * 1024 -- inline request payloads cap near 20 MB after base64
local MAX_IMAGES_PER_CALL = 10

local DEFAULT_COOLDOWN_SECONDS = 60
local DAILY_COOLDOWN_SECONDS = 900
local ZERO_QUOTA_COOLDOWN_SECONDS = 3600
local MAX_COOLDOWN_SECONDS = 86400

-- Gemini is served in most countries (not RU, BY, CN, IR and a few others).
local PROXY_COUNTRIES =
  { "US", "DE", "FR", "GB", "NL", "CA", "SG", "JP", "IN", "BR", "PL", "ID", "TR", "SE", "IT", "ES", "KR", "AU" }

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

local function has_any(haystack, needles)
  for _, needle in ipairs(needles) do
    if haystack:find(needle, 1, true) ~= nil then
      return true
    end
  end
  return false
end

local function clamp(n, low, high)
  return math.max(low, math.min(high, n))
end

local function shallow_copy(source)
  local out = {}
  for key, value in pairs(source) do
    out[key] = value
  end
  return out
end

local function bare_model(name)
  return (tostring(name or ""):gsub("^models/", ""))
end

local function generate_url(model)
  return BASE_URL .. "/models/" .. model .. ":generateContent"
end

local function key_headers(credential)
  return { ["x-goog-api-key"] = credential.data.api_key }
end

-- How errors name a key: its dashboard label, else its id.
local function key_name(credential)
  if type(credential.label) == "string" and credential.label ~= "" then
    return "\"" .. credential.label .. "\""
  end
  return tostring(credential.id)
end

-- The upstream error message, trimmed, or the status.
local function upstream_message(response)
  local parsed = errors.try(function()
    return response:json()
  end)
  if type(parsed) == "table" and type(parsed.error) == "table" and type(parsed.error.message) == "string" then
    return (parsed.error.message:sub(1, 300))
  end
  return "status " .. tostring(response.status)
end

-- ---------------------------------------------------------------------------
-- Model families
-- ---------------------------------------------------------------------------

-- Returns major, minor for "gemini-<major>[.<minor>]-..." names, else nil.
local function model_generation(name)
  local major, minor = tostring(name):lower():match("^gemini%-(%d+)%.?(%d*)")
  if not major then
    return nil
  end
  return tonumber(major), tonumber(minor) or 0
end

local function is_gemini3(name)
  local major = model_generation(name)
  return major ~= nil and major >= 3
end

local function is_gemma(name)
  return tostring(name):lower():match("^gemma") ~= nil
end
local function is_tts_model(name)
  return tostring(name):lower():find("tts", 1, true) ~= nil
end
local function is_embedding_model(name)
  return tostring(name):lower():find("embedding", 1, true) ~= nil
end
local function is_transcribe_model(name)
  return tostring(name):lower():find("transcribe", 1, true) ~= nil
end

-- Nano Banana family: chats and renders images.
local function is_image_model(name)
  local lower = tostring(name):lower()
  return lower:find("image", 1, true) ~= nil or lower:find("nano-banana", 1, true) ~= nil
end

-- "level": Gemini 3+ thinkingLevel. "budget": Gemini 2.5 thinkingBudget.
-- nil: the family takes no thinking configuration (sending one is a 400).
local function thinking_mode(name)
  local lower = tostring(name):lower()
  if is_gemma(lower) then
    -- Gemma 4 toggles thinking through thinkingLevel; earlier Gemma has none.
    return (tonumber(lower:match("^gemma%-(%d+)") or "0") or 0) >= 4 and "level" or nil
  end
  if is_tts_model(lower) or is_embedding_model(lower) or is_transcribe_model(lower) then
    return nil
  end
  if lower:find("image", 1, true) then
    return nil
  end
  local major, minor = model_generation(lower)
  if major == nil then
    return nil
  end
  if major >= 3 then
    return "level"
  end
  if major == 2 and minor >= 5 then
    return "budget"
  end
  return nil
end

-- ---------------------------------------------------------------------------
-- Upstream failures
-- ---------------------------------------------------------------------------

local KEY_REJECT_PATTERNS = {
  "api key not valid",
  "api_key_invalid",
  "invalid api key",
  "api key expired",
  "api key not found",
  "unauthenticated",
}
local KEY_FORBIDDEN_PATTERNS = {
  "api key",
  "api_key",
  "leaked",
  "suspended",
  "denied access",
  "service_disabled",
  "has not been used",
  "is disabled",
}
local GEO_PATTERNS = { "location is not supported", "not available in your country", "not supported in your region" }

-- What an upstream failure means. Gemini quotas bind to the key and model
-- pair, so limits cool the key for one model only.
local function judge(response)
  local status = response.status
  local lower = string.lower(response.body or "")
  if status == 400 and has_any(lower, GEO_PATTERNS) then
    return "geo"
  end
  if
    status == 401
    or (status == 400 and has_any(lower, KEY_REJECT_PATTERNS))
    or (status == 403 and has_any(lower, KEY_FORBIDDEN_PATTERNS))
  then
    return "key"
  end
  if status == 403 then
    -- Not about the key itself: the model is not enabled for the project.
    return "forbidden"
  end
  if status == 429 then
    -- A free-tier quota of 0: the key's tier does not offer the model.
    if lower:find("free_tier", 1, true) and lower:find("limit: 0", 1, true) then
      return "free_tier"
    end
    return "rate"
  end
  if status == 400 and lower:find("only supports interactions api", 1, true) then
    -- Agent models (Antigravity, Deep Research) answer generateContent so.
    return "interactions"
  end
  if status == 404 then
    -- Google stops serving some models to a project: that is per key.
    return lower:find("no longer available", 1, true) and "gone" or "missing"
  end
  if status == 503 and (lower:find("unavailable", 1, true) or lower:find("high demand", 1, true)) then
    return "overloaded"
  end
  if status == 504 and lower:find("deadline_exceeded", 1, true) then
    return "timeout"
  end
  if status == 413 then
    return "too_large"
  end
  if status >= 400 and status < 500 then
    return "invalid"
  end
  return "upstream"
end

-- Wait before retrying a 429: Retry-After, then Google's RetryInfo detail,
-- then the "retry in 12.3s" sentence. Daily and zero quotas wait longer.
local function rate_limit_wait(response)
  local body = response.body or ""
  local wait = tonumber(response:header("retry-after"))
  if wait ~= nil and wait <= 0 then
    wait = nil
  end
  if wait == nil then
    local parsed = errors.try(function()
      return response:json()
    end)
    local details = type(parsed) == "table" and type(parsed.error) == "table" and parsed.error.details or nil
    for _, detail in ipairs(type(details) == "table" and details or {}) do
      if type(detail) == "table" and type(detail.retryDelay) == "string" then
        local seconds = tonumber(detail.retryDelay:match("^([%d%.]+)s$") or "")
        if seconds ~= nil and seconds > 0 then
          wait = seconds
        end
      end
    end
  end
  if wait == nil then
    local amount, unit = body:match("retry in ([%d%.]+)%s*(m?s)")
    amount = tonumber(amount)
    if amount ~= nil and amount > 0 then
      wait = (unit == "ms") and (amount / 1000) or amount
    end
  end
  wait = math.ceil(wait or DEFAULT_COOLDOWN_SECONDS)
  local lower = body:lower()
  if body:find('"quotaValue"%s*:%s*"0"') then
    wait = math.max(wait, ZERO_QUOTA_COOLDOWN_SECONDS)
  elseif lower:find("perday", 1, true) or lower:find("per day", 1, true) then
    wait = math.max(wait, DAILY_COOLDOWN_SECONDS)
  end
  return clamp(wait, 1, MAX_COOLDOWN_SECONDS)
end

-- Daily quotas refill at midnight Pacific time.
local function seconds_to_refill()
  local hours, minutes, seconds = time.format(time.now(), "15:04:05", { zone = "America/Los_Angeles" }):match("^(%d+):(%d+):(%d+)$")
  return 86400 - (tonumber(hours) * 3600 + tonumber(minutes) * 60 + tonumber(seconds))
end

-- Reads the QuotaFailure details of a 429. The quota id names the period
-- and the tier: GenerateRequestsPerDayPerProjectPerModel-FreeTier. Returns
-- true when a daily quota is spent.
local function observe_quotas(response, try)
  local parsed = errors.try(function()
    return response:json()
  end)
  local details = type(parsed) == "table" and type(parsed.error) == "table" and parsed.error.details or nil
  local spent = false
  for _, detail in ipairs(type(details) == "table" and details or {}) do
    for _, violation in ipairs(type(detail) == "table" and type(detail.violations) == "table" and detail.violations or {}) do
      local id = tostring(violation.quotaId or "")
      if id ~= "" then
        try.credential:billing(id:find("FreeTier", 1, true) and "free" or "metered")
      end
      local limit = tonumber(violation.quotaValue)
      if id:find("PerDay", 1, true) and limit ~= 0 then
        local meter = id:find("Token", 1, true) and "daily_tokens" or "daily_requests"
        try:observe(meter, {
          exhausted = true, limit = limit, remaining = limit and 0 or nil, resets_in = seconds_to_refill(),
        })
        spent = true
      end
    end
  end
  return spent
end

local VERDICTS = {
  geo = function(_, try)
    return try:next_proxy {
      reason = "location blocked",
      error = errors.unavailable("Google refused the location of every exit; pick a proxy pool in a supported country"),
    }
  end,
  key = function(_, try)
    return try:reject("Google rejected the api key")
  end,
  forbidden = function(response, try)
    return try:cool("5m", {
      reason = "model forbidden for this key",
      error = errors.permission("Google denied this key access to the model: " .. upstream_message(response)),
    })
  end,
  free_tier = function(response, try)
    try.credential:billing("free")
    return try:cool(rate_limit_wait(response), {
      reason = "model not on the free tier",
      error = errors.permission("the model is not available on the free tier of these keys"),
    })
  end,
  rate = function(response, try)
    local wait = rate_limit_wait(response)
    if observe_quotas(response, try) then
      return try:cool(wait, {
        reason = "daily quota spent",
        error = errors.quota("Google daily quota of this model is spent", { retry_after = seconds_to_refill() }),
      })
    end
    return try:cool(wait, {
      reason = "rate limited",
      error = errors.rate_limit("Google rate limit reached", { retry_after = wait }),
    })
  end,
  interactions = function(_, try)
    return try:fail(
      errors.invalid_request("this model works only through the Interactions API, which this plugin does not use")
    )
  end,
  gone = function(_, try)
    return try:cool("1d", {
      reason = "model no longer available",
      error = errors.model_not_found("the model is no longer available to these keys"),
    })
  end,
  missing = function(_, try)
    return try:fail(errors.model_not_found("Google does not know this model"))
  end,
  overloaded = function(_, try)
    -- Every key hits the same overloaded backend.
    return try:fail(errors.overloaded("the model is overloaded, try again later", { retry_after = "5s" }))
  end,
  timeout = function(_, try)
    return try:fail(errors.timeout("Google ran out of time generating the answer"))
  end,
  too_large = function(_, try)
    return try:fail(errors.invalid_request("Google rejected the request as too large", { status = 413 }))
  end,
  invalid = function(response, try)
    return try:fail(
      errors.invalid_request("Google rejected the request: " .. upstream_message(response), { status = response.status })
    )
  end,
  upstream = function(response, try)
    return try:upstream_fault(errors.upstream("Google returned status " .. tostring(response.status)))
  end,
}

-- record(kind), when given, sees the meaning of every failure: model tests
-- read verdicts from it.
local function policy_of(record)
  local function decide(response, try)
    local kind = judge(response)
    if record then
      record(kind)
    end
    return VERDICTS[kind](response, try)
  end
  return attempt.policy {
    [400] = decide,
    [401] = decide,
    [403] = decide,
    [404] = decide,
    [413] = decide,
    [422] = decide,
    [429] = decide,
    [503] = decide,
    [504] = decide,
    ["4xx"] = decide,
    ["5xx"] = decide,
    -- A timed-out request is slow generation, not a bad exit: the next
    -- exit only repeats the wait.
    transport = function(failure, try)
      if failure.reason == "timeout" then
        return try:fail(errors.timeout("Google did not answer in time"))
      end
      return try:next_proxy()
    end,
  }
end

local POLICY = policy_of(nil)

-- One call through the attempt loop: credentials in order, per key and model
-- cooldowns, proxy exits per key.
local function call(ctx, url, payload, options)
  return ctx:attempt {
    cooldown = "model",
    policy = options.policy or POLICY,
    send = function(try)
      return try.http:post(url, {
        headers = key_headers(try.credential),
        json = payload,
        stream = options.stream,
        timeout = options.timeout,
      })
    end,
    read = options.read,
  }
end

-- ---------------------------------------------------------------------------
-- Schema translation (OpenAI JSON Schema -> Gemini Schema subset)
-- ---------------------------------------------------------------------------

-- Keywords copied verbatim, with their expected Lua types.
local SCHEMA_SCALARS = {
  title = "string",
  description = "string",
  pattern = "string",
  minItems = "number",
  maxItems = "number",
  minLength = "number",
  maxLength = "number",
  minimum = "number",
  maximum = "number",
  minProperties = "number",
  maxProperties = "number",
}
local STRING_FORMATS = { ["date-time"] = true, enum = true }
local NUMBER_FORMATS = { int32 = true, int64 = true, float = true, double = true }

local function non_empty_schema(schema)
  if type(schema) == "table" and next(schema) ~= nil then
    return schema
  end
  return { type = "STRING" }
end

-- Gemini accepts a documented subset of OpenAPI schema. This resolves $ref /
-- $defs inline (recursive references degrade to STRING), folds JSON Schema
-- nullability into `nullable`, turns oneOf into anyOf, merges allOf, keeps
-- only string enums and the formats Gemini knows, and drops everything else
-- (additionalProperties, $schema, strict, default, ...) because Gemini rejects
-- unknown keywords.
local function sanitize_schema(root)
  if type(root) ~= "table" then
    return nil
  end
  local definitions = {}
  if type(root["$defs"]) == "table" then
    definitions = root["$defs"]
  elseif type(root.definitions) == "table" then
    definitions = root.definitions
  end

  local walk
  walk = function(node, depth, path)
    if type(node) ~= "table" then
      return nil
    end
    if depth > 24 then
      return { type = "STRING" }
    end

    if type(node["$ref"]) == "string" then
      local name = node["$ref"]:match("^#/%$defs/(.+)$") or node["$ref"]:match("^#/definitions/(.+)$")
      local target = name and definitions[name] or nil
      if type(target) ~= "table" or path[name] then
        return { type = "STRING", description = type(node.description) == "string" and node.description or nil }
      end
      local merged = shallow_copy(target)
      for key, value in pairs(node) do
        if key ~= "$ref" then
          merged[key] = value
        end
      end
      path[name] = true
      local resolved = walk(merged, depth + 1, path)
      path[name] = nil
      return resolved
    end

    local out = {}
    local nullable = node.nullable == true
    local alternatives = node.anyOf or node.oneOf

    local kind = node.type
    if type(kind) == "table" then
      local kinds = {}
      for _, each in ipairs(kind) do
        if each == "null" then
          nullable = true
        elseif type(each) == "string" then
          kinds[#kinds + 1] = each
        end
      end
      kind = nil
      if #kinds == 1 then
        kind = kinds[1]
      elseif #kinds > 1 then
        alternatives = {}
        for _, each in ipairs(kinds) do
          alternatives[#alternatives + 1] = { type = each }
        end
      end
    end
    if type(kind) == "string" then
      if kind == "null" then
        nullable = true
      else
        out.type = kind:upper()
      end
    end

    if type(alternatives) == "table" and #alternatives > 0 then
      local resolved = {}
      for _, sub in ipairs(alternatives) do
        if type(sub) == "table" and sub.type == "null" then
          nullable = true
        else
          local schema = walk(sub, depth + 1, path)
          if schema ~= nil then
            resolved[#resolved + 1] = non_empty_schema(schema)
          end
        end
      end
      if #resolved == 1 then
        for key, value in pairs(resolved[1]) do
          if out[key] == nil then
            out[key] = value
          end
        end
      elseif #resolved > 1 then
        out.anyOf = resolved
      end
    end

    local description = type(node.description) == "string" and node.description or nil
    local enum = node.enum
    if enum == nil and node.const ~= nil then
      enum = { node.const }
    end
    if type(enum) == "table" and #enum > 0 then
      local values, all_strings = {}, true
      for _, value in ipairs(enum) do
        if type(value) ~= "string" then
          all_strings = false
        end
        values[#values + 1] = tostring(value)
      end
      if out.type == "STRING" or (out.type == nil and all_strings) then
        out.type = "STRING"
        out.enum = values
      else
        -- Gemini only types enums on strings: keep the constraint as prose.
        description = (description and (description .. " ") or "")
          .. "Allowed values: "
          .. table.concat(values, ", ")
          .. "."
      end
    end

    for key, expected in pairs(SCHEMA_SCALARS) do
      if node[key] ~= nil and type(node[key]) == expected then
        out[key] = node[key]
      end
    end
    if description ~= nil then
      out.description = description
    end
    if nullable then
      out.nullable = true
    end

    if type(node.format) == "string" then
      if out.type == "STRING" and STRING_FORMATS[node.format] then
        out.format = node.format
      elseif (out.type == "NUMBER" or out.type == "INTEGER") and NUMBER_FORMATS[node.format] then
        out.format = node.format
      end
    end

    if type(node.properties) == "table" then
      local properties, count = {}, 0
      for name, sub in pairs(node.properties) do
        properties[name] = non_empty_schema(walk(sub, depth + 1, path))
        count = count + 1
      end
      if count > 0 then
        out.properties = properties
      end
    end
    if type(node.propertyOrdering) == "table" and #node.propertyOrdering > 0 then
      out.propertyOrdering = node.propertyOrdering
    end

    if type(node.items) == "table" then
      local item = node.items
      if #item > 0 then
        item = item[1] -- tuple form: Gemini has one item schema
      end
      out.items = non_empty_schema(walk(item, depth + 1, path))
    end
    if out.type == "ARRAY" and out.items == nil then
      out.items = { type = "STRING" }
    end
    if out.type == nil and out.properties ~= nil then
      out.type = "OBJECT"
    end

    if type(node.required) == "table" and out.properties ~= nil then
      local required = {}
      for _, name in ipairs(node.required) do
        if type(name) == "string" and out.properties[name] ~= nil then
          required[#required + 1] = name
        end
      end
      if #required > 0 then
        out.required = required
      end
    end

    if type(node.allOf) == "table" then
      for _, sub in ipairs(node.allOf) do
        local schema = walk(sub, depth + 1, path)
        if type(schema) == "table" then
          for key, value in pairs(schema) do
            if key == "properties" then
              out.properties = out.properties or {}
              for name, property in pairs(value) do
                out.properties[name] = property
              end
            elseif key == "required" then
              out.required = out.required or {}
              for _, name in ipairs(value) do
                out.required[#out.required + 1] = name
              end
            elseif out[key] == nil then
              out[key] = value
            end
          end
        end
      end
      if out.type == nil and out.properties ~= nil then
        out.type = "OBJECT"
      end
    end
    return out
  end

  return walk(root, 0, {})
end

-- Function parameters: a tool with no properties omits `parameters` (Gemini
-- rejects an OBJECT schema without properties).
local function function_parameters(parameters)
  local schema = sanitize_schema(parameters)
  if schema == nil or schema.properties == nil then
    return nil
  end
  schema.type = "OBJECT"
  return schema
end

-- ---------------------------------------------------------------------------
-- Message translation (OpenAI messages -> Gemini contents)
-- ---------------------------------------------------------------------------

-- Plain-text view of message content: a string or an array of parts.
local function text_of_content(content)
  if type(content) == "string" then
    return content
  end
  if type(content) ~= "table" then
    return ""
  end
  local parts = {}
  for _, part in ipairs(content) do
    if type(part) == "table" and type(part.text) == "string" and part.text ~= "" then
      parts[#parts + 1] = part.text
    end
  end
  return table.concat(parts, "\n")
end

-- Inline types Gemini reads (checked 2026-11-12): image, audio, video, any
-- text/* (plain, markdown, csv, html, xml, code), PDF, JSON, XML, RTF and
-- Office/OpenDocument files.
local DOCUMENT_MIMES = {
  ["application/pdf"] = true,
  ["application/json"] = true,
  ["application/xml"] = true,
  ["application/rtf"] = true,
  ["application/msword"] = true,
  ["application/vnd.ms-excel"] = true,
  ["application/vnd.ms-powerpoint"] = true,
}
local MIME_BY_EXTENSION = {
  pdf = "application/pdf",
  txt = "text/plain",
  md = "text/markdown",
  csv = "text/csv",
  tsv = "text/tab-separated-values",
  html = "text/html",
  htm = "text/html",
  xml = "text/xml",
  json = "application/json",
  rtf = "text/rtf",
  py = "text/x-python",
  js = "text/javascript",
  ts = "text/x-typescript",
  go = "text/x-go",
  lua = "text/x-lua",
  doc = "application/msword",
  docx = "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
  xls = "application/vnd.ms-excel",
  xlsx = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
  ppt = "application/vnd.ms-powerpoint",
  pptx = "application/vnd.openxmlformats-officedocument.presentationml.presentation",
  odt = "application/vnd.oasis.opendocument.text",
  ods = "application/vnd.oasis.opendocument.spreadsheet",
  odp = "application/vnd.oasis.opendocument.presentation",
}

local function inline_mime_ok(mime)
  local family = mime:match("^([^/]+)/")
  return family == "image"
    or family == "audio"
    or family == "video"
    or family == "text"
    or DOCUMENT_MIMES[mime] == true
    or mime:find("^application/vnd%.openxmlformats%-officedocument%.") ~= nil
    or mime:find("^application/vnd%.oasis%.opendocument%.") ~= nil
end

-- A base64 data: URL as mime, data. A generic or missing type falls back to
-- the file name's extension.
local function parse_data_url(value, filename)
  if type(value) ~= "string" then
    return nil
  end
  local start = value:find("%S")
  if start == nil or value:sub(start, start + 4) ~= "data:" then
    return nil
  end
  local head, data = value:sub(start):match("^data:(.-);base64,(.+)$")
  if not head or not data then
    return nil
  end
  data = data:gsub("%s+$", "")
  local mime = (head:match("^([^;,]+)") or ""):lower()
  if data == "" then
    return nil
  end
  if not inline_mime_ok(mime) then
    local extension = tostring(filename or ""):lower():match("%.(%w+)$")
    mime = extension and MIME_BY_EXTENSION[extension]
    if not mime then
      return nil
    end
  end
  return mime, data
end

local AUDIO_MIME_BY_FORMAT = {
  wav = "audio/wav",
  mp3 = "audio/mp3",
  aiff = "audio/aiff",
  aac = "audio/aac",
  ogg = "audio/ogg",
  flac = "audio/flac",
}

-- Gemini 3 rejects replayed function calls that lack the signature they were
-- issued with. Histories built elsewhere carry none; this documented dummy
-- value skips validation for that turn at some cost in reasoning quality.
local DUMMY_SIGNATURE = "skip_thought_signature_validator"

-- Tool-call ids minted by this plugin look like "<id>|<thought signature>".
local function split_tool_id(id)
  if type(id) ~= "string" then
    return "", nil
  end
  local bar = id:find("|", 1, true)
  if not bar then
    return id, nil
  end
  local signature = id:sub(bar + 1)
  if signature == "" then
    signature = nil
  end
  return id:sub(1, bar - 1), signature
end

-- Returns contents, system_parts. Tool results resolve against assistant
-- tool_calls seen earlier in the same history (two-pass build). Reasoning
-- text is not replayed: Gemini carries reasoning state in thought signatures.
local function build_contents(messages, model)
  local gemini3 = is_gemini3(model)
  local call_names = {}
  for _, message in ipairs(messages or {}) do
    if message.role == "assistant" and type(message.tool_calls) == "table" then
      for _, tool_call in ipairs(message.tool_calls) do
        local fn = tool_call["function"]
        if type(tool_call.id) == "string" and tool_call.id ~= "" and type(fn) == "table" and type(fn.name) == "string" then
          call_names[tool_call.id] = fn.name
          call_names[(split_tool_id(tool_call.id))] = fn.name
        end
      end
    end
  end

  local system_parts = {}
  local contents = {}
  local current = nil
  local current_merge = false
  local function flush()
    if current ~= nil then
      if #current.parts > 0 then
        contents[#contents + 1] = current
      end
      current = nil
      current_merge = false
    end
  end
  local function text_part(role, text)
    if text == "" then
      return
    end
    if current and current.role == role and current_merge then
      current.parts[#current.parts + 1] = { text = text }
    else
      flush()
      current = { role = role, parts = { { text = text } } }
      current_merge = true
    end
  end
  local function model_part(part)
    if not (current and current.role == "model") then
      flush()
      current = { role = "model", parts = {} }
    end
    current_merge = true
    current.parts[#current.parts + 1] = part
  end
  -- A function result always lives in its own user block; consecutive tool
  -- messages share one block.
  local function function_response_part(response)
    if current and current.role == "user" and not current_merge then
      current.parts[#current.parts + 1] = { functionResponse = response }
    else
      flush()
      current = { role = "user", parts = { { functionResponse = response } } }
      current_merge = false
    end
  end

  -- User content: text accumulates for merging, binary parts become
  -- inlineData in place.
  local function user_content(content, name)
    local texts = {}
    local named = false
    local function flush_text()
      if #texts == 0 then
        return
      end
      local text = table.concat(texts, "\n")
      texts = {}
      if not named and name and name ~= "" then
        text = "[" .. name .. "] " .. text
        named = true
      end
      text_part("user", text)
    end
    local function push_binary(part)
      flush_text()
      if not (current and current.role == "user" and current_merge) then
        flush()
        current = { role = "user", parts = {} }
      end
      current_merge = true
      current.parts[#current.parts + 1] = part
    end
    local function add_text(text)
      local mime, data = parse_data_url(text)
      if mime then
        -- A text that is entirely a data: URL carries binary inline, for
        -- clients that cannot send typed parts.
        push_binary({ inlineData = { mimeType = mime, data = data } })
      elseif text ~= "" then
        texts[#texts + 1] = text
      end
    end
    if type(content) == "string" then
      add_text(content)
    end
    for _, part in ipairs(type(content) == "table" and content or {}) do
      if part.type == "text" then
        add_text(part.text or "")
      elseif part.type == "image_url" then
        local url = part.image_url and part.image_url.url
        local mime, data = parse_data_url(url)
        if not mime then
          error(errors.invalid_request("image URL is not a data: URL; the plugin cannot download remote images"))
        end
        -- OpenAI `detail` is not mapped to mediaResolution: it is advisory
        -- and the API rejects the OpenAI level names.
        push_binary({ inlineData = { mimeType = mime, data = data } })
      elseif part.type == "input_audio" then
        local audio = part.input_audio or {}
        local mime = AUDIO_MIME_BY_FORMAT[tostring(audio.format or ""):lower()]
        if (audio.data or "") == "" or not mime then
          error(errors.invalid_request("input_audio needs base64 data and format wav, mp3, aiff, aac, ogg or flac"))
        end
        push_binary({ inlineData = { mimeType = mime, data = audio.data } })
      elseif part.type == "file" then
        local file = part.file or {}
        local mime, data = parse_data_url(file.file_data, file.filename)
        if not mime then
          error(
            errors.invalid_request(
              "file parts need file_data as a base64 data: URL of a type Gemini reads"
                .. " (image, audio, video, text, pdf, json, xml, rtf, office)"
            )
          )
        end
        push_binary({ inlineData = { mimeType = mime, data = data } })
      end
    end
    flush_text()
  end

  for _, message in ipairs(messages or {}) do
    local role = message.role
    if role == "system" or role == "developer" then
      local text = text_of_content(message.content)
      if message.name and message.name ~= "" and text ~= "" then
        text = "[" .. message.name .. "] " .. text
      end
      if text ~= "" then
        system_parts[#system_parts + 1] = { text = text }
      end
    elseif role == "assistant" then
      local text = text_of_content(message.content)
      local calls = type(message.tool_calls) == "table" and message.tool_calls or {}
      local refusal = type(message.refusal) == "string" and message.refusal or ""
      if text ~= "" then
        model_part({ text = text })
      elseif #calls == 0 and refusal ~= "" then
        model_part({ text = refusal })
      end
      for index, tool_call in ipairs(calls) do
        local fn = tool_call["function"] or {}
        if type(fn.name) ~= "string" or fn.name == "" then
          error(errors.invalid_request("assistant tool call is missing a function name"))
        end
        local arguments = {}
        if type(fn.arguments) == "string" and fn.arguments ~= "" then
          local decoded, parsed = pcall(json.decode, fn.arguments)
          if not decoded or type(parsed) ~= "table" then
            error(errors.invalid_request("tool call arguments are not valid JSON for function " .. fn.name))
          end
          arguments = parsed
        end
        local id, signature = split_tool_id(tool_call.id)
        local function_call = { name = fn.name }
        if next(arguments) ~= nil then
          function_call.args = arguments
        end
        if id ~= "" then
          function_call.id = id
        end
        local part = { functionCall = function_call }
        if signature then
          part.thoughtSignature = signature
        elseif index == 1 and type(message.reasoning_signature) == "string" and message.reasoning_signature ~= "" then
          part.thoughtSignature = message.reasoning_signature
        elseif index == 1 and gemini3 then
          part.thoughtSignature = DUMMY_SIGNATURE
        end
        model_part(part)
      end
    elseif role == "tool" then
      local call_id = message.tool_call_id or ""
      local name = call_names[call_id] or call_names[(split_tool_id(call_id))]
      if not name and type(message.name) == "string" and message.name ~= "" then
        name = message.name
      end
      if not name then
        error(errors.invalid_request("tool result references unknown tool call id " .. tostring(call_id)))
      end
      local raw = text_of_content(message.content)
      local response
      local decoded, parsed = pcall(json.decode, raw)
      if decoded and type(parsed) == "table" and parsed[1] == nil and next(parsed) ~= nil then
        response = parsed
      else
        response = { output = raw }
      end
      local result = { name = name, response = response }
      local id = split_tool_id(call_id)
      if id ~= "" then
        result.id = id
      end
      function_response_part(result)
    else
      user_content(message.content, message.name)
    end
  end
  flush()
  -- Gemini rejects histories ending with a model turn; nudge with a minimal
  -- user part.
  if #contents > 0 and contents[#contents].role == "model" then
    contents[#contents + 1] = { role = "user", parts = { { text = "Continue." } } }
  end
  if #contents == 0 then
    error(errors.invalid_request("messages produced no content"))
  end
  return contents, system_parts
end

-- ---------------------------------------------------------------------------
-- Tools
-- ---------------------------------------------------------------------------

local BUILTIN_TOOLS = { googleSearch = true, codeExecution = true, urlContext = true }
-- A function tool with one of these names is the OpenAI-shaped spelling of
-- native Google Search: nothing to execute client-side.
local SEARCH_TOOL_NAMES = { web_search = true, google_search = true }

-- Returns tools, tool_config. Before Gemini 3, built-in tools and function
-- declarations cannot share a request (400 "Multiple tools are supported
-- only when they are all search tools"). When function tools are present, a
-- client-declared web_search stays an ordinary function the client runs,
-- and built-in tools are skipped unless the operator allowed mixing on a
-- Gemini 3+ model.
local function build_tools(request, settings, model)
  local declarations, search_named = {}, {}
  for _, tool in ipairs(request.tools or {}) do
    local fn = tool["function"] or {}
    if type(fn.name) ~= "string" or fn.name == "" then
      error(errors.invalid_request("tool is missing a function name"))
    end
    local declaration = {
      name = fn.name,
      description = (type(fn.description) == "string" and fn.description ~= "") and fn.description or fn.name,
      parameters = function_parameters(fn.parameters),
    }
    if SEARCH_TOOL_NAMES[fn.name] then
      search_named[#search_named + 1] = declaration
    else
      declarations[#declarations + 1] = declaration
    end
  end

  local native, native_set = {}, {}
  local function add_native(name)
    if not native_set[name] then
      native_set[name] = true
      native[#native + 1] = name
    end
  end
  if #declarations == 0 then
    if #search_named > 0 then
      add_native("googleSearch")
    end
  else
    for _, declaration in ipairs(search_named) do
      declarations[#declarations + 1] = declaration
    end
  end
  for _, name in ipairs(settings.google_tools or {}) do
    add_native(name)
  end
  if #declarations > 0 and #native > 0 and not (settings.mix_builtin_tools and is_gemini3(model)) then
    native = {}
  end

  local tools = {}
  if #declarations > 0 then
    tools[#tools + 1] = { functionDeclarations = declarations }
  end
  for _, name in ipairs(native) do
    tools[#tools + 1] = { [name] = json.object() }
  end

  local choice = request.tool_choice
  local mode, allowed = nil, nil
  local KINDS = { none = "NONE", auto = "AUTO", required = "ANY" }
  if type(choice) == "string" then
    mode = KINDS[choice]
  elseif type(choice) == "table" and type(choice["function"]) == "table" then
    mode, allowed = "ANY", { choice["function"].name }
  end
  -- ANY forces a function call; with no declarations there is nothing to
  -- call and Gemini rejects or hangs.
  if mode == "ANY" and #declarations == 0 then
    mode, allowed = nil, nil
  end
  if allowed then
    local known = false
    for _, declaration in ipairs(declarations) do
      if declaration.name == allowed[1] then
        known = true
      end
    end
    if not known then
      allowed = nil
    end
  end
  local tool_config = nil
  if mode then
    tool_config = { functionCallingConfig = { mode = mode, allowedFunctionNames = allowed } }
  end
  if #tools == 0 then
    return nil, nil
  end
  return tools, tool_config
end

-- ---------------------------------------------------------------------------
-- Generation config
-- ---------------------------------------------------------------------------

-- Router reasoning scale, highest first: max, high, medium, low, none. A model
-- accepts exactly the efforts its card lists; anything else is a 400.
-- Efforts map onto thinkingLevel per family (checked 2026-11-12):
--   Flash up to 3.6, every Flash-Lite:   high, medium, low, none=MINIMAL
--   Flash from 3.7, Pro tiers, Gemini 4: high, medium, low (thinking stays on)
--   Gemini 3 Pro:                        high, low
--   Gemma 4:                             max=HIGH (on), none=MINIMAL (off)
-- Gemini 2.5 takes only reasoning.max_tokens (thinkingBudget).
local EFFORT_ORDER = { "max", "high", "medium", "low", "none" }

local function effort_levels(name)
  local lower = tostring(name):lower()
  if is_gemma(lower) then
    return { max = "HIGH", none = "MINIMAL" }
  end
  if lower:match("^gemini%-3%-pro") then
    return { high = "HIGH", low = "LOW" }
  end
  local levels = { high = "HIGH", medium = "MEDIUM", low = "LOW" }
  if lower:find("%-pro") or lower:match("^gemini%-4") then
    return levels
  end
  local major, minor = model_generation(lower)
  if not lower:find("lite", 1, true) and major ~= nil and (major > 3 or (major == 3 and minor >= 7)) then
    return levels
  end
  levels.none = "MINIMAL"
  return levels
end

-- Efforts of a level-mode model, highest first.
local function effort_list(name)
  local levels = effort_levels(name)
  local list = {}
  for _, effort in ipairs(EFFORT_ORDER) do
    if levels[effort] then
      list[#list + 1] = effort
    end
  end
  return list
end

-- thinkingConfig for the request's reasoning controls, or nil. Rejects
-- controls the model does not take. Thought summaries are requested unless
-- thinking is off; Gemma returns its thoughts unasked and rejects the flag.
local function thinking_config(request, model)
  local effort = request.reasoning_effort
  if effort == "default" then
    effort = nil
  end
  local reasoning = request.extra and request.extra.reasoning
  local budget = type(reasoning) == "table" and tonumber(reasoning.max_tokens) or nil
  local mode = thinking_mode(model)
  if effort ~= nil and not (mode == "level" and effort_levels(model)[effort]) then
    if mode ~= "level" then
      error(
        errors.invalid_request(
          "model " .. model .. " takes no reasoning_effort" .. (mode == "budget" and "; use reasoning.max_tokens" or ""),
          { param = "reasoning_effort" }
        )
      )
    end
    error(
      errors.invalid_request(
        "reasoning_effort "
          .. effort
          .. " is not supported by model "
          .. model
          .. "; supported: "
          .. table.concat(effort_list(model), ", "),
        { param = "reasoning_effort" }
      )
    )
  end
  if budget ~= nil and mode ~= "budget" then
    error(
      errors.invalid_request(
        "model " .. model .. " takes no reasoning.max_tokens" .. (mode == "level" and "; use reasoning_effort" or ""),
        { param = "reasoning" }
      )
    )
  end
  if mode == nil then
    return nil
  end
  local config = {}
  if mode == "level" and effort ~= nil then
    config.thinkingLevel = effort_levels(model)[effort]
  elseif mode == "budget" and budget ~= nil then
    config.thinkingBudget = math.max(0, math.floor(budget))
  end
  if not is_gemma(model) and config.thinkingLevel ~= "MINIMAL" and config.thinkingBudget ~= 0 then
    config.includeThoughts = true
  end
  if next(config) == nil then
    return nil
  end
  return config
end

local function build_generation_config(request, model)
  local config = {}
  local max_tokens = request.max_completion_tokens or request.max_tokens
  if type(max_tokens) == "number" and max_tokens > 0 then
    config.maxOutputTokens = math.floor(max_tokens)
  end
  if type(request.temperature) == "number" and request.temperature >= 0 then
    config.temperature = math.min(request.temperature, 2)
  end
  if type(request.top_p) == "number" and request.top_p >= 0 and request.top_p <= 1 then
    config.topP = request.top_p
  end
  local top_k = request.extra and request.extra.top_k
  if type(top_k) == "number" and top_k >= 1 then
    config.topK = math.floor(top_k)
  end
  if
    type(request.seed) == "number"
    and request.seed == math.floor(request.seed)
    and request.seed >= -2147483648
    and request.seed <= 2147483647
  then
    config.seed = request.seed
  end
  local stops = {}
  local stop = request.stop
  if type(stop) == "string" then
    stop = { stop }
  end
  for _, sequence in ipairs(type(stop) == "table" and stop or {}) do
    if type(sequence) == "string" and sequence ~= "" and #stops < 5 then
      stops[#stops + 1] = sequence
    end
  end
  if #stops > 0 then
    config.stopSequences = stops
  end
  -- frequencyPenalty, presencePenalty and logprobs are not forwarded: Gemini
  -- rejects them on several models (400 "Penalty is not enabled") and the
  -- listing names no per-model capability for them.
  config.thinkingConfig = thinking_config(request, model)

  local format = request.response_format
  if type(format) == "table" then
    if format.type == "json_object" then
      config.responseMimeType = "application/json"
    elseif format.type == "json_schema" then
      config.responseMimeType = "application/json"
      local schema = type(format.json_schema) == "table" and sanitize_schema(format.json_schema.schema) or nil
      if schema ~= nil and next(schema) ~= nil then
        config.responseSchema = schema
      end
    elseif format.type ~= "text" then
      error(errors.invalid_request("unsupported response_format type " .. tostring(format.type), { param = "response_format" }))
    end
  end
  if next(config) == nil then
    return nil
  end
  return config
end

local function build_payload(request, settings)
  if type(request.n) == "number" and request.n > 1 then
    error(errors.invalid_request("multiple candidates (n > 1) are not supported", { param = "n" }))
  end
  local model = bare_model(request.model)
  local contents, system_parts = build_contents(request.messages, model)
  local payload = { contents = contents }
  if #system_parts > 0 then
    payload.systemInstruction = { parts = system_parts }
  end
  payload.tools, payload.toolConfig = build_tools(request, settings, model)
  payload.generationConfig = build_generation_config(request, model)
  return payload
end

-- ---------------------------------------------------------------------------
-- Response translation (Gemini candidates -> reply)
-- ---------------------------------------------------------------------------

-- Finish reasons that mean policy blocked the output.
local POLICY_FINISH = {
  SAFETY = true,
  RECITATION = true,
  BLOCKLIST = true,
  PROHIBITED_CONTENT = true,
  SPII = true,
  LANGUAGE = true,
  IMAGE_SAFETY = true,
  IMAGE_PROHIBITED_CONTENT = true,
  IMAGE_RECITATION = true,
}
local FAULT_FINISH = {
  MALFORMED_FUNCTION_CALL = true,
  UNEXPECTED_TOOL_CALL = true,
  TOO_MANY_TOOL_CALLS = true,
  MISSING_THOUGHT_SIGNATURE = true,
  MALFORMED_RESPONSE = true,
}

local function finish_of(reason)
  if reason == "MAX_TOKENS" then
    return "length"
  end
  if POLICY_FINISH[reason] then
    return "content_filter"
  end
  return "stop"
end

-- The error for a candidate that ended in a model fault with nothing usable.
local function finish_fault(candidate)
  local reason = tostring(candidate.finishReason)
  local detail = type(candidate.finishMessage) == "string" and (": " .. candidate.finishMessage:sub(1, 200)) or ""
  if reason == "MISSING_THOUGHT_SIGNATURE" then
    return errors.invalid_request("Gemini requires the thought signature of earlier function calls" .. detail)
  end
  return errors.upstream("Gemini ended the response with " .. reason .. detail)
end

local function blocked_error(reason)
  return errors.invalid_request("the prompt was blocked: " .. tostring(reason))
end

local function has_parts(candidate)
  local parts = candidate.content and candidate.content.parts
  return type(parts) == "table" and #parts > 0
end

local function modality_sum(details, want)
  local total = 0
  for _, detail in ipairs(details or {}) do
    if detail.modality == want and type(detail.tokenCount) == "number" then
      total = total + detail.tokenCount
    end
  end
  return total
end

-- Gemini counts thinking tokens apart from candidate tokens; output tokens
-- include reasoning, and tool-use prompt tokens are input.
local function write_usage(reply, meta)
  if type(meta) ~= "table" then
    return
  end
  local thoughts = meta.thoughtsTokenCount or 0
  reply:usage {
    input_tokens = (meta.promptTokenCount or 0) + (meta.toolUsePromptTokenCount or 0),
    output_tokens = (meta.candidatesTokenCount or 0) + thoughts,
    cached_tokens = meta.cachedContentTokenCount or 0,
    reasoning_tokens = thoughts,
    audio_input_tokens = modality_sum(meta.promptTokensDetails, "AUDIO"),
    audio_output_tokens = modality_sum(meta.candidatesTokensDetails, "AUDIO"),
  }
end

-- A reader over one answer, unary or streamed. state.calls numbers calls
-- across a whole stream, so each call keeps a stable synthesized id.
local function answer_writer(reply, signature_in_id)
  local state = { calls = 0, written = false, signed = false, finish = nil }

  function state.candidate(candidate)
    for _, part in ipairs(candidate.content and candidate.content.parts or {}) do
      if part.thought == true then
        if type(part.text) == "string" and part.text ~= "" then
          reply:reasoning(part.text)
          state.written = true
        end
      elseif type(part.text) == "string" and part.text ~= "" then
        reply:text(part.text)
        state.written = true
      elseif type(part.functionCall) == "table" then
        local call = part.functionCall
        state.calls = state.calls + 1
        local id = (type(call.id) == "string" and call.id ~= "") and call.id
          or string.format("call_%d_%d", candidate.index or 0, state.calls)
        local signature = part.thoughtSignature
        if type(signature) == "string" and signature ~= "" then
          if signature_in_id then
            id = id .. "|" .. signature
          end
          -- The first signature of a turn replays as the message's
          -- reasoning signature.
          if not state.signed then
            reply:reasoning("", { signature = signature })
            state.signed = true
          end
        end
        local arguments = call.args
        if type(arguments) ~= "table" or next(arguments) == nil then
          arguments = json.object()
        end
        reply:tool_call { id = id, name = call.name or "", arguments = arguments }
        state.written = true
      elseif type(part.inlineData) == "table" and (part.inlineData.data or "") ~= "" then
        local mime = part.inlineData.mimeType or "application/octet-stream"
        if mime:sub(1, 6) == "image/" then
          reply:image { data = encoding.base64.decode(part.inlineData.data), content_type = mime }
        else
          reply:text("![" .. mime .. "](data:" .. mime .. ";base64," .. part.inlineData.data .. ")")
        end
        state.written = true
      elseif type(part.fileData) == "table" and part.fileData.fileUri then
        reply:text("[file](" .. tostring(part.fileData.fileUri) .. ")")
        state.written = true
      elseif type(part.executableCode) == "table" and (part.executableCode.code or "") ~= "" then
        reply:text(
          "```" .. tostring(part.executableCode.language or ""):lower() .. "\n" .. part.executableCode.code .. "\n```"
        )
        state.written = true
      elseif type(part.codeExecutionResult) == "table" and (part.codeExecutionResult.output or "") ~= "" then
        reply:text(part.codeExecutionResult.output)
        state.written = true
      end
    end
    local grounding = candidate.groundingMetadata
    for _, source in ipairs(type(grounding) == "table" and grounding.groundingChunks or {}) do
      if type(source.web) == "table" and source.web.uri then
        reply:annotation { type = "url_citation", url = source.web.uri, title = source.web.title }
      end
    end
    if type(candidate.finishReason) == "string" and candidate.finishReason ~= "" then
      state.finish = candidate.finishReason
    end
  end

  -- One decoded body or stream event.
  function state.body(body)
    if type(body.error) == "table" then
      local message = "Gemini stream reported an error: " .. tostring(body.error.message or body.error.status)
      if tonumber(body.error.code) == 429 then
        error(errors.rate_limit(message))
      end
      error(errors.upstream(message))
    end
    local candidate = type(body.candidates) == "table" and body.candidates[1] or nil
    if candidate == nil then
      if type(body.promptFeedback) == "table" and body.promptFeedback.blockReason and not state.written then
        error(blocked_error(body.promptFeedback.blockReason))
      end
    else
      if not state.written and not has_parts(candidate) and FAULT_FINISH[tostring(candidate.finishReason)] then
        error(finish_fault(candidate))
      end
      state.candidate(candidate)
    end
    if type(body.usageMetadata) == "table" then
      -- Gemini repeats cumulative usage on every event: the last one wins.
      state.usage = body.usageMetadata
    end
  end

  -- Returns true when the answer is empty: no part and a plain stop. A
  -- length or safety finish without parts is an answer.
  function state.finish_reply()
    if not state.written and finish_of(state.finish) == "stop" then
      return true
    end
    write_usage(reply, state.usage)
    local finish = finish_of(state.finish)
    -- Gemini ends a tool-calling turn with a bare STOP: run the tools.
    if state.calls > 0 and finish == "stop" then
      finish = "tool_calls"
    end
    reply:finish(finish)
  end

  return state
end

-- One retry covers a transient empty answer. A prompt that keeps getting
-- nothing must not drain every key.
local MAX_EMPTY_ANSWERS = 2

-- Reads one answer into reply. Gemini sometimes ends with an empty STOP:
-- that attempt moves on to the next exit, like a failed one.
local function read_answer(response, try, reply, signature_in_id, stream, empty)
  local writer = answer_writer(reply, signature_in_id)
  if stream then
    for event in response:events("sse") do
      if event.data ~= "" and event.data ~= "[DONE]" then
        writer.body(event:json())
      end
    end
  else
    writer.body(response:json())
  end
  if writer.finish_reply() then
    empty.count = empty.count + 1
    local failure = errors.upstream("Gemini returned no generated content")
    if empty.count >= MAX_EMPTY_ANSWERS then
      return try:fail(failure)
    end
    return try:next_proxy { reason = "empty answer", error = failure }
  end
end

-- First inlineData part of the given media family in any candidate.
local function find_inline_data(body, family_prefix)
  for _, candidate in ipairs(type(body.candidates) == "table" and body.candidates or {}) do
    for _, part in ipairs(candidate.content and candidate.content.parts or {}) do
      local inline = part.inlineData
      if
        type(inline) == "table"
        and type(inline.data) == "string"
        and inline.data ~= ""
        and type(inline.mimeType) == "string"
        and inline.mimeType:sub(1, #family_prefix) == family_prefix
      then
        return inline
      end
    end
  end
  return nil
end

-- The error for a 200 that carried no media: a policy block ends the request,
-- anything else is an upstream fault.
local function no_media_error(body, what)
  if type(body.promptFeedback) == "table" and body.promptFeedback.blockReason then
    return blocked_error(body.promptFeedback.blockReason)
  end
  local candidate = type(body.candidates) == "table" and body.candidates[1] or nil
  if candidate and POLICY_FINISH[tostring(candidate.finishReason)] then
    return errors.invalid_request("Gemini blocked the " .. what .. ": " .. tostring(candidate.finishReason))
  end
  return errors.upstream("Gemini returned no generated " .. what)
end

local function candidate_text(body)
  local candidate = type(body.candidates) == "table" and body.candidates[1] or nil
  local texts, spoken = {}, {}
  for _, part in ipairs(candidate and candidate.content and candidate.content.parts or {}) do
    if part.thought ~= true and type(part.text) == "string" then
      texts[#texts + 1] = part.text
    end
    -- Transcribe models answer with audioTranscription parts.
    if type(part.audioTranscription) == "table" and type(part.audioTranscription.text) == "string" then
      spoken[#spoken + 1] = part.audioTranscription.text
    end
  end
  local text = table.concat(texts, ""):match("^%s*(.-)%s*$")
  if text == "" then
    text = table.concat(spoken, ""):match("^%s*(.-)%s*$")
  end
  return text
end

-- ---------------------------------------------------------------------------
-- Media helpers
-- ---------------------------------------------------------------------------

-- PCM payload of a RIFF/WAVE file (its "data" chunk), or nil.
local function wav_data(raw)
  if raw:sub(1, 4) ~= "RIFF" or raw:sub(9, 12) ~= "WAVE" then
    return nil
  end
  local position = 13
  while position + 7 <= #raw do
    local size = encoding.binary.unpack("<I4", raw, position + 4)
    if raw:sub(position, position + 3) == "data" then
      return raw:sub(position + 8, position + 7 + size)
    end
    position = position + 8 + size + (size % 2)
  end
  return nil
end

-- RIFF/WAVE header around PCM s16le, the only encoding Gemini TTS emits.
local function wrap_wav(pcm, rate, channels)
  local block_align = channels * 2
  return "RIFF"
    .. encoding.binary.pack("<I4", 36 + #pcm)
    .. "WAVEfmt "
    .. encoding.binary.pack("<I4HHI4I4HH", 16, 1, channels, rate, rate * block_align, block_align, 16)
    .. "data"
    .. encoding.binary.pack("<I4", #pcm)
    .. pcm
end

-- The nearest Gemini aspect ratio of an OpenAI size string ("1024x1024").
local ASPECT_RATIOS = {
  { ratio = 1.0, label = "1:1" },
  { ratio = 4 / 3, label = "4:3" },
  { ratio = 3 / 4, label = "3:4" },
  { ratio = 3 / 2, label = "3:2" },
  { ratio = 2 / 3, label = "2:3" },
  { ratio = 5 / 4, label = "5:4" },
  { ratio = 4 / 5, label = "4:5" },
  { ratio = 16 / 9, label = "16:9" },
  { ratio = 9 / 16, label = "9:16" },
  { ratio = 21 / 9, label = "21:9" },
}

local function aspect_ratio_of(size)
  local width, height = tostring(size or ""):match("^(%d+)x(%d+)$")
  width, height = tonumber(width), tonumber(height)
  if not width or not height or width <= 0 or height <= 0 then
    return nil
  end
  local ratio = width / height
  local best, best_difference = nil, math.huge
  for _, candidate in ipairs(ASPECT_RATIOS) do
    local difference = math.abs(candidate.ratio - ratio)
    if difference < best_difference then
      best, best_difference = candidate.label, difference
    end
  end
  return best
end

-- Sniff an image mime from its first bytes, then from the file name.
local function image_mime_of(raw, filename)
  if raw:sub(1, 4) == "\137PNG" then
    return "image/png"
  end
  if raw:sub(1, 3) == "\255\216\255" then
    return "image/jpeg"
  end
  if raw:sub(1, 4) == "GIF8" then
    return "image/gif"
  end
  if raw:sub(1, 4) == "RIFF" and raw:sub(9, 12) == "WEBP" then
    return "image/webp"
  end
  local extension = tostring(filename or ""):lower():match("%.(%w+)$")
  if extension == "jpg" or extension == "jpeg" then
    return "image/jpeg"
  end
  if extension == "webp" or extension == "gif" then
    return "image/" .. extension
  end
  return "image/png"
end

local AUDIO_MIME_ALIASES = {
  ["audio/mpeg"] = "audio/mp3",
  ["audio/x-wav"] = "audio/wav",
  ["audio/wave"] = "audio/wav",
  ["audio/vnd.wave"] = "audio/wav",
  ["audio/x-flac"] = "audio/flac",
  ["audio/x-aiff"] = "audio/aiff",
}
local AUDIO_MIME_BY_EXTENSION = {
  wav = "audio/wav",
  mp3 = "audio/mp3",
  aiff = "audio/aiff",
  aif = "audio/aiff",
  aac = "audio/aac",
  ogg = "audio/ogg",
  oga = "audio/ogg",
  flac = "audio/flac",
}

local function audio_mime_of(content_type, filename)
  local mime = tostring(content_type or ""):lower():match("^([^;%s]+)")
  if mime and mime:sub(1, 6) == "audio/" then
    return AUDIO_MIME_ALIASES[mime] or mime
  end
  local extension = tostring(filename or ""):lower():match("%.(%w+)$")
  return extension and AUDIO_MIME_BY_EXTENSION[extension] or nil
end

-- Truncated Matryoshka vectors are not unit length; normalizing is idempotent
-- for vectors that already are.
local function normalize_vector(values)
  local sum = 0
  for _, value in ipairs(values) do
    sum = sum + value * value
  end
  if sum <= 0 then
    return values
  end
  local norm = math.sqrt(sum)
  local out = {}
  for index, value in ipairs(values) do
    out[index] = value / norm
  end
  return out
end

-- ---------------------------------------------------------------------------
-- Metadata reads (model listing, key health)
-- ---------------------------------------------------------------------------

-- GET against the model catalogue. A location block, a 5xx or a retryable
-- transport fault moves on to the next exit.
local function metadata_get(ctx, key, path, query)
  local response
  for _ = 1, 3 do
    local failure
    response, failure = errors.try(function()
      return ctx.http:get(BASE_URL .. path, { headers = { ["x-goog-api-key"] = key }, query = query, timeout = "20s" })
    end)
    if failure then
      if not (errors.is(failure, "transport") and failure.retryable and ctx.http:rotate_proxy()) then
        error(failure)
      end
    else
      local geo = judge(response) == "geo"
      if not geo and response.status < 500 then
        return response
      end
      if not ctx.http:rotate_proxy(geo and "10m" or nil) then
        return response
      end
    end
  end
  return response
end

-- Pages through /models. Returns entries, or nil plus the reason.
local function list_entries(ctx, key)
  local entries, token = {}, nil
  for _ = 1, 20 do
    local response, failure = errors.try(metadata_get, ctx, key, "/models", { pageSize = "1000", pageToken = token })
    if failure then
      return nil, "request failed: " .. failure.message
    end
    if not response.ok then
      local kind = judge(response)
      if kind == "key" then
        return nil, "Google rejected the key: " .. upstream_message(response)
      elseif kind == "geo" then
        return nil, "Google refused this location (pick a proxy pool in another country): " .. upstream_message(response)
      end
      return nil, "Google answered " .. tostring(response.status) .. ": " .. upstream_message(response)
    end
    local page = errors.try(function()
      return response:json()
    end)
    if type(page) ~= "table" then
      return nil, "Google returned an unreadable model list"
    end
    for _, entry in ipairs(page.models or {}) do
      entries[#entries + 1] = entry
    end
    token = (type(page.nextPageToken) == "string" and page.nextPageToken ~= "") and page.nextPageToken or nil
    if token == nil then
      break
    end
  end
  return entries
end

-- ---------------------------------------------------------------------------
-- Model catalogue
-- ---------------------------------------------------------------------------

-- Advisory per-family rate defaults. Real limits depend on the project's
-- tier; model overrides set exact numbers.
local function estimate_limits(name)
  local lower = name:lower()
  if lower:find("flash", 1, true) then
    if lower:find("lite", 1, true) then
      return { rpm = 2000, tpm = 2000000, rpd = 3000 }
    end
    return { rpm = 1000, tpm = 1000000, rpd = 1500 }
  end
  if lower:find("pro", 1, true) then
    return { rpm = 500, tpm = 500000, rpd = 1000 }
  end
  return { rpm = 1000, tpm = 1000000, rpd = 1500 }
end

local function supports_method(entry, method)
  for _, each in ipairs(entry.supportedGenerationMethods or {}) do
    if each == method then
      return true
    end
  end
  return false
end

local CHAT_PARAMETERS = {
  "tools",
  "tool_choice",
  "response_format",
  "structured_outputs",
  "temperature",
  "top_p",
  "top_k",
  "max_tokens",
  "seed",
  "stop",
  "reasoning",
  "reasoning_effort",
  "web_search",
}

-- Level-mode models list their efforts, budget-mode models (Gemini 2.5)
-- take reasoning.max_tokens instead. Nil when the family does not reason.
local function reasoning_of(name)
  local mode = thinking_mode(name)
  if mode == "level" then
    return { efforts = effort_list(name), enabled_by_default = true }
  elseif mode == "budget" then
    return { enabled_by_default = true, budget_tokens = true }
  end
  return nil
end

-- Nil when the entry serves no method this plugin speaks.
local function card_of(entry)
  local name = bare_model(entry.name ~= "" and entry.name or entry.baseModelId)
  if name == "" then
    return nil
  end
  local lower = name:lower()
  local embedding = is_embedding_model(lower)
  local served = supports_method(entry, "generateContent") or (embedding and supports_method(entry, "embedContent"))
  if not served or lower:find("aqa", 1, true) then
    return nil
  end

  local card = {
    name = name,
    display_name = (entry.displayName ~= nil and entry.displayName ~= "") and entry.displayName or name,
    limits = estimate_limits(name),
  }
  if tonumber(entry.inputTokenLimit) and entry.inputTokenLimit > 0 then
    card.context_window = entry.inputTokenLimit
  end
  if tonumber(entry.outputTokenLimit) and entry.outputTokenLimit > 0 then
    card.max_output_tokens = entry.outputTokenLimit
  end
  if embedding then
    card.serves, card.input_modalities, card.parameters = { "embeddings" }, { "text" }, { "dimensions" }
    return card
  end
  if is_tts_model(lower) then
    card.serves, card.input_modalities, card.output_modalities = { "speech" }, { "text" }, { "audio" }
    card.parameters = { "temperature" }
    return card
  end
  if is_transcribe_model(lower) then
    card.serves, card.input_modalities = { "transcriptions", "translations" }, { "audio" }
    card.parameters = { "temperature" }
    return card
  end
  -- Gemini (nano-banana aliases included) takes text, image, audio, video and
  -- file input; Gemma 4 takes images. The router rejects parts a model does
  -- not list, so a missing modality here blocks real input.
  card.serves = { "chat" }
  card.input_modalities = { "text" }
  if lower:match("^gemini") or lower:find("nano-banana", 1, true) then
    card.input_modalities = { "text", "image", "audio", "video", "file" }
  elseif lower:match("^gemma") then
    card.input_modalities = { "text", "image" }
  end
  card.output_modalities = { "text" }
  if is_image_model(lower) then
    card.serves = { "chat", "images" }
    card.output_modalities = { "text", "image" }
  end
  card.parameters = CHAT_PARAMETERS
  if entry.thinking == true or is_gemma(lower) then
    card.reasoning = reasoning_of(name)
  end
  return card
end

-- Every usable key until one answers; the error names each key that failed
-- and quotes Google's own reason. Models the keys lost ("no longer
-- available") stay listed: requests get a clear model_not_found.
local function list_models(ctx)
  local failures = {}
  for _, credential in ipairs(ctx.credentials:usable()) do
    local entries, reason = list_entries(ctx, credential.data.api_key)
    if entries then
      local cards = {}
      for _, entry in ipairs(entries) do
        local card = card_of(entry)
        if card then
          cards[#cards + 1] = card
        end
      end
      return cards
    end
    ctx.log:warn("model listing fails", { credential_id = credential.id, reason = reason })
    failures[#failures + 1] = "key " .. key_name(credential) .. ": " .. reason
  end
  if #failures == 0 then
    return {}
  end
  error(errors.upstream(table.concat(failures, "; ")))
end

-- ---------------------------------------------------------------------------
-- Tests
-- ---------------------------------------------------------------------------

-- Only an explicit key rejection is unhealthy; location blocks, quotas and
-- every other failure are unknown.
local function test_credential(ctx, credential)
  local response, failure = errors.try(metadata_get, ctx, credential.data.api_key, "/models", { pageSize = "1" })
  if failure then
    return "unknown", failure.message
  end
  if response.ok then
    return "healthy"
  end
  if judge(response) == "key" then
    return "unhealthy", "Google rejected the key: " .. upstream_message(response)
  end
  return "unknown", "Google answered " .. tostring(response.status) .. ": " .. upstream_message(response)
end

-- A model class that cannot serve the family is ruled out before any request.
local function family_mismatch(family, name)
  if family == "speech" then
    return not is_tts_model(name)
  end
  if family == "images" then
    return not is_image_model(name)
  end
  if family == "embeddings" then
    return not is_embedding_model(name)
  end
  return is_tts_model(name) or is_embedding_model(name)
end

local function probe_request(family, name)
  if family == "embeddings" then
    return BASE_URL .. "/models/" .. name .. ":embedContent",
      { model = "models/" .. name, content = { parts = { { text = "probe" } } } }
  elseif family == "speech" then
    return generate_url(name),
      {
        contents = { { role = "user", parts = { { text = "hi" } } } },
        generationConfig = {
          responseModalities = { "AUDIO" },
          speechConfig = { voiceConfig = { prebuiltVoiceConfig = { voiceName = "Kore" } } },
        },
      }
  elseif family == "images" then
    return generate_url(name),
      {
        contents = { { role = "user", parts = { { text = "a dot" } } } },
        generationConfig = { responseModalities = { "TEXT", "IMAGE" } },
      }
  elseif family == "transcriptions" or family == "translations" then
    -- One second of 16 kHz silence.
    local silence = encoding.base64.encode(wrap_wav(string.rep("\0", 32000), 16000, 1))
    return generate_url(name),
      {
        contents = {
          {
            role = "user",
            parts = { { inlineData = { mimeType = "audio/wav", data = silence } }, { text = "Transcribe this audio." } },
          },
        },
      }
  end
  return generate_url(name),
    {
      contents = { { role = "user", parts = { { text = "Reply with: ok" } } } },
      generationConfig = { maxOutputTokens = 32 },
    }
end

-- Real availability, judged by one minimal generation per key. Quota outranks
-- every failure; a model the keys cannot use is unhealthy; anything else is
-- inconclusive.
local UNHEALTHY_KINDS = {
  free_tier = "the model is not available on the free tier of these keys",
  gone = "the model is no longer available to these keys",
  missing = "model not found upstream",
  interactions = "the model works only through the Interactions API",
  forbidden = "Google denied these keys access to the model",
}

local function test_model(ctx, model)
  local name = bare_model(model.name)
  if family_mismatch(model.family, name) then
    return "unknown", "no probe for " .. tostring(model.family) .. " on this model"
  end
  local url, payload = probe_request(model.family, name)
  local seen = {}
  local sample, failure = errors.try(call, ctx, url, payload, {
    timeout = "45s",
    policy = policy_of(function(kind)
      seen[kind] = true
    end),
    read = function(response)
      local body = response:json()
      return candidate_text(body)
    end,
  })
  if failure == nil then
    return "healthy", nil, (sample ~= "" and sample:sub(1, 80) or "ok")
  end
  if seen.rate then
    return "limited", "quota exhausted"
  end
  for kind, message in pairs(UNHEALTHY_KINDS) do
    if seen[kind] then
      return "unhealthy", message
    end
  end
  return "unknown", failure.message
end

-- ---------------------------------------------------------------------------
-- Handlers
-- ---------------------------------------------------------------------------

local function chat(ctx, request, reply)
  local settings = ctx.provider.settings
  local payload = build_payload(request, settings)
  local model = bare_model(request.model)
  local url = request.stream and (BASE_URL .. "/models/" .. model .. ":streamGenerateContent?alt=sse")
    or generate_url(model)
  -- Grounded or thinking generations outlive the default timeout; a stream
  -- gets the maximum because the timeout bounds the whole exchange.
  local empty = { count = 0 }
  call(ctx, url, payload, {
    stream = request.stream,
    timeout = request.stream and "15m" or "5m",
    read = function(response, try)
      return read_answer(response, try, reply, settings.signature_in_tool_id, request.stream, empty)
    end,
  })
end

local function speech(ctx, request)
  local voice = (type(request.voice) == "string" and request.voice ~= "") and request.voice or "Kore"
  -- Style control on Gemini TTS is prompt-based: "Say cheerfully: ...".
  local text = request.input
  if type(request.instructions) == "string" and request.instructions ~= "" then
    text = request.instructions .. ": " .. text
  end
  local payload = {
    contents = { { role = "user", parts = { { text = text } } } },
    generationConfig = {
      responseModalities = { "AUDIO" },
      speechConfig = { voiceConfig = { prebuiltVoiceConfig = { voiceName = voice } } },
    },
  }
  local inline = call(ctx, generate_url(bare_model(request.model)), payload, {
    timeout = "3m",
    read = function(response)
      local body = response:json()
      local found = find_inline_data(body, "audio/")
      if not found then
        error(no_media_error(body, "audio"))
      end
      return found
    end,
  })
  -- Upstream audio is raw PCM s16le ("audio/L16;...;rate=24000") on older
  -- TTS models and a finished WAV from 3.8 on. Only pcm and wav are servable
  -- without transcoding; every other format gets wav.
  local raw = encoding.base64.decode(inline.data)
  local wants_pcm = request.format == "pcm"
  if raw:sub(1, 4) == "RIFF" then
    if not wants_pcm then
      return { audio = raw, format = "wav" }
    end
    local pcm = wav_data(raw)
    if not pcm then
      error(errors.upstream("Google returned a malformed wav"))
    end
    return { audio = pcm, format = "pcm" }
  end
  if wants_pcm then
    return { audio = raw, format = "pcm" }
  end
  local rate = tonumber(tostring(inline.mimeType):lower():match("rate=(%d+)") or "24000") or 24000
  return { audio = wrap_wav(raw, rate, 1), format = "wav" }
end

local function transcriptions(ctx, request)
  if #request.file > MAX_INLINE_AUDIO_BYTES then
    error(errors.invalid_request("audio exceeds the 14 MB inline limit; split it into shorter files", { param = "file" }))
  end
  if request.needs_segments then
    error(
      errors.invalid_request(
        "this response format needs timestamps, which Gemini transcription does not provide; use json or text",
        { param = "response_format" }
      )
    )
  end
  local mime = audio_mime_of(request.content_type, request.file_name)
  if not mime then
    error(errors.invalid_request("unsupported audio type; use wav, mp3, aiff, aac, ogg or flac", { param = "file" }))
  end
  local instruction
  if request.task == "translate" then
    instruction = "Translate the speech in this audio into English. Output only the translation."
  else
    instruction =
      "Transcribe the speech in this audio verbatim. Output only the transcript text, with no commentary, speaker labels or timestamps."
  end
  if type(request.language) == "string" and request.language ~= "" then
    instruction = instruction .. " The spoken language is " .. request.language .. " (ISO 639-1)."
  end
  if type(request.prompt) == "string" and request.prompt ~= "" then
    instruction = instruction .. " Context: " .. request.prompt
  end
  local payload = {
    contents = {
      {
        role = "user",
        parts = {
          { inlineData = { mimeType = mime, data = encoding.base64.encode(request.file) } },
          { text = instruction },
        },
      },
    },
  }
  if type(request.temperature) == "number" and request.temperature >= 0 then
    payload.generationConfig = { temperature = math.min(request.temperature, 2) }
  end
  local text = call(ctx, generate_url(bare_model(request.model)), payload, {
    timeout = "3m",
    read = function(response)
      local body = response:json()
      local transcript = candidate_text(body)
      if transcript == "" then
        error(no_media_error(body, "transcript"))
      end
      return transcript
    end,
  })
  return { text = text }
end

local function images(ctx, request)
  if request.mask ~= nil and request.mask ~= "" then
    error(errors.invalid_request("Gemini image models take no mask; describe the edit in the prompt", { param = "mask" }))
  end
  local count = 1
  if type(request.n) == "number" and request.n >= 1 then
    count = math.min(math.floor(request.n), MAX_IMAGES_PER_CALL)
  end
  local parts = {}
  -- Edits and variations: the source image rides in front of the prompt.
  if type(request.image) == "string" and request.image ~= "" then
    parts[#parts + 1] = {
      inlineData = { mimeType = image_mime_of(request.image, request.image_name), data = encoding.base64.encode(request.image) },
    }
  end
  parts[#parts + 1] = { text = request.prompt }
  local generation = { responseModalities = { "TEXT", "IMAGE" } }
  local ratio = aspect_ratio_of(request.size)
  if ratio then
    generation.imageConfig = { aspectRatio = ratio }
  end
  local payload = { contents = { { role = "user", parts = parts } }, generationConfig = generation }
  local url = generate_url(bare_model(request.model))
  -- One upstream call per image: image models take no candidateCount.
  local results = {}
  for _ = 1, count do
    local inline = call(ctx, url, payload, {
      timeout = "3m",
      read = function(response)
        local body = response:json()
        local found = find_inline_data(body, "image/")
        if not found then
          error(no_media_error(body, "image"))
        end
        return found
      end,
    })
    results[#results + 1] = { data = encoding.base64.decode(inline.data) }
  end
  return { images = results }
end

local function embeddings(ctx, request)
  local model = bare_model(request.model)
  local dimensions = nil
  if type(request.dimensions) == "number" and request.dimensions > 0 then
    dimensions = math.floor(request.dimensions)
  end
  local entries = {}
  for _, text in ipairs(request.input) do
    if text == "" then
      error(errors.invalid_request("input must not contain empty strings", { param = "input" }))
    end
    entries[#entries + 1] =
      { model = "models/" .. model, content = { parts = { { text = text } } }, outputDimensionality = dimensions }
  end
  local url = BASE_URL .. "/models/" .. model .. ":batchEmbedContents"
  local vectors = {}
  for first = 1, #entries, EMBED_BATCH_LIMIT do
    local batch = {}
    for index = first, math.min(first + EMBED_BATCH_LIMIT - 1, #entries) do
      batch[#batch + 1] = entries[index]
    end
    local values = call(ctx, url, { requests = batch }, {
      timeout = "60s",
      read = function(response)
        local items = response:json().embeddings
        if type(items) ~= "table" or #items ~= #batch then
          error(errors.upstream("Google returned a different number of embeddings than requested"))
        end
        return items
      end,
    })
    for _, item in ipairs(values) do
      if type(item.values) ~= "table" or #item.values == 0 then
        error(errors.upstream("Google returned an empty embedding vector"))
      end
      vectors[#vectors + 1] = dimensions and normalize_vector(item.values) or item.values
    end
  end
  return { vectors = vectors }
end

-- ---------------------------------------------------------------------------
-- Provider
-- ---------------------------------------------------------------------------

plugin.provider("google", {
  proxy = {
    countries = PROXY_COUNTRIES,
    direct_fallback = false,
    auto_pool = false,
  },

  credentials = {
    ui.credential_form {
      id = "api_key",
      label = t"google.api_key",
      ui.text(t"google.subtitle"),
      ui.link { t"google.open_studio", url = "https://aistudio.google.com/app/apikey" },
      ui.secret { bind = "api_key", label = t"google.api_key", required = true },
    },
    validate = function(_, data)
      local key = type(data.api_key) == "string" and data.api_key:match("^%s*(.-)%s*$") or ""
      if #key < 20 then
        error(errors.invalid_request("api_key: minimum 20 characters", { param = "api_key" }))
      end
      if key:find("%s") then
        error(errors.invalid_request("api_key must not contain whitespace", { param = "api_key" }))
      end
      return { api_key = key }
    end,
  },

  settings = {
    view = ui.settings_form {
      ui.multiselect {
        bind = "google_tools",
        label = t"google.builtin_tools",
        hint = t"google.builtin_tools_hint",
        options = {
          { "googleSearch", t"google.search" },
          { "codeExecution", t"google.code_execution" },
          { "urlContext", t"google.url_context" },
        },
      },
      ui.switch { bind = "mix_builtin_tools", label = t"google.mix_builtin_tools", hint = t"google.mix_builtin_tools_hint" },
      ui.switch {
        bind = "signature_in_tool_id",
        label = t"google.signature_in_tool_id",
        hint = t"google.signature_in_tool_id_hint",
      },
    },
    defaults = { google_tools = json.array({}), mix_builtin_tools = false, signature_in_tool_id = true },
    validate = function(_, values)
      for _, name in ipairs(values.google_tools or {}) do
        if not BUILTIN_TOOLS[name] then
          error(errors.invalid_request("unknown built-in tool " .. tostring(name), { param = "google_tools" }))
        end
      end
      return values
    end,
  },

  -- Google states a daily quota only when it is spent.
  meters = {
    daily_requests = { title = t"google.meter.daily_requests", unit = "requests", scope = "credential_model", window = "day" },
    daily_tokens = { title = t"google.meter.daily_tokens", unit = "input_tokens", scope = "credential_model", window = "day" },
  },

  models = list_models,

  chat = chat,
  embeddings = embeddings,
  images = images,
  speech = speech,
  transcriptions = transcriptions,

  test_credential = test_credential,
  test_model = test_model,
})
