-- Qwen web chat (chat.qwen.ai) with your account through a headless browser
-- in Docker: streaming, thinking, tools, web search.
--
-- chat.qwen.ai serves the web chat through a JSON and SSE API. A credential
-- is an account: the email and the SHA-256 of its password, the form the
-- sign-in endpoint takes. Access tokens live 15 minutes and refresh with a
-- refresh token; both stay in storage per account, never in the credential.
-- Every request opens a fresh chat, sends the whole conversation as one user
-- turn and deletes the chat afterwards.
--
-- Qwen risk control blocks chat calls that do not come from its page. The
-- qwen-web-egress container (github.com/TheSlopMachine/qwen-web-egress)
-- keeps one headless Chromium page per account on chat.qwen.ai and runs every
-- chat.qwen.ai call as a fetch inside it: the page's anti-bot script signs
-- the call. Sign-in and token refresh go to auth.qwen.ai directly. The extra
-- hosts are the page's scripts, fonts and telemetry; its anti-bot script
-- needs them.
--
-- The account loop is the plugin's own, not ctx:attempt: one account gets a
-- second try with a renewed token or a fresh page before it is blamed, and a
-- daily model limit skips the account for that model only.
local plugin = require("plugin")
local ui = require("ui")
local errors = require("errors")
local json = require("json")
local crypto = require("crypto")
local encoding = require("encoding")
local time = require("time")
local jwt = require("jwt")
local prompt_tools = require("theslopmachine/prompt-tools")
local t = ui.t

plugin.manifest {
  id = "theslopmachine/qwen-web",
  name = "Qwen Web",
  version = "2.2.0",
  api = "3.1",
  description = "Qwen models via web chat.",
  license = "MIT",
  icon = "https://chat.qwen.ai/static/favicon.png",
  libraries = {
    ["theslopmachine/prompt-tools"] = "^1.0",
  },
  hosts = {
    "chat.qwen.ai", "auth.qwen.ai", "*.alicdn.com", "*.aliyuncs.com", "cdn.qwenlm.ai",
    "sg-wum.alibaba.com", "fourier.alibaba.com",
    "fourier.taobao.com", "aplus.qwen.ai", "ss.qwen.ai", "dw-data-channel-sg.ucweb.com", "ynuf.aliapp.org",
    "cf.aliyun.com", "acjs.aliyun.com", "gm.mmstat.com", "*.tdum.alibaba.com",
  },
  docker = {
    images = {
      egress = "ghcr.io/theslopmachine/qwen-web-egress:v1.1.1@sha256:7a75255c384263c3ff810defd798b3f5eae3b27386b24cf56180264f41baaa33",
    },
    limits = { memory = "1536MiB", cpu = 1, pids = 2048, containers = 1 },
  },
}

plugin.locales {
  en = {
    ["qwen.sign_in"] = "Sign in",
    ["qwen.sign_in.subtitle"] = "Use the email and password of your chat.qwen.ai account.",
    ["qwen.sign_in.open"] = "Open Qwen Chat",
    ["qwen.sign_in.submit"] = "Sign in",
    ["qwen.field.email"] = "Email",
    ["qwen.field.password"] = "Password",
    ["qwen.error.missing_fields"] = "Enter the email and the password.",
    ["qwen.error.invalid_credentials"] = "Qwen rejected the email or the password.",
    ["qwen.error.blocked"] = "Qwen blocked the sign-in from this network. Try again later.",
    ["qwen.error.unavailable"] = "Qwen did not answer. Try again.",
    ["qwen.meter.daily_model"] = "Daily model limit",
  },
  ru = {
    ["qwen.sign_in"] = "Вход",
    ["qwen.sign_in.subtitle"] = "Введите email и пароль аккаунта chat.qwen.ai.",
    ["qwen.sign_in.open"] = "Открыть Qwen Chat",
    ["qwen.sign_in.submit"] = "Войти",
    ["qwen.field.email"] = "Email",
    ["qwen.field.password"] = "Пароль",
    ["qwen.meter.daily_model"] = "Дневной лимит модели",
    ["qwen.error.missing_fields"] = "Введите email и пароль.",
    ["qwen.error.invalid_credentials"] = "Qwen отклонил email или пароль.",
    ["qwen.error.blocked"] = "Qwen заблокировал вход из этой сети. Повторите позже.",
    ["qwen.error.unavailable"] = "Qwen не ответил. Повторите попытку.",
  },
}

local AUTH_BASE = "https://auth.qwen.ai"
local CHAT_ORIGIN = "https://chat.qwen.ai"
local SIGN_IN_URL = CHAT_ORIGIN .. "/auth"
local PORT = 8790
-- The web front end version and bx-v the page sends. Sign-in sends the
-- static bx-ua the page sends when its anti-bot script fails to load: the
-- auth API accepts it.
local WEB_VERSION = "0.3.82"
local BX_VERSION = "2.5.38"
local USER_AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/161.0.0.0 Safari/537.36"
local SEARCH_SUFFIX = "-search"
local CHAT_SESSION_TTL_SECONDS = 900
local CHAT_SESSION_INDEX_KEY = "_active"
local UPLOAD_CACHE_TTL = "240s"
local UPLOAD_LIMITS_TTL = "10m"
local UPLOAD_TIMEOUT = "5m"
local PARSE_TIMEOUT_SECONDS = 120
local VIDEO_JOB_TTL_SECONDS = 86400
local IMAGE_MODEL_ID = "qwen-image-3.0"
local VIDEO_MODEL_ID = "happywan"
local TINY_PNG_DATA_URL = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
local DEFAULT_UPLOAD_LIMITS = {
  image_max_size = 20, image_max_count = 5, image_edit_max_count = 3,
  doc_max_size = 20, doc_max_count = 5,
  video_max_size = 2000, video_max_count = 1,
  audio_max_size = 2000, audio_max_count = 1,
}
local MEDIA_EXTENSIONS = {
  ["image/jpeg"] = "jpg", ["image/png"] = "png", ["image/webp"] = "webp", ["image/gif"] = "gif",
  ["video/mp4"] = "mp4", ["video/webm"] = "webm", ["video/quicktime"] = "mov",
  ["audio/mpeg"] = "mp3", ["audio/mp3"] = "mp3", ["audio/wav"] = "wav", ["audio/ogg"] = "ogg",
  ["audio/flac"] = "flac", ["audio/aac"] = "aac", ["audio/mp4"] = "m4a",
  ["application/pdf"] = "pdf", ["text/markdown"] = "md", ["text/plain"] = "txt",
}
local IMAGE_RATIO_MAP = {
  ["1:1"] = "1:1", ["1024x1024"] = "1:1", ["2048x2048"] = "1:1", ["512x512"] = "1:1",
  ["16:9"] = "16:9", ["1792x1024"] = "16:9", ["2752x1536"] = "16:9", ["1280x720"] = "16:9",
  ["9:16"] = "9:16", ["1024x1792"] = "9:16", ["720x1280"] = "9:16",
  ["4:3"] = "4:3", ["3:4"] = "3:4", ["3:2"] = "3:2", ["2:3"] = "2:3",
}
local VIDEO_RATIO_MAP = {
  ["16:9"] = "16:9", ["4:3"] = "4:3", ["1:1"] = "1:1", ["3:4"] = "3:4", ["9:16"] = "9:16", ["auto"] = "Auto",
  ["1280x720"] = "16:9", ["854x480"] = "16:9", ["1920x1080"] = "16:9",
  ["720x1280"] = "9:16", ["480x854"] = "9:16", ["1080x1920"] = "9:16",
  ["1024x1024"] = "1:1",
}
-- A token this close to its expiry is renewed before use.
local TOKEN_MARGIN_SECONDS = 60
-- The first call of an account opens its page: up to two minutes.
local EGRESS_TIMEOUT = "3m"
local STREAM_TIMEOUT = "15m"
local MEMORY_CHECK_SECONDS = 24 * 3600
local MAX_EXIT_ATTEMPTS = 3

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

local function trim(value)
  if type(value) ~= "string" then return "" end
  return (string.gsub(value, "^%s*(.-)%s*$", "%1"))
end

local function excerpt(text, size)
  return string.sub(text or "", 1, size or 500)
end

local function contains(text, needle)
  return string.find(text, needle, 1, true) ~= nil
end

local function decode_json(text)
  local decoded_ok, decoded = pcall(json.decode, text or "")
  if decoded_ok and type(decoded) == "table" then return decoded end
  return nil
end

local function now()
  return math.floor(time.now())
end

local function timezone_header()
  return time.format(time.now(), "Mon Jan 02 2006 15:04:05") .. " GMT+0000"
end

-- The header set of the web page for its same-site calls to auth.qwen.ai.
local function auth_headers()
  local bx = "defaultFY2_load_failed with timeout@@" .. CHAT_ORIGIN .. "@@" .. tostring(now() * 1000)
  return {
    ["accept"] = "application/json, text/plain, */*",
    ["accept-language"] = "en-US,en;q=0.9",
    ["user-agent"] = USER_AGENT,
    ["origin"] = CHAT_ORIGIN,
    ["referer"] = CHAT_ORIGIN .. "/",
    ["source"] = "web",
    ["version"] = WEB_VERSION,
    ["timezone"] = timezone_header(),
    ["x-request-id"] = crypto.uuid(),
    ["x-accel-buffering"] = "no",
    ["bx-v"] = BX_VERSION,
    ["bx-ua"] = bx,
    ["bx-umidtoken"] = bx,
    ["sec-fetch-dest"] = "empty",
    ["sec-fetch-mode"] = "cors",
    ["sec-fetch-site"] = "same-site",
    ["sec-ch-ua"] = "\"Not:A-Brand\";v=\"8\", \"Chromium\";v=\"156\", \"Google Chrome\";v=\"156\"",
    ["sec-ch-ua-mobile"] = "?0",
    ["sec-ch-ua-platform"] = "\"macOS\"",
    ["x-request-origin"] = CHAT_ORIGIN,
  }
end

-- The headers the page's own front end sets on its API calls. The browser
-- adds the rest, and the anti-bot script adds bx-ua, bx-umidtoken and bx-v.
local function page_headers(token)
  return {
    ["accept"] = "application/json",
    ["content-type"] = "application/json",
    ["authorization"] = "Bearer " .. token,
    ["source"] = "web",
    ["version"] = WEB_VERSION,
    ["timezone"] = timezone_header(),
    ["x-request-id"] = crypto.uuid(),
    ["x-accel-buffering"] = "no",
  }
end

-- ---------------------------------------------------------------------------
-- Outcomes
-- ---------------------------------------------------------------------------

-- A problem is {kind, message, failure?}. Kinds:
--   risk, challenge, rate, quota: transient, the account cools down.
--   model_limit: the daily limit of one model, the account skips that model.
--   invalid_credentials, auth: Qwen rejects the account.
--   blocked: sign-in blocked by risk control, the account cools down.
--   bad_request, not_found: the request itself is wrong.
--   server, transport, unavailable: Qwen failed; no account is blamed.
local function problem(kind, message, extra)
  local result = extra or {}
  result.kind = kind
  result.message = message
  return result
end

local function is_risk(text)
  return contains(text, "RGV587") or contains(text, "FAIL_SYS_USER_VALIDATE") or contains(text, "aliyun_waf")
end

local QUOTA_WORDS = { "quota", "credits", "insufficient", "not enough", "额度", "积分", "余额" }

-- Maps an answer that is not a stream to a problem. Qwen wraps errors as
-- {success=false, data={code, details}}, often with HTTP 200; error frames
-- carry {code, details, message}.
local function classify(status, text)
  text = text or ""
  local summary = "Qwen answered " .. tostring(status) .. ": " .. excerpt(text, 300)
  if is_risk(text) then return problem("risk", summary) end
  local decoded = decode_json(text) or {}
  local fields = type(decoded.data) == "table" and decoded.data or decoded
  local code = type(fields.code) == "string" and fields.code or ""
  local details = string.lower((type(fields.details) == "string" and fields.details or "")
    .. " " .. (type(fields.message) == "string" and fields.message or ""))
  if status == 401 or status == 403 or code == "Unauthorized"
    or contains(details, "token has expired") or contains(details, "please log in") then
    return problem("auth", summary)
  end
  if status == 429 or code == "RateLimited" then return problem("rate", summary) end
  for _, word in ipairs(QUOTA_WORDS) do
    if contains(details, word) or contains(string.lower(code), word) then return problem("quota", summary) end
  end
  if status == 404 or contains(details, "model not found") then return problem("not_found", summary) end
  if status == 400 or code == "Bad_Request" or code == "RequestValidationError" then
    return problem("bad_request", summary)
  end
  return problem("server", summary)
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

-- ---------------------------------------------------------------------------
-- Container
-- ---------------------------------------------------------------------------

local function server(ctx)
  return ctx.docker:container("qwen", {
    image = "egress",
    ports = { PORT },
    restart = "on_failure",
    -- Health probe hits loopback 127.0.0.1 directly.
    health = {
      command = { "node", "-e", "fetch('http://127.0.0.1:" .. PORT .. "/health').then((r) => process.exit(r.ok ? 0 : 1), () => process.exit(1))" },
      interval = "5s",
      timeout = "5s",
      start_period = "10s",
      retries = 12,
    },
  })
end

-- One request to the container. A stopped container starts once and the
-- request repeats. A container failure is a transport problem.
local function container_post(ctx, payload, options)
  local container = server(ctx)
  options.json = payload
  local response, failure = errors.try(function()
    return container:http(PORT):post("/fetch", options)
  end)
  if failure and errors.is(failure, "docker") and (failure.reason == "not_running" or failure.reason == "not_found") then
    response, failure = errors.try(function()
      container:up { port = PORT, timeout = "60s" }
      return container:http(PORT):post("/fetch", options)
    end)
  end
  if failure then
    return nil, problem("transport", failure.message, { failure = failure })
  end
  return response, nil
end

-- An answer of the container itself, not of chat.qwen.ai, carries
-- x-egress-error. A captcha or a stuck page is a challenge: the container
-- drops that page, and a fresh one usually passes.
local function egress_issue(response)
  local code = response:header("x-egress-error")
  if code == nil then return nil end
  if code == "risk_challenge" or code == "timeout" then
    return problem("challenge", "Qwen held the browser request (" .. code .. ")")
  end
  local decoded = decode_json(response.body)
  local message = decoded and type(decoded.error) == "table" and decoded.error.message or excerpt(response.body, 300)
  return problem("server", "Qwen browser " .. code .. ": " .. tostring(message))
end

-- detach makes the container answer 202 at once and run the call in the
-- background: for calls whose answer nobody waits for.
local function egress_payload(account, token, method, path, body, detach)
  return { account = account.email, method = method, path = path, headers = page_headers(token), body = body, detach = detach }
end

-- Runs one chat.qwen.ai API call as a fetch in the account's page.
local function page_request(ctx, account, token, method, path, body, detach)
  local response, issue = container_post(ctx, egress_payload(account, token, method, path, body, detach), { timeout = EGRESS_TIMEOUT })
  if issue ~= nil then return nil, issue end
  issue = egress_issue(response)
  if issue ~= nil then return nil, issue end
  return response, nil
end

-- ---------------------------------------------------------------------------
-- Sessions
-- ---------------------------------------------------------------------------

local function session_key(email)
  return string.lower(email)
end

local function token_expiry(token)
  local decoded_ok, decoded = pcall(jwt.decode, token)
  local claims = decoded_ok and type(decoded) == "table" and decoded.claims or nil
  return type(claims) == "table" and tonumber(claims.exp) or nil
end

-- Reads a sign-in or refresh answer: {data={access_token, refresh_token}}.
local function session_from(ctx, email, response, previous)
  local decoded = decode_json(response.body)
  local data = decoded and decoded.data
  if response.status ~= 200 or type(data) ~= "table" or type(data.access_token) ~= "string" or data.access_token == "" then
    if is_risk(response.body or "") then return nil, problem("blocked", "Qwen risk control blocked the sign-in") end
    local code = type(data) == "table" and data.code or nil
    if code == "Bad_Request" or code == "Unauthorized" then
      return nil, problem("invalid_credentials", type(data.details) == "string" and data.details or code)
    end
    return nil, problem("unavailable", "Qwen answered " .. tostring(response.status) .. ": " .. excerpt(response.body, 300))
  end
  local expires_at = token_expiry(data.access_token)
  if expires_at == nil then
    return nil, problem("unavailable", "the Qwen access token carries no expiry")
  end
  local session = {
    access_token = data.access_token,
    refresh_token = (type(data.refresh_token) == "string" and data.refresh_token ~= "") and data.refresh_token
      or (previous and previous.refresh_token),
    expires_at = expires_at,
  }
  ctx.storage("session"):set(session_key(email), session)
  return session, nil
end

-- One call to auth.qwen.ai. A 5xx or a transport fault moves on to the next
-- exit.
local function auth_request(ctx, method, url, options)
  local response, failure
  for _ = 1, MAX_EXIT_ATTEMPTS do
    response, failure = errors.try(function()
      return ctx.http:request(method, url, options)
    end)
    if failure == nil and response.status < 500 then break end
    if not ctx.http:rotate_proxy() then break end
  end
  if failure then return nil, problem("unavailable", failure.message) end
  return response, nil
end

local function sign_in(ctx, email, password_hash)
  local response, issue = auth_request(ctx, "POST", AUTH_BASE .. "/api/v2/auths/signin", {
    headers = auth_headers(), json = { email = email, password = password_hash },
  })
  if issue ~= nil then return nil, issue end
  return session_from(ctx, email, response, nil)
end

local function refresh(ctx, email, previous)
  local headers = auth_headers()
  headers["cookie"] = "refresh_token=" .. previous.refresh_token
  local response, issue = auth_request(ctx, "GET", AUTH_BASE .. "/api/v2/auths/refresh", { headers = headers })
  if issue ~= nil then return nil, issue end
  return session_from(ctx, email, response, previous)
end

-- Returns a usable access token. renew skips the stored token: the caller
-- saw it rejected. A failed refresh falls back to a full sign-in only when
-- Qwen rejected the refresh token itself.
local function access_token(ctx, account, renew)
  local session = ctx.storage("session"):get(session_key(account.email))
  if not renew and session ~= nil and session.expires_at - now() > TOKEN_MARGIN_SECONDS then
    return session.access_token, nil
  end
  if session ~= nil and session.refresh_token ~= nil then
    local refreshed, issue = refresh(ctx, account.email, session)
    if refreshed ~= nil then return refreshed.access_token, nil end
    if issue.kind ~= "invalid_credentials" then return nil, issue end
  end
  local signed_in, issue = sign_in(ctx, account.email, account.password_hash)
  if signed_in == nil then return nil, issue end
  ctx.log:info("account signed in", {})
  return signed_in.access_token, nil
end

-- ---------------------------------------------------------------------------
-- Account memory
-- ---------------------------------------------------------------------------

-- Qwen memory carries facts from one chat into the next, so one router
-- request would leak into another. The plugin turns it off for each account
-- and checks again once a day: the user may turn it back on. A failure only
-- logs; the request goes on.
local function disable_memory(ctx, account, token)
  local key = session_key(account.email)
  local store = ctx.storage("memory_off")
  if store:get(key) ~= nil then return end
  local response, issue = page_request(ctx, account, token, "GET", "/api/v2/users/user/settings", nil)
  local decoded = response and decode_json(response.body)
  local settings = decoded and decoded.data
  if issue ~= nil or response.status ~= 200 or type(settings) ~= "table" then
    ctx.log:warn("account memory not checked", { detail = issue and issue.message or excerpt(response and response.body, 300) })
    return
  end
  local memory = type(settings.memory) == "table" and settings.memory or {}
  if memory.enable_memory ~= false or memory.enable_history_memory ~= false then
    -- Only the memory section goes up: the endpoint merges it into the rest.
    local update, update_issue = page_request(ctx, account, token, "POST", "/api/v2/users/user/settings/update", json.encode({
      memory = {
        enable_memory = false,
        enable_history_memory = false,
        memory_version_reminder = memory.memory_version_reminder == true,
      },
    }))
    local answer = update and decode_json(update.body)
    if update_issue ~= nil or update.status ~= 200 or (answer and answer.success == false) then
      ctx.log:warn("account memory not turned off", { detail = update_issue and update_issue.message or excerpt(update and update.body, 300) })
      return
    end
    ctx.log:info("account memory turned off", {})
  end
  store:set(key, true, MEMORY_CHECK_SECONDS)
end

-- ---------------------------------------------------------------------------
-- Chat
-- ---------------------------------------------------------------------------

-- "<model>-search" is the same model with Qwen web search on.
local function upstream_model(model)
  if #model > #SEARCH_SUFFIX and string.sub(model, -#SEARCH_SUFFIX) == SEARCH_SUFFIX then
    return string.sub(model, 1, #model - #SEARCH_SUFFIX), true
  end
  return model, false
end

-- Qwen modes: Fast (no thinking), Auto (the model decides), Thinking.
local function feature_config(effort, search)
  local config = { output_schema = "phase", research_mode = "normal", auto_search = search }
  if effort == "none" or effort == "minimal" then
    config.thinking_enabled = false
    config.auto_thinking = false
    config.thinking_mode = "Fast"
    return config
  end
  config.thinking_enabled = true
  config.thinking_format = "summary"
  if effort == "high" or effort == "xhigh" then
    config.auto_thinking = false
    config.thinking_mode = "Thinking"
  else
    config.auto_thinking = true
    config.thinking_mode = "Auto"
  end
  return config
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

local function chat_sessions(ctx)
  return ctx.storage("chat_session")
end

local function load_chat_session(ctx, session_id, credential_id, model, search)
  if type(session_id) ~= "string" or session_id == "" then return nil end
  local saved = chat_sessions(ctx):get(session_id)
  if type(saved) ~= "table" then return nil end
  if saved.expires_at == nil or saved.expires_at <= now() then return nil end
  if saved.credential_id ~= credential_id or saved.model ~= model or saved.search ~= search then return nil end
  if type(saved.chat_id) ~= "string" or saved.chat_id == "" then return nil end
  if type(saved.parent_id) ~= "string" or saved.parent_id == "" then return nil end
  return saved
end

local function update_chat_index(ctx, session_id, entry)
  chat_sessions(ctx):update(CHAT_SESSION_INDEX_KEY, function(active)
    if type(active) ~= "table" then active = {} end
    if entry == nil then
      active[session_id] = nil
    else
      active[session_id] = { chat_id = entry.chat_id, credential_id = entry.credential_id, expires_at = entry.expires_at }
    end
    return json.object(active), CHAT_SESSION_TTL_SECONDS * 2
  end)
end

local function save_chat_session(ctx, session_id, credential_id, chat_id, parent_id, model, search)
  if type(session_id) ~= "string" or session_id == "" then return end
  local entry = {
    chat_id = chat_id,
    parent_id = parent_id,
    credential_id = credential_id,
    model = model,
    search = search,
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

local function completion_body(chat_id, parent_id, messages, model, search, request, tool_context, uploaded_files)
  local timestamp = now()
  local top_parent = (type(parent_id) == "string" and parent_id ~= "") and parent_id or ""
  local json_parent = (type(parent_id) == "string" and parent_id ~= "") and parent_id or json.null
  local text = prompt_tools.format_messages(messages, tool_context)
  return json.encode({
    stream = true, version = "2.1", incremental_output = true,
    chatId = chat_id, chat_id = chat_id, chat_mode = "normal", model = model,
    parentId = top_parent, parent_id = json_parent, timestamp = timestamp,
    messages = { {
      id = json.null, fid = crypto.uuid(), parentId = json_parent, parent_id = json_parent, childrenIds = { crypto.uuid() },
      role = "user", content = text, user_action = "chat", files = json.array(uploaded_files or {}),
      timestamp = timestamp, models = { model }, model = "", chat_type = "t2t", sub_chat_type = "t2t",
      feature_config = feature_config(request.reasoning_effort, search),
      extra = { meta = { subChatType = "t2t" } },
    } },
  })
end

local function create_chat(ctx, account, token, model, chat_type, title)
  local response, issue = page_request(ctx, account, token, "POST", "/api/v2/chats/new", json.encode({
    title = title or "New Chat", models = { model }, chat_mode = "normal", chat_type = chat_type or "t2t",
    timestamp = now() * 1000, project_id = "",
  }))
  if issue ~= nil then return nil, issue end
  local decoded = decode_json(response.body)
  local chat_id = decoded and decoded.success ~= false and type(decoded.data) == "table" and decoded.data.id or nil
  if response.status ~= 200 or type(chat_id) ~= "string" then return nil, classify(response.status, response.body) end
  return chat_id, nil
end

-- Deletes the chat so the account history stays clean. The container runs
-- the call in the background and logs its failure: the answer already
-- arrived.
local function delete_chat(ctx, account, token, chat_id)
  local response, issue = page_request(ctx, account, token, "DELETE", "/api/v2/chats/" .. chat_id, nil, true)
  if issue ~= nil or (response.status ~= 200 and response.status ~= 202) then
    ctx.log:warn("chat not deleted", {
      status = response and response.status or nil,
      detail = issue and issue.message or excerpt(response.body, 200),
    })
  end
end

-- ---------------------------------------------------------------------------
-- OSS uploads and document parsing
-- ---------------------------------------------------------------------------

local function encode_oss_path(raw_path)
  local out = {}
  for i = 1, #raw_path do
    local byte = string.byte(raw_path, i)
    if (byte >= 65 and byte <= 90) or (byte >= 97 and byte <= 122) or (byte >= 48 and byte <= 57)
      or byte == 45 or byte == 95 or byte == 46 or byte == 126 or byte == 47 then
      out[#out + 1] = string.char(byte)
    else
      out[#out + 1] = string.format("%%%02X", byte)
    end
  end
  return table.concat(out)
end

local function xml_tag(body, tag)
  return string.match(body or "", "<" .. tag .. ">(.-)</" .. tag .. ">")
end

local function oss_v4_authorization(sts, content_type, x_oss_date, canonical_uri)
  local date_scope = string.sub(x_oss_date, 1, 8)
  local region = string.gsub(sts.region or "oss-ap-southeast-1", "^oss%-", "")
  local canonical_headers = "content-type:" .. trim(content_type) .. "\n"
    .. "x-oss-content-sha256:UNSIGNED-PAYLOAD\n"
    .. "x-oss-date:" .. x_oss_date .. "\n"
    .. "x-oss-security-token:" .. trim(sts.security_token) .. "\n"
  local canonical_request = "PUT\n" .. canonical_uri .. "\n\n" .. canonical_headers .. "\n\nUNSIGNED-PAYLOAD"
  local scope = date_scope .. "/" .. region .. "/oss/aliyun_v4_request"
  local string_to_sign = "OSS4-HMAC-SHA256\n" .. x_oss_date .. "\n" .. scope .. "\n" .. crypto.sha256(canonical_request, "hex")
  local date_key = crypto.hmac("sha256", "aliyun_v4" .. sts.access_key_secret, date_scope, "raw")
  local region_key = crypto.hmac("sha256", date_key, region, "raw")
  local service_key = crypto.hmac("sha256", region_key, "oss", "raw")
  local signing_key = crypto.hmac("sha256", service_key, "aliyun_v4_request", "raw")
  local signature = crypto.hmac("sha256", signing_key, string_to_sign, "hex")
  return "OSS4-HMAC-SHA256 Credential=" .. sts.access_key_id .. "/" .. scope .. ",Signature=" .. signature
end

local function user_id_from(token, file_path)
  local ok, decoded = pcall(jwt.decode, token)
  local id = ok and type(decoded) == "table" and type(decoded.claims) == "table" and decoded.claims.id or nil
  if type(id) == "string" and id ~= "" then return id end
  local prefix = string.match(file_path or "", "^([^/]+)/")
  return prefix or ""
end

local function default_filename(filetype, mime_type, raw_url)
  if type(raw_url) == "string" and raw_url ~= "" then
    local path_part = string.match(raw_url, "^[^?#]+") or ""
    local base = string.match(path_part, "/([^/]+)$")
    if base and base ~= "" then return base end
  end
  local ext = MEDIA_EXTENSIONS[string.lower(mime_type or "")]
  if ext == nil then
    if filetype == "image" then ext = "png"
    elseif filetype == "video" then ext = "mp4"
    elseif filetype == "audio" then ext = "mp3"
    else ext = "bin" end
  end
  return filetype .. "." .. ext
end

local function fetch_upload_limits(ctx, account, token)
  local ok, cached = pcall(function()
    return ctx.cache:remember("upload_limits:" .. session_key(account.email), UPLOAD_LIMITS_TTL, function()
      local response, issue = page_request(ctx, account, token, "GET", "/api/v2/configs/", nil)
      if issue ~= nil or response.status ~= 200 then
        error("configs unavailable")
      end
      local decoded = decode_json(response.body)
      local limits = decoded and decoded.data and decoded.data.features and decoded.data.features.limits
      if type(limits) ~= "table" then error("configs missing limits") end
      return {
        image_max_size = tonumber(limits.image_max_size) or DEFAULT_UPLOAD_LIMITS.image_max_size,
        image_max_count = tonumber(limits.image_max_count) or DEFAULT_UPLOAD_LIMITS.image_max_count,
        image_edit_max_count = (type(limits.image_edit) == "table" and tonumber(limits.image_edit.image_max_count)) or DEFAULT_UPLOAD_LIMITS.image_edit_max_count,
        doc_max_size = tonumber(limits.doc_max_size) or DEFAULT_UPLOAD_LIMITS.doc_max_size,
        doc_max_count = tonumber(limits.doc_max_count) or DEFAULT_UPLOAD_LIMITS.doc_max_count,
        video_max_size = tonumber(limits.video_max_size) or DEFAULT_UPLOAD_LIMITS.video_max_size,
        video_max_count = tonumber(limits.video_max_count) or DEFAULT_UPLOAD_LIMITS.video_max_count,
        audio_max_size = tonumber(limits.audio_max_size) or DEFAULT_UPLOAD_LIMITS.audio_max_size,
        audio_max_count = tonumber(limits.audio_max_count) or DEFAULT_UPLOAD_LIMITS.audio_max_count,
      }
    end)
  end)
  if ok and type(cached) == "table" then return cached end
  return DEFAULT_UPLOAD_LIMITS
end

local function classify_attachment(part, mime_type)
  local mime = string.lower(mime_type or "")
  if part.type == "image_url" or string.sub(mime, 1, 6) == "image/" then return "image" end
  if part.type == "video_url" or string.sub(mime, 1, 6) == "video/" then return "video" end
  if part.type == "input_audio" or string.sub(mime, 1, 6) == "audio/" then return "audio" end
  return "file"
end

local function resolve_part_blob(ctx, part)
  if part.blob ~= nil then return part.blob, nil end
  local raw_url = nil
  local filename = nil
  if part.type == "image_url" and type(part.image_url) == "table" then
    raw_url = part.image_url.url
  elseif part.type == "video_url" and type(part.video_url) == "table" then
    raw_url = part.video_url.url
  elseif part.type == "file" and type(part.file) == "table" then
    raw_url = part.file.file_data
    filename = part.file.filename
  elseif part.type == "input_audio" and type(part.input_audio) == "table" then
    raw_url = part.input_audio.data
  end
  if type(raw_url) ~= "string" or raw_url == "" then return nil, nil end
  if string.sub(raw_url, 1, 5) == "data:" then
    return ctx.blobs:from_data_url(raw_url, { filename = filename }), raw_url
  end
  if string.sub(raw_url, 1, 7) == "http://" or string.sub(raw_url, 1, 8) == "https://" then
    return ctx.blobs:fetch(raw_url, { filename = filename }), raw_url
  end
  return nil, nil
end

local function upload_blob(ctx, credential_id, account, token, blob, filename, filetype)
  local cache_key = "up:" .. tostring(credential_id) .. ":" .. blob.sha256 .. ":" .. crypto.sha256(filename, "hex") .. ":" .. filetype
  return ctx.cache:remember(cache_key, UPLOAD_CACHE_TTL, function()
    local response, issue = page_request(ctx, account, token, "POST", "/api/v2/files/getstsToken", json.encode({
      filename = filename,
      filesize = tostring(math.floor(blob.size)),
      filetype = filetype,
    }))
    if issue ~= nil then error(call_error(issue)) end
    local decoded = decode_json(response.body)
    local sts = decoded and decoded.success ~= false and type(decoded.data) == "table" and decoded.data or nil
    if response.status ~= 200 or sts == nil or type(sts.file_id) ~= "string" or type(sts.file_path) ~= "string" then
      error(call_error(classify(response.status, response.body)))
    end
    local encoded_path = encode_oss_path(sts.file_path)
    local canonical_uri = "/" .. sts.bucketname .. "/" .. encoded_path
    local x_oss_date = time.format(time.now(), "20060102T150405Z")
    local content_type = blob.mime_type ~= "" and blob.mime_type or "application/octet-stream"
    local put_url = "https://" .. sts.bucketname .. "." .. sts.endpoint .. ":443/" .. encoded_path
    local put_response = ctx.http:put(put_url, {
      headers = {
        ["content-type"] = content_type,
        ["x-oss-date"] = x_oss_date,
        ["x-oss-content-sha256"] = "UNSIGNED-PAYLOAD",
        ["x-oss-security-token"] = sts.security_token,
        ["authorization"] = oss_v4_authorization(sts, content_type, x_oss_date, canonical_uri),
      },
      body = blob,
      timeout = UPLOAD_TIMEOUT,
    })
    if put_response.status < 200 or put_response.status >= 300 then
      local code = xml_tag(put_response.body, "Code") or tostring(put_response.status)
      local msg = xml_tag(put_response.body, "Message") or excerpt(put_response.body, 200)
      error(errors.upstream("Qwen OSS upload failed (" .. code .. "): " .. msg))
    end
    return {
      id = sts.file_id,
      url = sts.file_url,
      name = filename,
      size = math.floor(blob.size),
      mime_type = content_type,
      filetype = filetype,
      user_id = user_id_from(token, sts.file_path),
      created_at = math.floor(time.now() * 1000),
    }
  end)
end

local function parse_documents(ctx, account, token, uploaded)
  local pending = {}
  local by_id = {}
  for _, item in ipairs(uploaded) do
    if item.filetype == "file" then
      local response, issue = page_request(ctx, account, token, "POST", "/api/v2/files/parse", json.encode({ file_id = item.id }))
      if issue ~= nil then return issue end
      local decoded = decode_json(response.body)
      if response.status ~= 200 or (decoded and decoded.success == false) then
        return classify(response.status, response.body)
      end
      pending[#pending + 1] = item.id
      by_id[item.id] = item
    end
  end
  if #pending == 0 then return nil end
  local deadline = time.monotonic() + PARSE_TIMEOUT_SECONDS
  while #pending > 0 do
    if ctx:cancelled() then return problem("transport", "cancelled") end
    local response, issue = page_request(ctx, account, token, "POST", "/api/v2/files/parse/status", json.encode({ file_id_list = pending }))
    if issue ~= nil then return issue end
    local decoded = decode_json(response.body)
    local rows = decoded and decoded.success ~= false and type(decoded.data) == "table" and decoded.data or nil
    if response.status ~= 200 or rows == nil then
      return classify(response.status, response.body)
    end
    local next_pending = {}
    local seen = {}
    for _, row in ipairs(rows) do
      local id = row.file_id
      seen[id] = true
      if row.status == "success" then
        if by_id[id] ~= nil then by_id[id].parse_status = "success" end
      elseif row.status == "failed" or row.status == "error" then
        local detail = type(row.error_msg) == "string" and row.error_msg ~= "" and row.error_msg or tostring(row.error_code or "parse failed")
        return problem("bad_request", "Qwen could not parse document: " .. detail)
      else
        next_pending[#next_pending + 1] = id
      end
    end
    for _, id in ipairs(pending) do
      if not seen[id] then next_pending[#next_pending + 1] = id end
    end
    pending = next_pending
    if #pending > 0 then
      if time.monotonic() >= deadline then
        return problem("server", "Qwen document parsing timed out")
      end
      time.sleep("1s")
    end
  end
  return nil
end

local function build_file_entry(item)
  local meta = { name = item.name, size = item.size, content_type = item.mime_type }
  local file_class = "document"
  local show_type = "file"
  local green_net = "success"
  local duration_ms = nil
  if item.filetype == "image" then
    file_class = "vision"
    show_type = "image"
  elseif item.filetype == "file" then
    file_class = "document"
    show_type = "file"
    meta.parse_meta = { parse_status = item.parse_status or "success" }
  elseif item.filetype == "video" then
    file_class = "video"
    show_type = "file"
    green_net = "greening"
    duration_ms = 0
  elseif item.filetype == "audio" then
    file_class = "audio"
    show_type = "audio"
    duration_ms = 0
  end
  local entry = {
    type = item.filetype,
    file = {
      created_at = item.created_at,
      data = json.object(),
      filename = item.name,
      hash = json.null,
      id = item.id,
      user_id = item.user_id,
      meta = meta,
      update_at = item.created_at,
      lastModified = item.created_at,
      name = item.name,
      webkitRelativePath = "",
      size = item.size,
      type = item.mime_type,
    },
    id = item.id,
    url = item.url,
    name = item.name,
    collection_name = "",
    progress = 0,
    status = "uploaded",
    greenNet = green_net,
    size = item.size,
    error = "",
    itemId = crypto.uuid(),
    file_type = item.mime_type,
    showType = show_type,
    file_class = file_class,
    uploadTaskId = crypto.uuid(),
  }
  if duration_ms ~= nil then entry.durationMs = duration_ms end
  return entry
end

local function prepare_files(ctx, credential_id, account, token, messages)
  local attachments = {}
  for _, message in ipairs(messages or {}) do
    if type(message.content) == "table" then
      for _, part in ipairs(message.content) do
        if part.type == "image_url" or part.type == "video_url" or part.type == "file" or part.type == "input_audio" then
          local blob, raw_url = resolve_part_blob(ctx, part)
          if blob ~= nil then
            local filetype = classify_attachment(part, blob.mime_type)
            local filename = blob.filename ~= "" and blob.filename or default_filename(filetype, blob.mime_type, raw_url)
            attachments[#attachments + 1] = { blob = blob, filename = filename, filetype = filetype }
          end
        end
      end
    end
  end
  if #attachments == 0 then return {}, nil end
  local limits = fetch_upload_limits(ctx, account, token)
  local counts = { image = 0, file = 0, video = 0, audio = 0 }
  local max_counts = { image = limits.image_max_count, file = limits.doc_max_count, video = limits.video_max_count, audio = limits.audio_max_count }
  local max_sizes_mb = { image = limits.image_max_size, file = limits.doc_max_size, video = limits.video_max_size, audio = limits.audio_max_size }
  for _, item in ipairs(attachments) do
    counts[item.filetype] = (counts[item.filetype] or 0) + 1
    if counts[item.filetype] > max_counts[item.filetype] then
      return nil, problem("bad_request", "too many " .. item.filetype .. " attachments (max " .. tostring(max_counts[item.filetype]) .. ")")
    end
    local max_bytes = max_sizes_mb[item.filetype] * 1024 * 1024
    if item.blob.size > max_bytes then
      return nil, problem("bad_request", item.filetype .. " attachment exceeds Qwen limit (" .. tostring(max_sizes_mb[item.filetype]) .. " MiB)")
    end
  end
  local uploaded = {}
  for _, item in ipairs(attachments) do
    local result, upload_err = errors.try(upload_blob, ctx, credential_id, account, token, item.blob, item.filename, item.filetype)
    if upload_err then return nil, problem("bad_request", upload_err.message) end
    uploaded[#uploaded + 1] = result
  end
  local parse_issue = parse_documents(ctx, account, token, uploaded)
  if parse_issue ~= nil then return nil, parse_issue end
  local entries = {}
  for _, item in ipairs(uploaded) do
    entries[#entries + 1] = build_file_entry(item)
  end
  return entries, nil
end

local function utf8_safe(value)
  if type(value) ~= "string" or value == "" then return "" end
  if encoding.utf8.valid(value) then return value end
  return encoding.utf8.sanitize(value)
end

-- Qwen thinking_summary frames carry the full summary text so far. If upstream
-- revises earlier text, advancing only to a UTF-8 leading byte avoids slicing
-- mid-rune and sending invalid UTF-8 to reply:reasoning.
local function summary_delta(previous, current)
  if type(previous) ~= "string" or previous == "" then
    return utf8_safe(current) .. "\n"
  end
  if #current <= #previous then
    return ""
  end
  if string.sub(current, 1, #previous) == previous then
    return utf8_safe(string.sub(current, #previous + 1))
  end
  local index = #previous + 1
  while index <= #current do
    local byte = string.byte(current, index)
    if byte < 128 or byte >= 192 then
      break
    end
    index = index + 1
  end
  if index > #current then
    return ""
  end
  return utf8_safe(string.sub(current, index))
end

-- thinking_summary frames repeat the whole summary so far: titles and
-- thoughts are arrays that grow. Only the new text goes out.
local function emit_summary(state, extra, sink)
  local titles = ((extra or {}).summary_title or {}).content or {}
  local thoughts = ((extra or {}).summary_thought or {}).content or {}
  for i = 1, math.max(#titles, #thoughts) do
    local title = titles[i]
    if type(title) == "string" and state.titles[i] == nil then
      state.titles[i] = true
      sink("reasoning", (i > 1 and "\n" or "") .. utf8_safe(title) .. "\n")
    end
    local thought = thoughts[i]
    if type(thought) == "string" then
      local previous = state.thoughts[i]
      if type(previous) ~= "string" then previous = "" end
      local delta = summary_delta(previous, thought)
      if #thought > #previous then state.thoughts[i] = thought end
      if delta ~= "" then sink("reasoning", delta) end
    end
  end
end

local NATIVE_TOOL_ERROR_PREFIX = "Tool "
local MAX_NATIVE_TOOL_ERROR_BYTES = 128

-- Holds only an opening "Tool ..." line (up to 128 bytes) when tools are
-- active, so chat.qwen.ai's server-side "Tool <name> does not exists." reply
-- does not slip through as a normal answer.
local function emit_answer_text(state, text, sink)
  if text == "" then return end
  if not state.check_native_tool_error or state.answer_flushed then
    sink("content", text)
    return
  end
  local candidate = (state.answer_hold or "") .. text
  local prefix_len = math.min(#candidate, #NATIVE_TOOL_ERROR_PREFIX)
  local could_match = #candidate <= MAX_NATIVE_TOOL_ERROR_BYTES
    and not contains(candidate, "\n")
    and string.sub(candidate, 1, prefix_len) == string.sub(NATIVE_TOOL_ERROR_PREFIX, 1, prefix_len)
  if could_match then
    state.answer_hold = candidate
    return
  end
  state.answer_hold = ""
  state.answer_flushed = true
  sink("content", candidate)
end

local function finish_answer(state, sink)
  local held = state.answer_hold or ""
  if not state.answer_flushed and held ~= "" then
    local trimmed = trim(held)
    if string.match(trimmed, "^Tool .+ does not exists%.$") then
      state.issue = problem("server", "Qwen rejected a native tool call: " .. trimmed)
      return true
    end
    state.answer_hold = ""
    state.answer_flushed = true
    sink("content", held)
  end
  state.finished = true
  return true
end

-- One stream can carry two generations (two response.created frames). The
-- first response_id that sends a choice is followed, the other is dropped.
-- Returns true once the stream has delivered its answer or its failure: the
-- server may keep the connection open after the final frame.
local function handle_line(state, line, sink)
  local data = string.match(line, "^data:%s?(.*)$")
  if data == nil then
    if line ~= "" and #state.plain < 64 then state.plain[#state.plain + 1] = line end
    return false
  end
  if data == "" or data == "[DONE]" then return false end
  local frame = decode_json(data)
  if frame == nil then return false end
  if frame.error ~= nil then
    state.issue = classify(200, type(frame.error) == "table" and json.encode(frame.error) or tostring(frame.error))
    return true
  end
  local choice = type(frame.choices) == "table" and frame.choices[1] or nil
  local delta = type(choice) == "table" and choice.delta or nil
  if type(delta) ~= "table" then return false end
  if frame.response_id ~= nil then
    if state.response_id == nil then state.response_id = frame.response_id end
    if frame.response_id ~= state.response_id then return false end
  end
  if type(frame.usage) == "table" and next(frame.usage) ~= nil then state.usage = frame.usage end
  local phase = delta.phase
  if phase == "answer" then
    if type(delta.extra) == "table" and delta.extra.update_member == true then
      -- The answer text names the limit, for example "You've reached
      -- today's Qwen4-Max limit": it is per model, not per account.
      local text = type(delta.content) == "string" and delta.content or ""
      state.issue = problem("model_limit", text ~= "" and text or "Qwen reached the limit of this model")
      return true
    end
    if type(delta.content) == "string" and delta.content ~= "" then emit_answer_text(state, utf8_safe(delta.content), sink) end
    if delta.status == "finished" then
      return finish_answer(state, sink)
    end
  elseif phase == "thinking_summary" then
    emit_summary(state, delta.extra, sink)
  elseif phase == "think" then
    if type(delta.content) == "string" and delta.content ~= "" then sink("reasoning", utf8_safe(delta.content)) end
  end
  return false
end

-- Runs one completion. sink(kind, text) receives "reasoning" and "content"
-- in order. Returns the upstream usage or a problem.
local function run_completion(ctx, credential_id, account, token, model, search, request, tool_context, sink, reused_chat)
  local session_id = ctx.session and ctx.session.id or nil
  local can_reuse = tool_context == nil and type(session_id) == "string" and session_id ~= ""
  local chat_id, parent_id, messages = nil, nil, request.messages
  if reused_chat ~= nil then
    chat_id, parent_id, messages = reused_chat.chat_id, reused_chat.parent_id, reused_chat.messages
  else
    local created_id, chat_issue = create_chat(ctx, account, token, model)
    if chat_issue ~= nil then
      ctx.log:warn("chat not created", { reason = chat_issue.kind, detail = chat_issue.message })
      return nil, chat_issue
    end
    chat_id = created_id
  end
  local state = {
    titles = {},
    thoughts = {},
    plain = {},
    check_native_tool_error = tool_context ~= nil and tool_context.mode ~= "none",
    answer_hold = "",
    answer_flushed = false,
  }
  local uploaded_files, file_issue = prepare_files(ctx, credential_id, account, token, messages)
  if file_issue ~= nil then
    if reused_chat ~= nil then delete_chat_session(ctx, session_id) end
    if reused_chat == nil then delete_chat(ctx, account, token, chat_id) end
    return nil, file_issue
  end
  local head_issue = nil
  local response, transport_issue = container_post(ctx,
    egress_payload(account, token, "POST", "/api/v2/chat/completions?chat_id=" .. chat_id,
      completion_body(chat_id, parent_id, messages, model, search, request, tool_context, uploaded_files)),
    { stream = true, timeout = STREAM_TIMEOUT })
  if response ~= nil then
    if response.status ~= 200 then
      head_issue = egress_issue(response) or classify(response.status, response.body)
    else
      local _, failure = errors.try(function()
        for line in response:lines() do
          if handle_line(state, line, sink) then break end
        end
      end)
      if failure and not state.finished and state.issue == nil then
        transport_issue = problem("transport", failure.message, { failure = failure })
      end
    end
  end
  local keep_chat = can_reuse and state.finished and type(state.response_id) == "string" and state.response_id ~= ""
  if keep_chat then
    save_chat_session(ctx, session_id, credential_id, chat_id, state.response_id, model, search)
  else
    if reused_chat ~= nil then delete_chat_session(ctx, session_id) end
    delete_chat(ctx, account, token, chat_id)
  end
  if head_issue ~= nil then return nil, head_issue end
  if state.finished then return state.usage, nil end
  if state.issue ~= nil then return nil, state.issue end
  if transport_issue ~= nil then return nil, transport_issue end
  if #state.plain > 0 then return nil, classify(200, table.concat(state.plain, "\n")) end
  return nil, problem("server", "the Qwen stream ended before the answer finished")
end

local function account_of(data)
  data = data or {}
  if type(data.email) ~= "string" or data.email == "" or type(data.password_hash) ~= "string" then return nil end
  return { email = data.email, password_hash = data.password_hash }
end

-- One account: a token, the completion, and one more try when the first
-- fails before any output. A rejected token is renewed for the second try;
-- a challenged page is replaced by the container. A second failure of the
-- same kind blames the account.
local function attempt(ctx, credential, account, model, search, request, tool_context, output)
  local token, issue = access_token(ctx, account, false)
  if token == nil then return nil, issue end
  disable_memory(ctx, account, token)
  local reused_chat = nil
  if tool_context == nil then
    local saved = load_chat_session(ctx, ctx.session and ctx.session.id, credential.id, model, search)
    local delta = saved ~= nil and delta_messages_of(request.messages) or nil
    if saved ~= nil and delta ~= nil then
      reused_chat = { chat_id = saved.chat_id, parent_id = saved.parent_id, messages = delta }
    end
  end
  local usage, completion_issue = run_completion(ctx, credential.id, account, token, model, search, request, tool_context, output.sink, reused_chat)
  if completion_issue == nil or output.delivered() then
    return usage, completion_issue
  end
  -- If a reused upstream chat failed before output, retry once in a fresh chat
  -- with the full transcript before blaming the account.
  if reused_chat ~= nil and completion_issue.kind ~= "auth" and completion_issue.kind ~= "challenge" and completion_issue.kind ~= "model_limit" then
    output.reset()
    usage, completion_issue = run_completion(ctx, credential.id, account, token, model, search, request, tool_context, output.sink, nil)
    if completion_issue == nil or output.delivered() then
      return usage, completion_issue
    end
  end
  if completion_issue.kind ~= "auth" and completion_issue.kind ~= "challenge" then
    return usage, completion_issue
  end
  if completion_issue.kind == "auth" then
    token, issue = access_token(ctx, account, true)
    if token == nil then return nil, issue end
  end
  local first_kind = completion_issue.kind
  output.reset()
  usage, completion_issue = run_completion(ctx, credential.id, account, token, model, search, request, tool_context, output.sink, nil)
  if completion_issue ~= nil and completion_issue.kind == first_kind then
    completion_issue.kind = first_kind == "auth" and "invalid_credentials" or "risk"
  end
  return usage, completion_issue
end

-- Tries usable accounts in turn until one answers. output = {sink,
-- delivered, reset}: after the first delivered byte a failure is final. A
-- model test is a probe: like ctx:attempt in probe mode it never cools,
-- rejects, sticks or records a model limit.
local function serve(ctx, request, output, tool_context)
  local probe = ctx.kind == "test"
  local model, search = upstream_model(request.model)
  local tried, limited, last_issue = 0, 0, nil
  for _, credential in ipairs(ctx.credentials:usable()) do
    local account = account_of(credential.data)
    -- The "-search" variant of a model spends the limit of the model.
    local limit = ctx.usage:meter("daily_model", { credential = credential.id, model = model })
    if account ~= nil and limit ~= nil and limit.exhausted then
      limited = limited + 1
    elseif account ~= nil then
      tried = tried + 1
      output.reset()
      local usage, issue = attempt(ctx, credential, account, model, search, request, tool_context, output)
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
        -- The account keeps serving other models.
        limited = limited + 1
        credential:observe("daily_model", { exhausted = true, model = model })
        ctx.log:info("model limit reached", { credential_id = credential.id, model = model })
      elseif LIMIT_KINDS[issue.kind] then
        -- Qwen never says for how long. Risk control escalates while an
        -- account keeps calling, so the pause must grow.
        credential:cool(nil, { reason = issue.kind })
        ctx.log:info("credential cooled", { credential_id = credential.id, reason = issue.kind, detail = issue.message })
      elseif issue.kind == "invalid_credentials" or issue.kind == "auth" then
        credential:reject("invalid_credentials")
      else
        error(call_error(issue))
      end
    end
  end
  -- usable() skips closed accounts, so an empty list means either none is
  -- signed in or every one waits.
  if tried == 0 and limited > 0 then
    error(errors.rate_limit("every Qwen account reached today's limit for " .. model .. ": pick another model"))
  end
  if tried == 0 then
    error(errors.rate_limit("no Qwen account is available: sign one in or wait until one returns"))
  end
  local reason = last_issue.kind == "risk" and "Qwen risk control blocked the request" or last_issue.message
  error(errors.rate_limit("no Qwen account accepted the request: " .. reason))
end

local function write_qwen_usage(reply, usage)
  if type(usage) ~= "table" then return end
  local input_details = type(usage.input_tokens_details) == "table" and usage.input_tokens_details or {}
  local prompt_details = type(usage.prompt_tokens_details) == "table" and usage.prompt_tokens_details or {}
  local output_details = type(usage.output_tokens_details) == "table" and usage.output_tokens_details or {}
  reply:usage {
    input_tokens = tonumber(usage.input_tokens or usage.prompt_tokens) or 0,
    output_tokens = tonumber(usage.output_tokens or usage.completion_tokens) or 0,
    cached_tokens = tonumber(prompt_details.cached_tokens) or 0,
    reasoning_tokens = tonumber(output_details.reasoning_tokens) or 0,
    audio_input_tokens = tonumber(input_details.audio_tokens or usage.audio_tokens) or 0,
    image_input_tokens = tonumber(input_details.image_tokens or usage.image_tokens) or 0,
    video_input_tokens = tonumber(input_details.video_tokens or usage.video_tokens) or 0,
  }
end

local function chat(ctx, request, reply)
  prompt_tools.run_chat(ctx, request, reply, {
    provider_name = "Qwen Web",
    write_usage = write_qwen_usage,
    execute = function(current_request, output, tool_context)
      return serve(ctx, current_request, output, tool_context)
    end,
  })
end

-- ---------------------------------------------------------------------------
-- Image generation and editing (t2i / image_edit)
-- ---------------------------------------------------------------------------

local function image_ratio(size)
  if type(size) ~= "string" or size == "" then return "1:1" end
  return IMAGE_RATIO_MAP[size] or "1:1"
end

local function video_ratio(size, aspect_ratio)
  if type(aspect_ratio) == "string" and aspect_ratio ~= "" then
    return VIDEO_RATIO_MAP[string.lower(aspect_ratio)] or aspect_ratio
  end
  if type(size) == "string" and size ~= "" then
    return VIDEO_RATIO_MAP[size] or "16:9"
  end
  return "16:9"
end

local function video_resolution(raw)
  if type(raw) ~= "string" or raw == "" then return "480P" end
  local upper = string.upper(raw)
  if upper == "480P" or upper == "720P" or upper == "1080P" then return upper end
  return "480P"
end

local function extract_image_url(line)
  local data = string.match(line, "^data:%s?(.*)$")
  if data == nil or data == "" or data == "[DONE]" then return nil, nil end
  local frame = decode_json(data)
  if frame == nil then return nil, nil end
  if frame.error ~= nil then
    return nil, classify(200, type(frame.error) == "table" and json.encode(frame.error) or tostring(frame.error))
  end
  local choice = type(frame.choices) == "table" and frame.choices[1] or nil
  local delta = type(choice) == "table" and choice.delta or nil
  if type(delta) ~= "table" then return nil, nil end
  if delta.phase == "image_gen" and delta.status == "finished" then
    if type(delta.content) == "string" and string.sub(delta.content, 1, 8) == "https://" then
      return delta.content, nil
    end
    local infos = delta.extra and delta.extra.tool_result and delta.extra.tool_result.resource_infos
    if type(infos) == "table" then
      for _, info in ipairs(infos) do
        if info.type == "generate_image" and type(info.image) == "string" and info.image ~= "" then
          return info.image, nil
        end
      end
    end
  end
  return nil, nil
end

local function images(ctx, request)
  local ratio = image_ratio(request.size)
  local prompt = request.prompt or ""
  if request.operation == "variation" and prompt == "" then
    prompt = "Create a variation of this image."
  end
  local image_model = (type(request.model) == "string" and request.model ~= "") and request.model or IMAGE_MODEL_ID
  local last_issue = nil
  for _, credential in ipairs(ctx.credentials:usable()) do
    local account = account_of(credential.data)
    if account ~= nil then
      local token, issue = access_token(ctx, account, false)
      if token ~= nil then
        local files = {}
        local upload_issue = nil
        local blob = request.image_blob
        if blob == nil and type(request.image) == "string" and request.image ~= "" then
          blob = ctx.blobs:from_data_url("data:image/png;base64," .. encoding.base64.encode(request.image), { filename = request.image_name or "image.png" })
        end
        if blob ~= nil then
          local name = (type(request.image_name) == "string" and request.image_name ~= "") and request.image_name or default_filename("image", blob.mime_type)
          local uploaded, upload_err = errors.try(upload_blob, ctx, credential.id, account, token, blob, name, "image")
          if upload_err then
            upload_issue = problem("bad_request", upload_err.message)
          else
            files[#files + 1] = build_file_entry(uploaded)
          end
        end
        if upload_issue ~= nil then error(call_error(upload_issue)) end
        local chat_id, chat_issue = create_chat(ctx, account, token, "qwen3.7-plus", "t2i", prompt)
        if chat_issue == nil then
          local timestamp = now()
          local body = json.encode({
            stream = true, version = "2.1", incremental_output = true,
            chatId = chat_id, chat_id = chat_id, chat_mode = "normal", model = "qwen3.7-plus",
            parentId = "", parent_id = json.null, timestamp = timestamp, size = ratio,
            messages = { {
              id = json.null, fid = crypto.uuid(), parentId = json.null, parent_id = json.null, childrenIds = { crypto.uuid() },
              role = "user", content = prompt, user_action = "chat", files = json.array(files),
              timestamp = timestamp, models = { "qwen3.7-plus" }, model = "", chat_type = "t2i", sub_chat_type = "t2i",
              feature_config = { thinking_enabled = false, output_schema = "phase", research_mode = "normal", auto_thinking = false, thinking_mode = "Fast", auto_search = true },
              extra = { meta = { subChatType = "t2i", size = ratio, model = image_model } },
            } },
          })
          local response, req_issue = container_post(ctx,
            egress_payload(account, token, "POST", "/api/v2/chat/completions?chat_id=" .. chat_id, body),
            { stream = true, timeout = EGRESS_TIMEOUT })
          local image_url = nil
          if response ~= nil and response.status == 200 then
            local _, stream_err = errors.try(function()
              for line in response:lines() do
                local url, frame_issue = extract_image_url(line)
                if frame_issue ~= nil then
                  req_issue = frame_issue
                  break
                end
                if url ~= nil then
                  image_url = url
                  break
                end
              end
            end)
            if stream_err and image_url == nil and req_issue == nil then
              req_issue = problem("transport", stream_err.message, { failure = stream_err })
            end
          elseif response ~= nil then
            req_issue = egress_issue(response) or classify(response.status, response.body)
          end
          delete_chat(ctx, account, token, chat_id)
          if image_url ~= nil then
            return { images = { { url = image_url } } }
          end
          last_issue = req_issue or problem("server", "Qwen did not return a generated image URL")
        else
          last_issue = chat_issue
        end
      else
        last_issue = issue
      end
      if last_issue ~= nil and not LIMIT_KINDS[last_issue.kind] then error(call_error(last_issue)) end
      if last_issue ~= nil and LIMIT_KINDS[last_issue.kind] then credential:cool(nil, { reason = last_issue.kind }) end
    end
  end
  if last_issue ~= nil then error(call_error(last_issue)) end
  error(errors.rate_limit("no Qwen account is available for image generation"))
end

-- ---------------------------------------------------------------------------
-- Video generation (t2v)
-- ---------------------------------------------------------------------------

local function video_store(ctx)
  return ctx.storage("video_jobs")
end

local function find_credential(ctx, credential_id)
  if type(credential_id) == "string" and credential_id ~= "" then
    local found = ctx.credentials:get(credential_id)
    if found ~= nil then return found end
  end
  for _, credential in ipairs(ctx.credentials:usable()) do
    return credential
  end
  return nil
end

local function video_create(ctx, request)
  local prompt = request.prompt or ""
  local ratio = video_ratio(request.size, request.aspect_ratio)
  local resolution = video_resolution(request.resolution)
  local duration = tonumber(request.duration) or 2
  if duration < 2 then duration = 2 end
  local root_model = (type(request.model) == "string" and request.model ~= "") and request.model or VIDEO_MODEL_ID
  local generate_audio = request.generate_audio ~= false
  local estimated_credits = 15
  local last_issue = nil
  for _, credential in ipairs(ctx.credentials:usable()) do
    local account = account_of(credential.data)
    if account ~= nil then
      local token, issue = access_token(ctx, account, false)
      if token ~= nil then
        local verify_resp, verify_issue = page_request(ctx, account, token, "POST", "/api/v2/entitlement/credits/verify", json.encode({
          chat_type = "t2v",
          task_info = { create_credits = estimated_credits },
        }))
        if verify_issue ~= nil then
          last_issue = verify_issue
        else
          local verify_decoded = decode_json(verify_resp.body)
          if verify_resp.status ~= 200 or (verify_decoded and verify_decoded.data and verify_decoded.data.access == false) then
            last_issue = problem("quota", "Qwen denied video generation credits")
          else
            local chat_id, chat_issue = create_chat(ctx, account, token, "qwen3.7-plus", "t2v", prompt)
            if chat_issue ~= nil then
              last_issue = chat_issue
            else
              local timestamp = now()
              local biz_data = json.encode({
                bizScene = "genVideo",
                req = {
                  rootModel = root_model,
                  genMode = "vid_gen",
                  panelMode = "vid_gen",
                  scene = "t2v",
                  params = { resolution = resolution, duration = duration, ratio = ratio, audio = generate_audio },
                  media = json.array({}),
                },
              })
              local body = json.encode({
                stream = false, version = "2.1", incremental_output = true,
                chatId = chat_id, chat_id = chat_id, chat_mode = "normal", model = "qwen3.7-plus",
                parentId = "", parent_id = json.null, timestamp = timestamp, size = ratio,
                messages = { {
                  id = json.null, fid = crypto.uuid(), parentId = json.null, parent_id = json.null, childrenIds = { crypto.uuid() },
                  role = "user", content = prompt, user_action = "chat", files = json.array({}),
                  timestamp = timestamp, models = { "qwen3.7-plus" }, model = "", chat_type = "t2v", sub_chat_type = "zaodian_generate_video",
                  feature_config = { thinking_enabled = false, output_schema = "phase", research_mode = "normal", auto_thinking = false, thinking_mode = "Fast", auto_search = true },
                  extra = { meta = { size = ratio, biz_data = biz_data, subChatType = "zaodian_generate_video", videoGenerationMode = "omni_reference" } },
                } },
              })
              local resp, req_issue = page_request(ctx, account, token, "POST", "/api/v2/chat/completions?chat_id=" .. chat_id, body)
              if req_issue ~= nil then
                delete_chat(ctx, account, token, chat_id)
                last_issue = req_issue
              else
                local decoded = decode_json(resp.body)
                local msg = decoded and decoded.success ~= false and decoded.data and type(decoded.data.messages) == "table" and decoded.data.messages[1] or nil
                local record_id = msg and msg.extra and msg.extra.tool_result and msg.extra.tool_result.record_id or nil
                if type(record_id) ~= "string" or record_id == "" then
                  delete_chat(ctx, account, token, chat_id)
                  last_issue = classify(resp.status, resp.body)
                else
                  local consumed = msg.extra and msg.extra.quota and tonumber(msg.extra.quota.consume_amount) or nil
                  ctx.log:info("video job started", { job_id = record_id, model = root_model, credits_consumed = consumed })
                  video_store(ctx):set(record_id, {
                    chat_id = chat_id,
                    credential_id = credential.id,
                    consumed = consumed,
                  }, VIDEO_JOB_TTL_SECONDS)
                  return { id = record_id, status = "in_progress" }
                end
              end
            end
          end
        end
      else
        last_issue = issue
      end
      if last_issue ~= nil and not LIMIT_KINDS[last_issue.kind] then error(call_error(last_issue)) end
    end
  end
  if last_issue ~= nil then error(call_error(last_issue)) end
  error(errors.rate_limit("no Qwen account is available for video generation"))
end

local function video_poll(ctx, request)
  local job_id = request.job_id
  local saved = video_store(ctx):get(job_id) or {}
  local credential = find_credential(ctx, saved.credential_id)
  if credential == nil then error(errors.unavailable("no Qwen account available to poll video job")) end
  local account = account_of(credential.data)
  local token, issue = access_token(ctx, account, false)
  if token == nil then error(call_error(issue)) end
  local response, req_issue = page_request(ctx, account, token, "GET", "/api/v2/task/status/" .. job_id, nil)
  if req_issue ~= nil then error(call_error(req_issue)) end
  local decoded = decode_json(response.body)
  local data = decoded and decoded.success ~= false and decoded.data or nil
  if response.status ~= 200 or type(data) ~= "table" then
    error(call_error(classify(response.status, response.body)))
  end
  local task_status = data.task_status
  if task_status == "success" and (data.media_status == nil or data.media_status == "ready") then
    local video_url = type(data.content) == "string" and data.content ~= "" and data.content or nil
    if video_url == nil and data.tool_result and type(data.tool_result.resource_infos) == "table" then
      for _, info in ipairs(data.tool_result.resource_infos) do
        if info.type == "generate_video" and type(info.video) == "string" and info.video ~= "" then
          video_url = info.video
          break
        end
      end
    end
    saved.video_url = video_url
    video_store(ctx):set(job_id, saved, VIDEO_JOB_TTL_SECONDS)
    if type(saved.chat_id) == "string" and saved.chat_id ~= "" and not saved.deleted then
      delete_chat(ctx, account, token, saved.chat_id)
      saved.deleted = true
      video_store(ctx):set(job_id, saved, VIDEO_JOB_TTL_SECONDS)
    end
    return { id = job_id, status = "completed", urls = video_url and { video_url } or nil }
  end
  if task_status == "failed" or task_status == "error" or task_status == "cancelled" then
    if type(saved.chat_id) == "string" and saved.chat_id ~= "" and not saved.deleted then
      delete_chat(ctx, account, token, saved.chat_id)
      saved.deleted = true
      video_store(ctx):set(job_id, saved, VIDEO_JOB_TTL_SECONDS)
    end
    return { id = job_id, status = "failed", error = type(data.message) == "string" and data.message or "video generation failed" }
  end
  return { id = job_id, status = "in_progress" }
end

local function video_content(ctx, request)
  local saved = video_store(ctx):get(request.job_id) or {}
  local video_url = saved.video_url
  if type(video_url) ~= "string" or video_url == "" then
    local polled = video_poll(ctx, request)
    if polled.status ~= "completed" or type(polled.urls) ~= "table" or #polled.urls == 0 then
      error(errors.unavailable("video is not ready yet"))
    end
    video_url = polled.urls[1]
  end
  local response = ctx.http:get(video_url, { stream = true, timeout = UPLOAD_TIMEOUT })
  if response.status < 200 or response.status >= 300 then
    error(errors.upstream("Qwen video download failed with status " .. tostring(response.status)))
  end
  return { response = response, content_type = response:header("content-type") or "video/mp4" }
end

-- ---------------------------------------------------------------------------
-- Model cards
-- ---------------------------------------------------------------------------

local function has_value(list, wanted)
  for _, value in ipairs(list or {}) do
    if value == wanted then return true end
  end
  return false
end

local function model_cards(entry)
  local meta = (entry.info or {}).meta or {}
  local capabilities = meta.capabilities or {}
  local inputs = { "text" }
  if capabilities.vision == true then inputs[#inputs + 1] = "image" end
  if capabilities.audio == true then inputs[#inputs + 1] = "audio" end
  if capabilities.video == true then inputs[#inputs + 1] = "video" end
  if capabilities.document == true then inputs[#inputs + 1] = "file" end
  local card = {
    name = entry.id,
    display_name = entry.name or entry.id,
    description = meta.short_description,
    context_window = meta.max_context_length,
    max_output_tokens = meta.max_summary_generation_length or meta.max_generation_length,
    input_modalities = inputs,
    output_modalities = { "text" },
    parameters = { "tools", "tool_choice", "parallel_tool_calls" },
  }
  if capabilities.thinking == true then
    card.parameters = { "tools", "tool_choice", "parallel_tool_calls", "reasoning", "reasoning_effort" }
    card.reasoning = { efforts = { "high", "medium", "none" }, default_effort = "medium", enabled_by_default = true }
  end
  local cards = { card }
  if capabilities.search == true then
    local search = {}
    for key, value in pairs(card) do search[key] = value end
    search.name = entry.id .. SEARCH_SUFFIX
    search.display_name = card.display_name .. " Search"
    search.description = "Qwen web chat with web search."
    cards[#cards + 1] = search
  end
  return cards
end

local function list_models(ctx)
  local account = nil
  for _, credential in ipairs(ctx.credentials:usable()) do
    account = account or account_of(credential.data)
  end
  if account == nil then return {} end
  local token, issue = access_token(ctx, account, false)
  if token == nil then error(call_error(issue)) end
  local response, request_issue = page_request(ctx, account, token, "GET", "/api/v2/models/", nil)
  if request_issue ~= nil then error(call_error(request_issue)) end
  local decoded = decode_json(response.body)
  local data = decoded and decoded.data
  local entries = type(data) == "table" and data.data or nil
  if response.status ~= 200 or type(entries) ~= "table" then
    error(call_error(classify(response.status, response.body)))
  end
  local cards = {}
  for _, entry in ipairs(entries) do
    local info = entry.info or {}
    local meta = info.meta or {}
    if info.is_active ~= false and has_value(meta.chat_type, "t2t") then
      for _, card in ipairs(model_cards(entry)) do cards[#cards + 1] = card end
    end
  end
  cards[#cards + 1] = {
    name = IMAGE_MODEL_ID,
    display_name = "Qwen-Image 3.0",
    description = "Qwen image generation and editing.",
    serves = { "images" },
    input_modalities = { "text", "image" },
    output_modalities = { "image" },
  }
  cards[#cards + 1] = {
    name = VIDEO_MODEL_ID,
    display_name = "HappyWan",
    description = "Qwen video generation.",
    serves = { "videos" },
    input_modalities = { "text" },
    output_modalities = { "video" },
  }
  return cards
end

-- ---------------------------------------------------------------------------
-- Sign-in
-- ---------------------------------------------------------------------------

local FAILURE_KEYS = {
  invalid_credentials = "qwen.error.invalid_credentials",
  blocked = "qwen.error.blocked",
  unavailable = "qwen.error.unavailable",
}

local sign_in_view = ui.view("sign_in", {
  init = function()
    return {}
  end,

  render = function(view)
    local state = view.state
    return ui.vstack {
      ui.when(state.problem ~= nil, ui.banner { t(state.problem or "qwen.error.unavailable"), tint = "danger" }),
      ui.when(state.detail ~= nil, ui.code { state.detail or "" }),
      ui.text { t"qwen.sign_in.subtitle", tint = "neutral" },
      ui.input { bind = "email", label = t"qwen.field.email", placeholder = "you@example.com", kind = "email", required = true },
      ui.secret { bind = "password", label = t"qwen.field.password", required = true },
      ui.link { t"qwen.sign_in.open", url = SIGN_IN_URL },
      ui.button { t"qwen.sign_in.submit", style = "primary", on_click = "sign_in", busy = true },
    }
  end,

  actions = {
    sign_in = function(view, ctx)
      local state = view.state
      state.problem, state.detail = nil, nil
      local email = string.lower(trim(state.email))
      if email == "" or type(state.password) ~= "string" or state.password == "" then
        state.problem = "qwen.error.missing_fields"
        return
      end
      local password_hash = crypto.sha256(state.password, "hex")
      local session, issue = sign_in(ctx, email, password_hash)
      if session == nil then
        ctx.log:warn("account sign-in fails", { reason = issue.kind, detail = issue.message })
        state.problem = FAILURE_KEYS[issue.kind] or "qwen.error.unavailable"
        state.detail = issue.message
        return
      end
      ctx.log:info("account signed in", {})
      view:save_credential({ email = email, password_hash = password_hash }, { label = email })
    end,
  },
})

-- ---------------------------------------------------------------------------
-- Tests
-- ---------------------------------------------------------------------------

local function test_credential(ctx, credential)
  local account = account_of(credential.data)
  if account == nil then return "unhealthy", "the credential has no email or password hash" end
  local token, issue = access_token(ctx, account, true)
  if token ~= nil then return "healthy" end
  if issue.kind == "invalid_credentials" then return "unhealthy", issue.message end
  return "unknown", issue.kind .. ": " .. issue.message
end

local function test_model(ctx, model)
  if model.family ~= "chat" then
    return "unknown", "no probe for " .. tostring(model.family)
  end
  local content = {}
  local output = {
    sink = function(kind, text)
      if kind == "content" then content[#content + 1] = text end
    end,
    delivered = function() return false end,
    reset = function() content = {} end,
  }
  local probe_messages = { { role = "user", content = "hi" } }
  if model.input == "image" then
    local blob = ctx.blobs:from_data_url(TINY_PNG_DATA_URL, { filename = "probe.png" })
    probe_messages = { { role = "user", content = {
      { type = "text", text = "Describe this image in one word." },
      { type = "image_url", image_url = {}, blob = blob },
    } } }
  end
  local _, failure = errors.try(serve, ctx, {
    model = model.name,
    messages = probe_messages,
    reasoning_effort = "none",
  }, output, nil)
  if failure then
    if errors.is(failure, "rate_limit") then return "limited", failure.message end
    if errors.is(failure, "model_not_found") or errors.is(failure, "upstream_error") then return "unhealthy", failure.message end
    return "unknown", failure.message
  end
  return "healthy", nil, string.sub(table.concat(content), 1, 60)
end

-- ---------------------------------------------------------------------------
-- Provider
-- ---------------------------------------------------------------------------

plugin.provider("qwen-web", {
  media = "handles",
  proxy = {},
  credentials = {
    { id = "sign_in", label = t"qwen.sign_in", view = sign_in_view, reauth = true },
    validate = function(_, data)
      local account = account_of(data)
      if account == nil then
        error(errors.invalid_request("set the email and the password hash"))
      end
      if not string.match(account.password_hash, "^" .. string.rep("%x", 64) .. "$") then
        error(errors.invalid_request("the password hash must be 64 hex characters", { param = "password_hash" }))
      end
      return account
    end,
    label = function(data)
      return data.email
    end,
    billing = "free",
  },

  -- Qwen says only that the limit is reached, without numbers or a reset.
  meters = {
    daily_model = { title = t"qwen.meter.daily_model", unit = "requests", scope = "credential_model", window = "1d" },
  },

  models = list_models,
  chat = chat,
  images = images,
  videos = {
    create = video_create,
    poll = video_poll,
    content = video_content,
  },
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
    -- Deletes expired reused chats so the account sidebar stays clean.
    cleanup_chats = {
      every = "5m",
      timeout = "1m",
      run = function(ctx)
        local active = chat_sessions(ctx):get(CHAT_SESSION_INDEX_KEY)
        if type(active) ~= "table" then return end
        local accounts = {}
        for _, credential in ipairs(ctx.credentials:all()) do
          accounts[credential.id] = account_of(credential.data)
        end
        local timestamp = now()
        for session_id, entry in pairs(active) do
          if type(entry) == "table" and type(entry.expires_at) == "number" and entry.expires_at <= timestamp then
            local account = accounts[entry.credential_id]
            if account ~= nil and type(entry.chat_id) == "string" and entry.chat_id ~= "" then
              local token = access_token(ctx, account, false)
              if token ~= nil then delete_chat(ctx, account, token, entry.chat_id) end
            end
            delete_chat_session(ctx, session_id)
          end
        end
      end,
    },
  },
})
