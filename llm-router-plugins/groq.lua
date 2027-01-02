-- Groq API: chat and reasoning, Whisper transcription and translation,
-- Orpheus text-to-speech.
local plugin = require("plugin")
local ui = require("ui")
local errors = require("errors")
local encoding = require("encoding")
local attempt = require("attempt")
local openai = require("openai")
local t = ui.t

local ICON = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAYAAABzenr0AAAAAXNSR0IArs4c6QAAAERlWElmTU0AKgAAAAgAAYdpAAQAAAABAAAAGgAAAAAAA6ABAAMAAAABAAEAAKACAAQAAAABAAAAIKADAAQAAAABAAAAIAAAAACshmLzAAADLklEQVRYCb1XS0tVURhd2+sz83ozkihEssgEKwhLKHBSoVEkBRGEIRE1KAiCohILoX/QIG7kLAsiGggNehjVqAbWqMhBBIINyvKRN8R87NY62yMk0T2Pugu+s/c9j2+t7/v2t889JtNksAg60UBro7XSqmlxMMiHe2k9tH6apS3ALBKwgVce0uKSLhAsmkhMC23AP5/nTzjuor2n/S9yUcm3OMTlwRegyJ/Mn8vFIC5xQgJUc6U91xCnkQAtuPhpt6H1i7NBArTa48GSvTQJFC2hn1BK2iRArRYdcyRMVQLNjKOwKCQ/WiVAqYgGRV62DPbEVdiyCuD7CKuqJRUY1RIQDV7ay2GPdwGNLTCv+8JG7/FGEyDykjLY9k5gTzvw8a2zUMG7uMMLEHlxKezRi8DeY54X08+2/jERNv0RMiDywhLYI+eB/SeBRD4wNgy8eebCiXAMngGRFxTDHj4LHDjlyLXglP6hD67+6ohwbYhER7Xpyipc5PmFwKEzgAQUcK5zglpv9TqYFLvAzgFTk8D0T3ctwJrQ23Dek3vmj0cRHjzN1F8guXqdRD6UhbwEMDMNTLANlY13r2AedAPDn7Kui+wlUKTLV8HWbGS9vzC6KUeo+otc12dn3Lx8BVC/HUgyG5MZX+Jfx2AZEJGyULGS21YdbC1fH7VbgLWbHJlfDlE9ugXTfYVdMZ41et0eTIDuFLTIVDDVtpT7wLk0sGMfMzCrq3yh34G5eRnIjAYi1yPZS6C7fOSROSF2IsV019S7EkjR07su8hDkchNOgJ4QlIXNTUBllRPw/B4j74zyLogooJj7QWMzW7MAeHEf5kYHMP6N4cxnx1MZ7BA+A1oHVev5h2qrI0+TfOxrJHJJDC+AD9mGnez1lzDXuS+MsjUjRO7nRwIG/R9ZR7Xb0qS305n0JWDkcyxycUuAPhqCQSXmpmMe3+YuNxSXXJy9EtCjWTBQgfb6TLBNJoDPHgnQ51LwMsirMhEf4uyXAHW1PpdyDXFaCRAGaLu9WW4O4hLnb23Yx991tHDlkJfgkG9xiMuDnwH/t1StoW2jXaP9CzHyIV/yKd9e5Bw9/AJbLdk1AF6XFQAAAABJRU5ErkJggg=="

plugin.manifest {
  id = "theslopmachine/groq",
  name = "Groq",
  version = "7.1.0",
  api = "3.0",
  description = "Fast inference and audio API.",
  hosts = { "api.groq.com" },
  icon = ICON,
}

plugin.locales {
  en = {
    ["groq.subtitle"] = "Get your API key from the Groq console.",
    ["groq.open_console"] = "Open Groq Console",
    ["groq.api_key"] = "API key",
  },
  ru = {
    ["groq.subtitle"] = "Получите API-ключ в консоли Groq.",
    ["groq.open_console"] = "Открыть консоль Groq",
    ["groq.api_key"] = "API-ключ",
  },
}

local BASE_URL = "https://api.groq.com/openai/v1"

-- Groq durations: "2m59.56s", "7.66s", "250ms", "1h2m", or plain seconds.
local function seconds_of(raw)
  if type(raw) ~= "string" then return nil end
  local plain = tonumber(raw)
  if plain then return plain > 0 and math.ceil(plain) or nil end
  local scale = { h = 3600, m = 60, s = 1, ms = 0.001 }
  local total = 0
  for value, unit in raw:gmatch("([%d%.]+)(%a+)") do
    if tonumber(value) == nil or scale[unit] == nil then return nil end
    total = total + tonumber(value) * scale[unit]
  end
  return total > 0 and math.ceil(total) or nil
end

local function terms_error(model)
  return errors.permission("Groq model " .. tostring(model)
    .. " needs its terms accepted. No configured key's organization has accepted them. The org admin accepts them at "
    .. "https://console.groq.com/playground?model=" .. encoding.url.encode(tostring(model)))
end

local TERMS_ERROR = errors.permission("This Groq model needs its terms accepted. No configured key's organization has accepted them."
  .. " The org admin accepts them in the Groq playground: https://console.groq.com/playground")

local function upstream_code(response)
  local parsed = errors.try(function() return response:json() end)
  return type(parsed) == "table" and type(parsed.error) == "table" and parsed.error.code or nil
end

-- Only free keys are told to upgrade.
local function mark_free_tier(response, try)
  if string.lower(response.body or ""):find("upgrade to dev tier", 1, true) then
    try.credential:billing("free")
  end
end

-- A daily request limit is the "requests" meter: x-ratelimit-*-requests
-- always count per day. Every other 429 (tokens per minute or day) cools
-- the key for this model only.
local function rate_limited(response, try)
  local body = string.lower(response.body or "")
  local daily = body:find("per day", 1, true) ~= nil or body:find("daily", 1, true) ~= nil
  mark_free_tier(response, try)
  local wait = seconds_of(response:header("retry-after"))
    or seconds_of((response.body or ""):match("try again in ([%d%.hms]+)"))
    or seconds_of(response:header(daily and "x-ratelimit-reset-requests" or "x-ratelimit-reset-tokens"))
  if daily then
    try:observe("requests", { exhausted = true, resets_in = wait })
    return try:next_credential { reason = "daily requests spent", error = errors.quota("Groq daily request limit reached", { retry_after = wait }) }
  end
  wait = wait or 60
  return try:cool(wait, { reason = "rate limited", error = errors.rate_limit("Groq rate limit reached", { retry_after = wait }) })
end

-- The organization of the key has not accepted the model's terms: cool the
-- key for this model and try the next.
local function terms_or(default)
  return function(response, try)
    if upstream_code(response) == "model_terms_required" then
      return try:cool(nil, { reason = "model terms not accepted", error = TERMS_ERROR })
    end
    return default(response, try)
  end
end

local POLICY = attempt.policy {
  -- Monthly spend limits exist only on paid plans.
  [400] = terms_or(function(response, try)
    if upstream_code(response) == "blocked_api_access" then
      try.credential:billing("metered")
    end
    return try:fail(errors.from_response(response))
  end),
  [403] = terms_or(function(response, try) return try:next_proxy() end),
  [413] = function(response, try)
    mark_free_tier(response, try)
    return try:fail(errors.from_response(response))
  end,
  [429] = rate_limited,
  -- Capacity (flex 498, overload 503) belongs to the backend, not the key.
  [498] = "upstream_fault",
}

-- Router efforts onto Groq reasoning_effort (checked live 2026-11-12):
-- gpt-oss takes high, medium, low and always reasons; qwen3 adds none,
-- which is its default.
local function reasoning_of(model)
  local lower = string.lower(model)
  if lower:find("gpt%-oss") then
    return { efforts = { "high", "medium", "low" }, default_effort = "medium", enabled_by_default = true, mandatory = true }
  end
  if lower:find("qwen3", 1, true) then
    return { efforts = { "high", "medium", "low", "none" }, default_effort = "none", enabled_by_default = false }
  end
  return nil
end

-- Groq rejects every property it does not know, so the body keeps known
-- fields only. Earlier chain-of-thought goes back as `reasoning`.
local PASS_FIELDS = {
  "model", "messages", "stream", "stream_options", "tools", "tool_choice", "parallel_tool_calls",
  "max_completion_tokens", "temperature", "top_p", "n", "stop", "seed", "frequency_penalty",
  "presence_penalty", "logprobs", "top_logprobs", "response_format", "user", "service_tier", "reasoning_effort",
}
local MESSAGE_FIELDS = { "role", "content", "name", "tool_calls", "tool_call_id" }

local function groq_body(body, request)
  local effort = request.reasoning_effort
  local reasoning = reasoning_of(request.model)
  if effort ~= nil and reasoning then
    local supported = false
    for _, level in ipairs(reasoning.efforts) do
      if level == effort then supported = true end
    end
    if not supported then
      error(errors.invalid_request("reasoning_effort " .. effort .. " is not supported by model " .. request.model
        .. "; supported: " .. table.concat(reasoning.efforts, ", "), { param = "reasoning_effort" }))
    end
  end
  local out = {}
  for _, field in ipairs(PASS_FIELDS) do out[field] = body[field] end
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

local function has(list, value)
  for _, item in ipairs(list or {}) do
    if item == value then return true end
  end
  return false
end

local function card_of(entry)
  if not entry.active then return nil end
  local input, output = entry.input_modalities or {}, entry.output_modalities or {}
  local card = { name = entry.id, display_name = (entry.name ~= nil and entry.name ~= "") and entry.name or entry.id }
  if has(input, "audio") and (has(output, "text") or has(output, "transcription")) then
    -- Groq documents translation only for whisper-large-v3, not Turbo.
    card.serves = entry.id == "whisper-large-v3" and { "transcriptions", "translations" } or { "transcriptions" }
    card.input_modalities = { "audio" }
    card.output_modalities = { "text" }
    return card
  end
  if has(input, "text") and (has(output, "speech") or has(output, "audio")) then
    card.serves = { "speech" }
    card.input_modalities = { "text" }
    card.output_modalities = { "audio" }
    return card
  end
  if not (has(input, "text") and has(output, "text")) then return nil end
  local parameters = {}
  for _, name in ipairs(entry.supported_sampling_parameters or {}) do parameters[#parameters + 1] = name end
  if has(entry.supported_features, "tools") then
    parameters[#parameters + 1] = "tools"
    parameters[#parameters + 1] = "tool_choice"
  end
  if has(entry.supported_features, "json_mode") then parameters[#parameters + 1] = "response_format" end
  if has(entry.supported_features, "structured_outputs") then parameters[#parameters + 1] = "structured_outputs" end
  card.parameters = parameters
  if has(entry.supported_features, "reasoning") then
    card.reasoning = reasoning_of(entry.id) or { efforts = {} }
  end
  if tonumber(entry.context_window) and entry.context_window > 0 then card.context_window = entry.context_window end
  if tonumber(entry.max_completion_tokens) and entry.max_completion_tokens > 0 then card.max_output_tokens = entry.max_completion_tokens end
  card.input_modalities = has(input, "image") and { "text", "image" } or { "text" }
  card.output_modalities = { "text" }
  -- Prompt Guard models are classifiers on chat completions: one user
  -- message and no streaming. The listing marks them only by name.
  if entry.id:find("prompt-guard", 1, true) then
    card.stream = false
    card.max_messages = 1
  end
  return card
end

local function list_models(ctx)
  local credential = ctx.credentials:usable()[1]
  if credential == nil then return {} end
  local response = ctx.http:get(BASE_URL .. "/models", { bearer = credential.data.api_key })
  if not response.ok then error(errors.from_response(response)) end
  local cards = {}
  for _, entry in ipairs(response:json().data or {}) do
    local card = card_of(entry)
    if card then cards[#cards + 1] = card end
  end
  table.sort(cards, function(left, right) return left.name < right.name end)
  return cards
end

local ORPHEUS_VOICES = {
  ["canopylabs/orpheus-v1-english"] = { "austin", "autumn", "daniel", "diana", "hannah", "troy" },
  ["canopylabs/orpheus-arabic-saudi"] = { "abdullah", "aisha", "fahad", "lulwa", "noura", "sultan" },
}

-- Orpheus streams its WAV and leaves the RIFF and data sizes at 0xFFFFFFFF.
-- Strict decoders reject that, so the sizes are written from the length.
local function fix_wav_sizes(raw)
  if #raw < 44 or raw:sub(1, 4) ~= "RIFF" or raw:sub(9, 12) ~= "WAVE" then return raw end
  local position = 13
  while position + 7 <= #raw do
    local id = raw:sub(position, position + 3)
    local size = encoding.binary.unpack("<I4", raw, position + 4)
    if id == "data" then
      return "RIFF" .. encoding.binary.pack("<I4", #raw - 8) .. raw:sub(9, position + 3)
        .. encoding.binary.pack("<I4", #raw - (position + 7)) .. raw:sub(position + 8)
    end
    position = position + 8 + size
  end
  return raw
end

-- Orpheus takes WAV only, a voice of the model, and at most 200 characters.
-- English vocal directions go inline in brackets.
local function speech(ctx, request)
  local voices = ORPHEUS_VOICES[request.model]
  if voices == nil then
    error(errors.invalid_request("unsupported Groq speech model: " .. request.model, { param = "model" }))
  end
  if not has(voices, request.voice) then
    error(errors.invalid_request("voice " .. tostring(request.voice) .. " is not supported by " .. request.model
      .. "; supported: " .. table.concat(voices, ", "), { param = "voice" }))
  end
  if request.format ~= nil and request.format ~= "wav" then
    error(errors.invalid_request("Groq Orpheus supports only response_format=wav", { param = "response_format" }))
  end
  if request.speed ~= nil and request.speed ~= 1 then
    error(errors.invalid_request("Groq Orpheus does not support the speed parameter", { param = "speed" }))
  end
  local input = request.input
  if request.instructions ~= nil and request.instructions ~= "" then
    if request.model ~= "canopylabs/orpheus-v1-english" then
      error(errors.invalid_request("vocal directions are supported only by the English Orpheus model", { param = "instructions" }))
    end
    input = "[" .. request.instructions:gsub("^%[", ""):gsub("%]$", "") .. "] " .. input
  end
  if encoding.utf8.length(input) > 200 then
    error(errors.invalid_request("Groq Orpheus input is limited to 200 characters", { param = "input" }))
  end
  local response = ctx:attempt {
    cooldown = "model",
    policy = POLICY,
    send = function(try)
      return try.http:post(BASE_URL .. "/audio/speech", {
        bearer = try.credential.data.api_key,
        json = { model = request.model, input = input, voice = request.voice, response_format = "wav" },
        timeout = "5m",
      })
    end,
  }
  if #response.body == 0 then error(errors.upstream("Groq returned empty audio")) end
  return { audio = fix_wav_sizes(response.body), format = "wav" }
end

-- Model liveness without generation spend. Chat and Whisper: the model
-- metadata answers. Speech: an empty input is refused before generation,
-- with model_terms_required when the terms are not accepted.
local function test_model(ctx, model)
  local speech_family = model.family == "speech"
  local unknown = nil
  for _, credential in ipairs(ctx.credentials:usable()) do
    local response
    if speech_family then
      response = ctx.http:post(BASE_URL .. "/audio/speech", {
        bearer = credential.data.api_key, json = { model = model.name, input = "", voice = "" }, timeout = "15s",
      })
    else
      response = ctx.http:get(BASE_URL .. "/models/" .. model.name, { bearer = credential.data.api_key, timeout = "15s" })
    end
    local code = upstream_code(response)
    if code == "model_terms_required" then
      return "unhealthy", terms_error(model.name).message
    elseif response.ok or (speech_family and response.status == 400) then
      return "healthy", nil, "ok"
    elseif response.status == 404 then
      return "unhealthy", "model not found upstream"
    elseif response.status == 429 or code == "blocked_api_access" then
      return "limited", "quota exhausted"
    end
    unknown = unknown or ("status " .. tostring(response.status))
  end
  return "unknown", unknown or "no usable credential"
end

local groq = openai.provider {
  proxy = {},
  base_url = BASE_URL,
  serves = { "chat", "transcriptions", "speech" },
  cooldown = "model",
  policy = POLICY,
  rate_limit_meters = true,
  request = groq_body,

  credentials = {
    ui.credential_form { id = "api_key", label = t"groq.api_key",
      ui.text(t"groq.subtitle"),
      ui.link { t"groq.open_console", url = "https://console.groq.com/keys" },
      ui.secret { bind = "api_key", label = t"groq.api_key", required = true } },
    validate = function(ctx, data)
      local key = type(data.api_key) == "string" and data.api_key:match("^%s*(.-)%s*$") or ""
      if #key < 20 then error(errors.invalid_request("api_key: minimum 20 characters", { param = "api_key" })) end
      return { api_key = key }
    end,
  },

  models = false,
  speech = speech,
  test_model = test_model,
}
-- The Groq listing carries fields the kit cards do not read.
groq.models = list_models
plugin.provider("groq", groq)
