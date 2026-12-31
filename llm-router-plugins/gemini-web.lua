-- Gemini web chat (gemini.google.com) with your Google account through a
-- headless browser in Docker: streaming, thinking, tools, images and files.
--
-- Google moved Gemini web chat to WebChannel (processSession) on
-- geminiweb-pa.clients6.google.com with dynamic X-Server-Token, X-Goog-Api-Key
-- and SAPISIDHASH headers. The gemini-web-egress container
-- (github.com/TheSlopMachine/gemini-web-egress) keeps one headless Chromium
-- context per account on gemini.google.com and drives the real page, so
-- Google's own frontend handles processSession, cookie rotation, and uploads.
local plugin = require("plugin")
local ui = require("ui")
local errors = require("errors")
local json = require("json")
local encoding = require("encoding")
local crypto = require("crypto")
local time = require("time")
local prompt_tools = require("theslopmachine/prompt-tools")
local t = ui.t

plugin.manifest {
  id = "theslopmachine/gemini-web",
  name = "Gemini Web",
  version = "2.3.0",
  api = "3.0",
  description = "Gemini models via web chat.",
  license = "MIT",
  icon = "https://www.gstatic.com/lamda/images/gemini_sparkle_4g_512_lt_f94943af3be039176192d.png",
  hosts = {
    "gemini.google.com",
    "geminiweb-pa.clients6.google.com",
    "accounts.google.com",
    "www.google.com",
    "apis.google.com",
    "play.google.com",
    "*.gstatic.com",
    "fonts.googleapis.com",
    "lh3.googleusercontent.com",
    "content-push.googleapis.com",
    "push.clients6.google.com",
    "ogads-pa.clients6.google.com",
    "waa-pa.clients6.google.com",
    "jnn-pa.googleapis.com",
    "signaler-pa.clients6.google.com",
    "optimizationguide-pa.googleapis.com",
  },
  docker = {
    images = {
      egress = "ghcr.io/theslopmachine/gemini-web-egress:v1.0.6@sha256:5963fb960214a2ae82c5ea5d5a5010e0dc0c60985ea90d4300a918b3c90954e4",
    },
    limits = { memory = "1536MiB", cpu = 2, pids = 2048, containers = 1 },
  },
  libraries = {
    ["theslopmachine/prompt-tools"] = "^1.0",
  },
}

plugin.locales {
  en = {
    ["gemini.sign_in"] = "Sign in",
    ["gemini.sign_in.subtitle"] = "Sign in at gemini.google.com and copy your session cookies.",
    ["gemini.sign_in.open"] = "Open Gemini",
    ["gemini.sign_in.submit"] = "Sign in",
    ["gemini.hint.header"] = "In DevTools, open Network, click a batchexecute request, and paste its cookie header or Copy as cURL.",
    ["gemini.field.label"] = "Label (optional)",
    ["gemini.field.cookie_header"] = "Cookie header or cURL",
    ["gemini.meter.daily_model"] = "Daily model limit",
    ["gemini.error.missing_psid"] = "Paste a cookie header or cURL command containing __Secure-1PSID.",
    ["gemini.error.invalid_cookie"] = "Cookie values cannot contain line breaks.",
    ["gemini.error.auth"] = "Gemini rejected these cookies. Copy fresh cookies and try again.",
    ["gemini.error.blocked"] = "Gemini blocked this request from the current network. Try again later.",
    ["gemini.error.timeout"] = "Gemini took too long to load. Try again.",
    ["gemini.error.unavailable"] = "Gemini did not answer. Try again.",
  },
  ru = {
    ["gemini.sign_in"] = "Вход",
    ["gemini.sign_in.subtitle"] = "Войдите на gemini.google.com и скопируйте cookie сессии.",
    ["gemini.sign_in.open"] = "Открыть Gemini",
    ["gemini.sign_in.submit"] = "Войти",
    ["gemini.hint.header"] = "В DevTools откройте Network, выберите запрос batchexecute и вставьте заголовок cookie или Copy as cURL.",
    ["gemini.field.label"] = "Название (необязательно)",
    ["gemini.field.cookie_header"] = "Заголовок Cookie или cURL",
    ["gemini.meter.daily_model"] = "Дневной лимит модели",
    ["gemini.error.missing_psid"] = "Вставьте заголовок cookie или команду cURL с __Secure-1PSID.",
    ["gemini.error.invalid_cookie"] = "Значения cookie не должны содержать перенос строки.",
    ["gemini.error.auth"] = "Gemini отклонил эти cookie. Скопируйте свежие cookie и повторите попытку.",
    ["gemini.error.blocked"] = "Gemini заблокировал запрос из этой сети. Повторите позже.",
    ["gemini.error.timeout"] = "Gemini слишком долго загружался. Повторите попытку.",
    ["gemini.error.unavailable"] = "Gemini не ответил. Повторите попытку.",
  },
}

local APP_URL = "https://gemini.google.com/app"
local PORT = 8791
local EGRESS_TIMEOUT = "3m"
local STREAM_TIMEOUT = "15m"
local CHAT_SESSION_TTL_SECONDS = 900
local CHAT_SESSION_INDEX_KEY = "_active"
-- Keep storage TTL longer than the 1d background refresh job so entries stay
-- warm across the refresh boundary.
local MODEL_CATALOG_TTL = "36h"
local MAX_EXTRA_COOKIES = 64
local MAX_ATTACHMENT_BYTES = 15 * 1024 * 1024
local MAX_TOTAL_ATTACHMENT_BYTES = 25 * 1024 * 1024

-- Gemini is served in most countries (not RU, BY, CN, IR and a few others).
local PROXY_COUNTRIES =
  { "US", "DE", "FR", "GB", "NL", "CA", "SG", "JP", "IN", "BR", "PL", "ID", "TR", "SE", "IT", "ES", "KR", "AU" }

local MODEL_SPECS = {
  ["gemini-auto"] = {
    name = "gemini-auto",
    display_name = "Gemini Auto",
    description = "Adapts to your prompt.",
    input_modalities = { "text", "image", "file" },
    output_modalities = { "text" },
    parameters = { "tools", "tool_choice", "parallel_tool_calls", "reasoning", "reasoning_effort" },
    reasoning = { efforts = { "high", "medium", "low" }, default_effort = "low", enabled_by_default = true },
    rank = { like = "gemini-2.5-flash" },
    egress_model = "gemini-auto",
  },
  ["gemini-helium"] = {
    name = "gemini-helium",
    display_name = "Gemini Helium",
    description = "Everyday tasks.",
    input_modalities = { "text", "image", "file" },
    output_modalities = { "text" },
    parameters = { "tools", "tool_choice", "parallel_tool_calls", "reasoning", "reasoning_effort" },
    reasoning = { efforts = { "high", "medium", "low" }, default_effort = "low", enabled_by_default = true },
    rank = { like = "gemini-2.5-flash" },
    egress_model = "gemini-helium",
  },
  ["gemini-neon"] = {
    name = "gemini-neon",
    display_name = "Gemini Neon",
    description = "Deep analysis.",
    input_modalities = { "text", "image", "file" },
    output_modalities = { "text" },
    parameters = { "tools", "tool_choice", "parallel_tool_calls", "reasoning", "reasoning_effort" },
    reasoning = { efforts = { "high", "medium", "low" }, default_effort = "medium", enabled_by_default = true },
    rank = { like = "gemini-2.5-pro" },
    egress_model = "gemini-neon",
  },
  ["gemini-carbon"] = {
    name = "gemini-carbon",
    display_name = "Gemini Carbon",
    description = "Code and complex tasks.",
    input_modalities = { "text", "image", "file" },
    output_modalities = { "text" },
    parameters = { "tools", "tool_choice", "parallel_tool_calls", "reasoning", "reasoning_effort" },
    reasoning = { efforts = { "high", "medium", "low" }, default_effort = "high", enabled_by_default = true },
    rank = { like = "gemini-2.5-pro" },
    egress_model = "gemini-carbon",
  },
}

local MODEL_SPEC_MAP = MODEL_SPECS

local MIME_EXTENSIONS = {
  ["image/png"] = "png",
  ["image/jpeg"] = "jpg",
  ["image/webp"] = "webp",
  ["image/gif"] = "gif",
  ["application/pdf"] = "pdf",
  ["text/plain"] = "txt",
  ["text/markdown"] = "md",
  ["text/csv"] = "csv",
  ["application/json"] = "json",
}

local EXTENSION_MIMES = {
  png = "image/png",
  jpg = "image/jpeg",
  jpeg = "image/jpeg",
  webp = "image/webp",
  gif = "image/gif",
  pdf = "application/pdf",
  txt = "text/plain",
  md = "text/markdown",
  csv = "text/csv",
  json = "application/json",
}

local PROBE_PNG_DATA_URL =
  "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

local function trim(value)
  if type(value) ~= "string" then return "" end
  return (string.gsub(value, "^%s*(.-)%s*$", "%1"))
end

local function excerpt(text, size)
  return string.sub(text or "", 1, size or 300)
end

local function contains(text, needle)
  if type(text) ~= "string" or type(needle) ~= "string" then return false end
  return string.find(text, needle, 1, true) ~= nil
end

local function starts_with(text, prefix)
  if type(text) ~= "string" or type(prefix) ~= "string" then return false end
  return string.sub(text, 1, #prefix) == prefix
end

local function has_line_break(value)
  return contains(value, "\r") or contains(value, "\n")
end

local function decode_json(text)
  local ok, decoded = pcall(json.decode, text or "")
  if ok and type(decoded) == "table" then return decoded end
  return nil
end

local function now()
  return math.floor(time.now())
end

-- ---------------------------------------------------------------------------
-- Outcomes
-- ---------------------------------------------------------------------------

local function problem(kind, message, extra)
  local result = extra or {}
  result.kind = kind
  result.message = message
  return result
end

local LIMIT_KINDS = { risk = true, challenge = true, rate = true, quota = true, model_limit = true, blocked = true }

local function call_error(issue)
  local kind = issue.kind
  if kind == "transport" and issue.failure ~= nil then return issue.failure end
  if LIMIT_KINDS[kind] then return errors.rate_limit(issue.message) end
  if kind == "auth" or kind == "invalid_credentials" then return errors.authentication(issue.message) end
  if kind == "bad_request" then return errors.invalid_request(issue.message) end
  if kind == "not_found" then return errors.model_not_found(issue.message) end
  return errors.upstream(issue.message)
end

local function egress_issue(code, message)
  local detail = type(message) == "string" and message ~= "" and message or tostring(code)
  if code == "auth_required" then
    return problem("auth", detail)
  end
  if code == "risk_challenge" then
    return problem("challenge", "Gemini held the browser request (" .. tostring(code) .. "): " .. detail)
  end
  if code == "timeout" then
    return problem("timeout", "Gemini timed out loading the page: " .. detail)
  end
  if code == "model_limit" then
    return problem("model_limit", detail)
  end
  if code == "bad_request" then
    return problem("bad_request", detail)
  end
  return problem("server", "Gemini browser " .. tostring(code) .. ": " .. detail)
end

local function response_egress_issue(response)
  local code = response:header("x-egress-error")
  if code == nil then return nil end
  local decoded = decode_json(response.body)
  local message = decoded and type(decoded.error) == "table" and decoded.error.message or excerpt(response.body, 300)
  return egress_issue(code, message)
end

-- ---------------------------------------------------------------------------
-- Cookies and credentials
-- ---------------------------------------------------------------------------

local function extract_quoted_arg(text, start_index)
  local pos = start_index
  while pos <= #text and string.match(string.sub(text, pos, pos), "%s") do
    pos = pos + 1
  end
  local quote = string.sub(text, pos, pos)
  if quote == "'" or quote == '"' then
    pos = pos + 1
    local buf = {}
    while pos <= #text do
      local ch = string.sub(text, pos, pos)
      if quote == '"' and ch == "\\" and pos < #text then
        buf[#buf + 1] = string.sub(text, pos + 1, pos + 1)
        pos = pos + 2
      elseif ch == quote then
        return table.concat(buf), pos + 1
      else
        buf[#buf + 1] = ch
        pos = pos + 1
      end
    end
    return table.concat(buf), pos
  end
  local value = string.match(string.sub(text, pos), "^([^%s]+)")
  if value == nil then return nil, pos end
  return value, pos + #value
end

local function extract_cookie_from_curl(raw)
  local text = raw
  -- Normalize Windows cmd "Copy as cURL (cmd)" continuations and caret escapes.
  if string.match(string.lower(text), "^curl%.exe%s") or contains(text, '^"') then
    text = string.gsub(text, "%^[ \t]*\r?\n", " ")
    text = string.gsub(text, "%^([\"&%%^|<>])", "%1")
  end
  text = string.gsub(text, "\\[ \t]*\r?\n", " ")
  local pos = 1
  while pos <= #text do
    local s, e, flag = string.find(text, "%s(%-%-?[%a-]+)%s+", pos)
    if s == nil then break end
    if flag == "-b" or flag == "--cookie" then
      local value = extract_quoted_arg(text, e + 1)
      if value ~= nil and value ~= "" then return value end
    elseif flag == "-H" or flag == "--header" then
      local value, next_pos = extract_quoted_arg(text, e + 1)
      if value ~= nil and starts_with(string.lower(trim(value)), "cookie:") then
        return trim(string.sub(trim(value), 8))
      end
      pos = math.max(e + 1, next_pos)
    else
      pos = e + 1
    end
  end
  return nil
end

local function is_valid_cookie_name(name)
  return name ~= "" and string.match(name, "^[!#$%%&'*+%-%.^_`|~0-9A-Za-z]+$") ~= nil
end

local function parse_cookie_header(raw)
  if type(raw) ~= "string" then return nil, "missing cookie header" end
  local cleaned = trim(raw)
  if cleaned == "" then return nil, "missing cookie header" end
  local lower_cleaned = string.lower(cleaned)
  if string.match(lower_cleaned, "^curl%.exe%s") or string.match(lower_cleaned, "^curl%s") then
    local extracted = extract_cookie_from_curl(cleaned)
    if extracted == nil or trim(extracted) == "" then
      return nil, "missing cookie header in curl command"
    end
    cleaned = trim(extracted)
  elseif starts_with(lower_cleaned, "cookie:") then
    cleaned = trim(string.sub(cleaned, 8))
  end
  if cleaned == "" then return nil, "missing cookie header" end
  local psid = ""
  local psidts = ""
  local extras = {}
  local count = 0
  local normalized = string.gsub(cleaned, "[\r\n]+", ";")
  for segment in string.gmatch(normalized, "[^;]+") do
    local entry = trim(segment)
    if entry ~= "" then
      local equals = string.find(entry, "=", 1, true)
      if equals ~= nil then
        local name = trim(string.sub(entry, 1, equals - 1))
        local value = trim(string.sub(entry, equals + 1))
        if has_line_break(name) or has_line_break(value) then
          return nil, "invalid cookie value"
        end
        if name == "__Secure-1PSID" then
          psid = value
        elseif name == "__Secure-1PSIDTS" then
          psidts = value
        elseif is_valid_cookie_name(name) and value ~= "" and count < MAX_EXTRA_COOKIES then
          if extras[name] == nil then count = count + 1 end
          extras[name] = value
        end
      end
    end
  end
  if psid == "" then return nil, "missing __Secure-1PSID" end
  local parsed = { psid = psid }
  if psidts ~= "" then parsed.psidts = psidts end
  if next(extras) ~= nil then parsed.extra_cookies = extras end
  return parsed, nil
end

local function normalize_account_data(data)
  if type(data) ~= "table" then return nil, "invalid credential data" end
  local psid = trim(data.psid)
  if psid == "" then return nil, "missing __Secure-1PSID" end
  if has_line_break(psid) then return nil, "invalid __Secure-1PSID" end
  local normalized = { psid = psid }
  local psidts = trim(data.psidts)
  if psidts ~= "" then
    if has_line_break(psidts) then return nil, "invalid __Secure-1PSIDTS" end
    normalized.psidts = psidts
  end
  if type(data.extra_cookies) == "table" then
    local extras = {}
    local count = 0
    for name, value in pairs(data.extra_cookies) do
      if type(name) == "string" and name ~= "" and name ~= "__Secure-1PSID" and name ~= "__Secure-1PSIDTS"
        and type(value) == "string" and count < MAX_EXTRA_COOKIES then
        if has_line_break(name) then return nil, "invalid cookie name" end
        local trimmed = trim(value)
        if trimmed ~= "" then
          if has_line_break(trimmed) then return nil, "invalid cookie " .. name end
          extras[name] = trimmed
          count = count + 1
        end
      end
    end
    if next(extras) ~= nil then normalized.extra_cookies = extras end
  end
  local label = trim(data.account_label)
  if label ~= "" then normalized.account_label = label end
  return normalized, nil
end

local function account_label(data)
  if type(data) ~= "table" then return "Gemini" end
  local label = trim(data.account_label)
  if label ~= "" then return label end
  local psid = type(data.psid) == "string" and data.psid or ""
  if #psid >= 6 then return "Gemini (" .. string.sub(psid, -6) .. ")" end
  return "Gemini"
end

local function account_key(account)
  return string.sub(account.psid, -24)
end

local function cookies_list(account, saved_cookies)
  if type(saved_cookies) == "table" and #saved_cookies > 0 then
    return saved_cookies
  end
  local list = {
    { name = "__Secure-1PSID", value = account.psid, domain = ".google.com", path = "/", secure = true, http_only = true },
  }
  if account.psidts ~= nil then
    list[#list + 1] = { name = "__Secure-1PSIDTS", value = account.psidts, domain = ".google.com", path = "/", secure = true, http_only = true }
  end
  for name, value in pairs(account.extra_cookies or {}) do
    list[#list + 1] = { name = name, value = value, domain = ".google.com", path = "/", secure = true }
  end
  return list
end

local function session_store(ctx)
  return ctx.storage("session")
end

local function model_catalog_store(ctx)
  return ctx.storage("model_catalog")
end

local function psid_hash(account)
  return crypto.sha256(account.psid, "hex")
end

local function clear_credential_caches(ctx, credential_id)
  if credential_id == nil then return end
  session_store(ctx):delete(credential_id)
  model_catalog_store(ctx):delete(credential_id)
end

local function save_cookies(ctx, credential_id, cookies)
  if credential_id == nil or type(cookies) ~= "table" or #cookies == 0 then return end
  session_store(ctx):set(credential_id, { cookies = cookies, updated_at = now() })
end

-- ---------------------------------------------------------------------------
-- Container
-- ---------------------------------------------------------------------------

local function server(ctx)
  return ctx.docker:container("gemini", {
    image = "egress",
    ports = { PORT },
    restart = "on_failure",
    health = {
      command = { "node", "-e", "fetch('http://127.0.0.1:" .. PORT .. "/health').then((r) => process.exit(r.ok ? 0 : 1), () => process.exit(1))" },
      interval = "5s",
      timeout = "5s",
      start_period = "10s",
      retries = 12,
    },
  })
end

local RETRYABLE_TRANSPORT_REASONS = {
  early_eof = true,
  unexpected_eof = true,
  connection_reset = true,
  broken_pipe = true,
  connection_refused = true,
}

local function is_retryable_container_failure(failure, retry_disconnect)
  if failure == nil then return false end
  if errors.is(failure, "docker") and (failure.reason == "not_running" or failure.reason == "not_found") then
    return true
  end
  return retry_disconnect == true
    and errors.is(failure, "transport")
    and RETRYABLE_TRANSPORT_REASONS[failure.reason] == true
end

local function container_post(ctx, path, payload, options, retry_disconnect)
  local container = server(ctx)
  options.json = payload
  local response, failure = errors.try(function()
    return container:http(PORT):post(path, options)
  end)
  if is_retryable_container_failure(failure, retry_disconnect) then
    response, failure = errors.try(function()
      container:up { port = PORT, timeout = "60s" }
      return container:http(PORT):post(path, options)
    end)
  end
  if failure then
    return nil, problem("transport", failure.message, { failure = failure })
  end
  return response, nil
end

local function verify_session(ctx, credential_id, account, fresh, discover_models)
  local saved = credential_id and not fresh and session_store(ctx):get(credential_id) or nil
  local saved_cookies = saved and (saved.cookies or saved.jar) or nil
  local response, issue = container_post(ctx, "/verify", {
    account = account_key(account),
    cookies = cookies_list(account, saved_cookies),
    fresh = fresh == true,
    discover_models = discover_models ~= false,
  }, { timeout = EGRESS_TIMEOUT }, true)
  if issue ~= nil then return nil, issue end
  local egress = response_egress_issue(response)
  if egress ~= nil then
    if egress.kind == "auth" and credential_id ~= nil then
      model_catalog_store(ctx):delete(credential_id)
    end
    return nil, egress
  end
  local decoded = decode_json(response.body)
  if response.status ~= 200 or decoded == nil or decoded.signed_in ~= true then
    if credential_id ~= nil then
      model_catalog_store(ctx):delete(credential_id)
    end
    return nil, problem("auth", "Gemini rejected these cookies")
  end
  if type(decoded.cookies) == "table" and credential_id ~= nil then
    save_cookies(ctx, credential_id, decoded.cookies)
  end
  return decoded, nil
end

-- ---------------------------------------------------------------------------
-- Attachments
-- ---------------------------------------------------------------------------

local function parse_data_url(url)
  if type(url) ~= "string" then return nil, nil, "missing URL" end
  if starts_with(url, "http://") or starts_with(url, "https://") then
    return nil, nil, "remote image URLs are not supported; pass a data: URL"
  end
  local mime, payload = string.match(url, "^data:([^;,]+);base64,(.+)$")
  if mime == nil or payload == nil then
    return nil, nil, "only base64 data: URLs are supported"
  end
  local decoded_ok, bytes = pcall(encoding.base64.decode, payload)
  if not decoded_ok or type(bytes) ~= "string" or bytes == "" then
    return nil, nil, "invalid base64 attachment data"
  end
  return string.lower(mime), payload, #bytes
end

local function infer_mime(filename)
  if type(filename) ~= "string" then return "application/octet-stream" end
  local extension = string.match(string.lower(filename), "%.([a-z0-9]+)$")
  if extension ~= nil and EXTENSION_MIMES[extension] ~= nil then
    return EXTENSION_MIMES[extension]
  end
  return "application/octet-stream"
end

local function default_filename(mime, index)
  local extension = MIME_EXTENSIONS[mime] or "bin"
  return "attachment_" .. tostring(index) .. "." .. extension
end

local function extract_attachments(messages)
  local attachments = {}
  local total_bytes = 0
  for _, message in ipairs(messages or {}) do
    if type(message.content) == "table" then
      for _, part in ipairs(message.content) do
        local index = #attachments + 1
        if part.type == "image_url" then
          local url = type(part.image_url) == "table" and part.image_url.url or nil
          local mime, base64_data, size_or_err = parse_data_url(url)
          if base64_data == nil then
            error(errors.invalid_request(size_or_err, { param = "messages" }))
          end
          if size_or_err > MAX_ATTACHMENT_BYTES then
            error(errors.invalid_request("image exceeds 15 MiB limit", { param = "messages" }))
          end
          total_bytes = total_bytes + size_or_err
          attachments[index] = {
            mime_type = mime,
            filename = default_filename(mime, index),
            data_base64 = base64_data,
          }
        elseif part.type == "file" then
          local file = type(part.file) == "table" and part.file or {}
          local raw = file.file_data
          local mime, base64_data, size_or_err
          if type(raw) == "string" and starts_with(raw, "data:") then
            mime, base64_data, size_or_err = parse_data_url(raw)
          else
            error(errors.invalid_request("file_data must be a base64 data: URL", { param = "messages" }))
          end
          if base64_data == nil then
            error(errors.invalid_request(size_or_err, { param = "messages" }))
          end
          if size_or_err > MAX_ATTACHMENT_BYTES then
            error(errors.invalid_request("file exceeds 15 MiB limit", { param = "messages" }))
          end
          total_bytes = total_bytes + size_or_err
          local filename = type(file.filename) == "string" and file.filename ~= "" and file.filename or default_filename(mime, index)
          attachments[index] = {
            mime_type = mime,
            filename = filename,
            data_base64 = base64_data,
          }
        elseif part.type == "input_audio" then
          error(errors.invalid_request("audio inputs are not supported by Gemini Web", { param = "messages" }))
        end
        if total_bytes > MAX_TOTAL_ATTACHMENT_BYTES then
          error(errors.invalid_request("attachments exceed 25 MiB total limit", { param = "messages" }))
        end
      end
    end
  end
  return attachments
end

-- ---------------------------------------------------------------------------
-- Chat sessions
-- ---------------------------------------------------------------------------

local function chat_sessions(ctx)
  return ctx.storage("chat_session")
end

local function load_chat_session(ctx, session_id, credential_id, model)
  if type(session_id) ~= "string" or session_id == "" then return nil end
  local saved = chat_sessions(ctx):get(session_id)
  if type(saved) ~= "table" then return nil end
  if saved.expires_at == nil or saved.expires_at <= now() then return nil end
  if saved.credential_id ~= credential_id or saved.model ~= model then return nil end
  if type(saved.conversation_id) ~= "string" or saved.conversation_id == "" then return nil end
  return saved
end

local function update_chat_index(ctx, session_id, entry)
  chat_sessions(ctx):update(CHAT_SESSION_INDEX_KEY, function(active)
    if type(active) ~= "table" then active = {} end
    if entry == nil then
      active[session_id] = nil
    else
      active[session_id] = {
        conversation_id = entry.conversation_id,
        credential_id = entry.credential_id,
        expires_at = entry.expires_at,
      }
    end
    return json.object(active), CHAT_SESSION_TTL_SECONDS * 2
  end)
end

local function save_chat_session(ctx, session_id, credential_id, conversation_id, conversation_url, model)
  if type(session_id) ~= "string" or session_id == "" then return end
  local entry = {
    conversation_id = conversation_id,
    conversation_url = conversation_url or (APP_URL .. "/" .. conversation_id),
    credential_id = credential_id,
    model = model,
    expires_at = now() + CHAT_SESSION_TTL_SECONDS,
  }
  chat_sessions(ctx):set(session_id, entry, CHAT_SESSION_TTL_SECONDS * 2)
  update_chat_index(ctx, session_id, entry)
end

local function delete_chat_session(ctx, session_id)
  if type(session_id) ~= "string" or session_id == "" then return end
  chat_sessions(ctx):delete(session_id)
  update_chat_index(ctx, session_id, nil)
end

local function delta_messages_of(messages)
  local last_assistant = 0
  for i = #messages, 1, -1 do
    if messages[i].role == "assistant" then
      last_assistant = i
      break
    end
  end
  if last_assistant == 0 or last_assistant >= #messages then return nil end
  local delta = {}
  for i = last_assistant + 1, #messages do
    delta[#delta + 1] = messages[i]
  end
  return delta
end

local function delete_chat(ctx, credential_id, account, conversation_id)
  if type(conversation_id) ~= "string" or conversation_id == "" then return end
  local saved = session_store(ctx):get(credential_id)
  local response, issue = container_post(ctx, "/delete", {
    account = account_key(account),
    cookies = cookies_list(account, saved and saved.cookies or nil),
    conversation_id = conversation_id,
    detach = true,
  }, { timeout = "15s" }, true)
  if issue ~= nil or response.status ~= 202 then
    ctx.log:warn("chat not deleted", {
      status = response and response.status or nil,
      detail = issue and issue.message or excerpt(response.body, 200),
    })
  end
end

-- ---------------------------------------------------------------------------
-- Completion and account loop
-- ---------------------------------------------------------------------------

local function run_completion(ctx, credential_id, account, model, request, tool_context, sink, reused_chat, fresh_cookies)
  local session_id = ctx.session and ctx.session.id or nil
  local can_reuse = tool_context == nil and type(session_id) == "string" and session_id ~= ""
  local messages = reused_chat ~= nil and reused_chat.messages or request.messages
  local attachments = extract_attachments(messages)
  local saved_session = not fresh_cookies and session_store(ctx):get(credential_id) or nil
  local saved_cookies = saved_session and (saved_session.cookies or saved_session.jar) or nil
  local spec = MODEL_SPEC_MAP[model]

  local payload = {
    account = account_key(account),
    cookies = cookies_list(account, saved_cookies),
    prompt = prompt_tools.format_messages(messages, tool_context, { prefer_fenced_json = true }),
    model = spec and spec.egress_model or model,
    reasoning_effort = request.reasoning_effort,
    conversation_url = reused_chat and reused_chat.conversation_url or nil,
    attachments = #attachments > 0 and json.array(attachments) or nil,
  }

  local response, transport_issue = container_post(ctx, "/chat", payload, {
    stream = true,
    timeout = STREAM_TIMEOUT,
  })
  if transport_issue ~= nil then return nil, transport_issue end
  if response.status ~= 200 then
    return nil, response_egress_issue(response) or problem("server", "Gemini browser answered " .. tostring(response.status) .. ": " .. excerpt(response.body, 240))
  end

  local state = { finished = false, conversation_id = nil, conversation_url = nil, issue = nil }
  local _, read_failure = errors.try(function()
    for event in response:events("sse") do
      local data = decode_json(event.data)
      if data ~= nil then
        if event.event == "reasoning" and type(data.delta) == "string" and data.delta ~= "" then
          sink("reasoning", data.delta)
        elseif event.event == "content" and type(data.delta) == "string" and data.delta ~= "" then
          sink("content", data.delta)
        elseif event.event == "meta" then
          if type(data.conversation_id) == "string" then state.conversation_id = data.conversation_id end
          if type(data.conversation_url) == "string" then state.conversation_url = data.conversation_url end
        elseif event.event == "error" then
          state.issue = egress_issue(data.code or "generation_failed", data.message)
          break
        elseif event.event == "done" then
          state.finished = true
          if type(data.cookies) == "table" then save_cookies(ctx, credential_id, data.cookies) end
          break
        end
      end
    end
  end)

  local keep_chat = can_reuse and state.finished and state.issue == nil and type(state.conversation_id) == "string"
  if keep_chat then
    save_chat_session(ctx, session_id, credential_id, state.conversation_id, state.conversation_url, model)
  else
    if reused_chat ~= nil then delete_chat_session(ctx, session_id) end
    if type(state.conversation_id) == "string" then
      delete_chat(ctx, credential_id, account, state.conversation_id)
    end
  end

  if state.issue ~= nil then return nil, state.issue end
  if read_failure ~= nil and not state.finished then
    return nil, problem("transport", read_failure.message, { failure = read_failure })
  end
  if not state.finished then
    return nil, problem("server", "the Gemini stream ended before the answer finished")
  end
  return nil, nil
end

local function attempt(ctx, credential, account, model, request, tool_context, output)
  local reused_chat = nil
  if tool_context == nil then
    local saved = load_chat_session(ctx, ctx.session and ctx.session.id, credential.id, model)
    local delta = saved ~= nil and delta_messages_of(request.messages) or nil
    if saved ~= nil and delta ~= nil then
      reused_chat = {
        conversation_id = saved.conversation_id,
        conversation_url = saved.conversation_url,
        messages = delta,
      }
    end
  end

  local usage, completion_issue = run_completion(ctx, credential.id, account, model, request, tool_context, output.sink, reused_chat, false)
  if completion_issue == nil or output.delivered() then
    return usage, completion_issue
  end
  if reused_chat ~= nil and completion_issue.kind ~= "auth" and completion_issue.kind ~= "challenge" and completion_issue.kind ~= "model_limit" then
    output.reset()
    usage, completion_issue = run_completion(ctx, credential.id, account, model, request, tool_context, output.sink, nil, false)
    if completion_issue == nil or output.delivered() then
      return usage, completion_issue
    end
  end
  if completion_issue.kind ~= "auth" and completion_issue.kind ~= "challenge" then
    return usage, completion_issue
  end
  local first_kind = completion_issue.kind
  output.reset()
  usage, completion_issue = run_completion(ctx, credential.id, account, model, request, tool_context, output.sink, nil, first_kind == "auth")
  if completion_issue ~= nil and completion_issue.kind == first_kind then
    completion_issue.kind = first_kind == "auth" and "invalid_credentials" or "risk"
  end
  return usage, completion_issue
end

local function serve(ctx, request, output, tool_context)
  local probe = ctx.kind == "test"
  local model = request.model
  local tried, limited, last_issue = 0, 0, nil
  for _, credential in ipairs(ctx.credentials:usable()) do
    local account = normalize_account_data(credential.data)
    local limit = ctx.usage:meter("daily_model", { credential = credential.id, model = model })
    if account ~= nil and limit ~= nil and limit.exhausted then
      limited = limited + 1
    elseif account ~= nil then
      tried = tried + 1
      output.reset()
      local usage, issue = attempt(ctx, credential, account, model, request, tool_context, output)
      if issue == nil then
        if not probe then credential:stick() end
        return usage
      end
      last_issue = issue
      if output.delivered() then error(call_error(issue)) end
      if probe then
        if not (LIMIT_KINDS[issue.kind] or issue.kind == "auth" or issue.kind == "invalid_credentials") then
          error(call_error(issue))
        end
      elseif issue.kind == "model_limit" then
        if contains(string.lower(issue.message or ""), "higher gemini plan") then
          model_catalog_store(ctx):delete(credential.id)
        end
        limited = limited + 1
        credential:observe("daily_model", { exhausted = true, model = model })
        ctx.log:info("model limit reached", { credential_id = credential.id, model = model })
      elseif LIMIT_KINDS[issue.kind] then
        credential:cool(nil, { reason = issue.kind })
        ctx.log:info("credential cooled", { credential_id = credential.id, reason = issue.kind, detail = issue.message })
      elseif issue.kind == "invalid_credentials" or issue.kind == "auth" then
        credential:reject("invalid_credentials")
      else
        error(call_error(issue))
      end
    end
  end
  if tried == 0 and limited > 0 then
    error(errors.rate_limit("every Gemini account reached today's limit for " .. model .. ": pick another model"))
  end
  if tried == 0 then
    error(errors.rate_limit("no Gemini account is available: sign one in or wait until one returns"))
  end
  local reason = last_issue.kind == "risk" and "Gemini blocked the request" or last_issue.message
  error(errors.rate_limit("no Gemini account accepted the request: " .. reason))
end

local function chat(ctx, request, reply)
  prompt_tools.run_chat(ctx, request, reply, {
    provider_name = "Gemini Web",
    execute = function(current_request, output, tool_context)
      return serve(ctx, current_request, output, tool_context)
    end,
  })
end

-- ---------------------------------------------------------------------------
-- Model catalog
-- ---------------------------------------------------------------------------

local function card_for_id(id)
  local spec = MODEL_SPEC_MAP[id]
  if spec ~= nil then
    return {
      name = spec.name,
      display_name = spec.display_name,
      description = spec.description,
      input_modalities = spec.input_modalities,
      output_modalities = spec.output_modalities,
      parameters = spec.parameters,
      reasoning = spec.reasoning,
      rank = spec.rank,
    }
  end
  return {
    name = id,
    display_name = id,
    description = "Gemini web chat.",
    input_modalities = { "text", "image", "file" },
    output_modalities = { "text" },
    parameters = { "tools", "tool_choice", "parallel_tool_calls", "reasoning", "reasoning_effort" },
    reasoning = { efforts = { "high", "medium", "low" }, default_effort = "low", enabled_by_default = true },
  }
end

local function cards_from_ids(model_ids)
  local cards = {}
  local seen = {}
  for _, id in ipairs(model_ids or {}) do
    if type(id) == "string" and id ~= "" and not seen[id] then
      seen[id] = true
      cards[#cards + 1] = card_for_id(id)
    end
  end
  if #cards == 0 then
    cards[1] = card_for_id("gemini-auto")
  end
  return cards
end

local function refresh_credential_models(ctx, credential, account)
  local verified, issue = verify_session(ctx, credential.id, account, false, true)
  if verified == nil then error(call_error(issue)) end
  local tier = (verified.tier == "subscription" or verified.tier == "free") and verified.tier or nil
  if tier ~= nil then
    credential:billing(tier)
  end
  local model_ids = {}
  local seen = {}
  for _, id in ipairs(verified.models or {}) do
    if type(id) == "string" and id ~= "" and not seen[id] then
      seen[id] = true
      model_ids[#model_ids + 1] = id
    end
  end
  if #model_ids == 0 then
    model_ids[1] = "gemini-auto"
  end
  model_catalog_store(ctx):set(credential.id, {
    models = model_ids,
    tier = tier,
    psid_hash = psid_hash(account),
    updated_at = now(),
  }, MODEL_CATALOG_TTL)
  return cards_from_ids(model_ids)
end

local function list_models(ctx, credential)
  if credential == nil then
    return { card_for_id("gemini-auto") }
  end
  local account = normalize_account_data(credential.data)
  if account == nil then return {} end
  local cached = model_catalog_store(ctx):get(credential.id)
  if type(cached) == "table"
    and type(cached.models) == "table"
    and #cached.models > 0
    and cached.psid_hash == psid_hash(account) then
    if cached.tier == "subscription" or cached.tier == "free" then
      credential:billing(cached.tier)
    end
    return cards_from_ids(cached.models)
  end
  return refresh_credential_models(ctx, credential, account)
end

-- ---------------------------------------------------------------------------
-- Sign-in view
-- ---------------------------------------------------------------------------

local FAILURE_KEYS = {
  auth = "gemini.error.auth",
  invalid_credentials = "gemini.error.auth",
  blocked = "gemini.error.blocked",
  challenge = "gemini.error.blocked",
  timeout = "gemini.error.timeout",
  unavailable = "gemini.error.unavailable",
}

local sign_in_view = ui.view("sign_in", {
  init = function(_, props)
    local existing = props and props.credential and props.credential.data or nil
    return {
      account_label = existing and existing.account_label or "",
    }
  end,

  render = function(view)
    local state = view.state
    return ui.vstack {
      ui.when(state.problem ~= nil, ui.banner { t(state.problem or "gemini.error.unavailable"), tint = "danger" }),
      ui.when(state.detail ~= nil, ui.code { state.detail or "" }),
      ui.text { t"gemini.sign_in.subtitle", tint = "neutral" },
      ui.link { t"gemini.sign_in.open", url = APP_URL },
      ui.input { bind = "account_label", label = t"gemini.field.label", placeholder = "personal@gmail.com" },
      ui.vstack {
        gap = "tight",
        ui.text { t"gemini.hint.header", style = "caption", tint = "neutral" },
        ui.input {
          bind = "cookie_header",
          label = t"gemini.field.cookie_header",
          placeholder = "__Secure-1PSID=...; __Secure-1PSIDTS=...",
          multiline = true,
          rows = 4,
          max_length = 65536,
          required = true,
        },
      },
      ui.button { t"gemini.sign_in.submit", style = "primary", on_click = "sign_in", busy = true },
    }
  end,

  actions = {
    sign_in = {
      timeout = "3m",
      run = function(view, ctx)
        local state = view.state
        state.problem, state.detail = nil, nil
        local raw_header = state.cookie_header
        state.cookie_header = nil
        local account, parse_error = parse_cookie_header(raw_header)
        if account == nil then
          state.problem = contains(parse_error or "", "line") and "gemini.error.invalid_cookie" or "gemini.error.missing_psid"
          state.detail = parse_error
          return
        end
        local label = trim(state.account_label)
        if label ~= "" then account.account_label = label end

        local verified, issue = verify_session(ctx, nil, account, true, false)
        if verified == nil then
          ctx.log:warn("account sign-in fails", { reason = issue.kind, detail = issue.message })
          state.problem = FAILURE_KEYS[issue.kind] or "gemini.error.unavailable"
          state.detail = issue.message
          return
        end
        for _, cookie in ipairs(verified.cookies or {}) do
          if cookie.name == "__Secure-1PSIDTS" and type(cookie.value) == "string" and cookie.value ~= "" then
            account.psidts = cookie.value
          end
        end
        ctx.log:info("account signed in", {})
        view:save_credential(account, { label = account_label(account) })
      end,
    },
  },
})

-- ---------------------------------------------------------------------------
-- Tests
-- ---------------------------------------------------------------------------

local function test_credential(ctx, credential)
  local account, err = normalize_account_data(credential.data)
  if account == nil then return "unhealthy", err end
  local verified, issue = verify_session(ctx, credential.id, account, false, false)
  if verified ~= nil then return "healthy" end
  if issue.kind == "auth" or issue.kind == "invalid_credentials" then
    return "unhealthy", issue.message
  end
  return "unknown", issue.kind .. ": " .. issue.message
end

local function test_model(ctx, model)
  if model.family ~= "chat" then
    return "unknown", "no probe for " .. tostring(model.family)
  end
  local prompt = model.input == "image"
    and { { type = "text", text = "Describe this image in one word." }, { type = "image_url", image_url = { url = PROBE_PNG_DATA_URL } } }
    or "hi"
  local content = {}
  local output = {
    sink = function(kind, text)
      if kind == "content" then content[#content + 1] = text end
    end,
    delivered = function() return false end,
    reset = function() content = {} end,
  }
  local _, failure = errors.try(serve, ctx, {
    model = model.name,
    messages = { { role = "user", content = prompt } },
    reasoning_effort = "none",
  }, output, nil)
  if failure ~= nil then
    if errors.is(failure, "rate_limit") then return "limited", failure.message end
    if errors.is(failure, "model_not_found") or errors.is(failure, "upstream_error") then
      return "unhealthy", failure.message
    end
    return "unknown", failure.message
  end
  return "healthy", nil, string.sub(table.concat(content), 1, 60)
end

-- ---------------------------------------------------------------------------
-- Provider
-- ---------------------------------------------------------------------------

plugin.provider("gemini-web", {
  proxy = { countries = PROXY_COUNTRIES },

  credentials = {
    { id = "sign_in", label = t"gemini.sign_in", view = sign_in_view, reauth = true },
    concurrency = 1,
    queue = "60s",
    validate = function(_, data)
      local account, err = normalize_account_data(data)
      if account == nil then
        error(errors.invalid_request(err))
      end
      return account
    end,
    label = account_label,
    billing = "free",
    on_update = function(ctx, credential)
      clear_credential_caches(ctx, credential.id)
    end,
    on_delete = function(ctx, credential)
      clear_credential_caches(ctx, credential.id)
    end,
  },

  meters = {
    daily_model = { title = t"gemini.meter.daily_model", unit = "requests", scope = "credential_model", window = "1d" },
  },

  models = list_models,
  models_per_credential = true,
  chat = chat,
  test_credential = test_credential,
  test_model = test_model,

  lifecycle = {
    start = function(ctx)
      local _, failure = errors.try(function()
        server(ctx):up { port = PORT, timeout = "25s" }
      end)
      if failure then
        ctx.log:info("container not ready at start", { reason = failure.reason, detail = failure.message })
      end
    end,
  },

  jobs = {
    refresh_models = {
      every = "1d",
      timeout = "5m",
      run = function(ctx)
        for _, credential in ipairs(ctx.credentials:all()) do
          if credential.state == "active" then
            local account = normalize_account_data(credential.data)
            if account ~= nil then
              local _, failure = errors.try(function()
                refresh_credential_models(ctx, credential, account)
              end)
              if failure then
                ctx.log:warn("model refresh fails", { credential_id = credential.id, detail = failure.message })
              end
            end
          end
        end
      end,
    },
    cleanup_chats = {
      every = "5m",
      timeout = "1m",
      run = function(ctx)
        local active = chat_sessions(ctx):get(CHAT_SESSION_INDEX_KEY)
        if type(active) ~= "table" then return end
        local accounts = {}
        for _, credential in ipairs(ctx.credentials:all()) do
          accounts[credential.id] = normalize_account_data(credential.data)
        end
        local timestamp = now()
        for session_id, entry in pairs(active) do
          if type(entry) == "table" and type(entry.expires_at) == "number" and entry.expires_at <= timestamp then
            local account = accounts[entry.credential_id]
            if account ~= nil and type(entry.conversation_id) == "string" and entry.conversation_id ~= "" then
              delete_chat(ctx, entry.credential_id, account, entry.conversation_id)
            end
            delete_chat_session(ctx, session_id)
          end
        end
      end,
    },
  },
})
