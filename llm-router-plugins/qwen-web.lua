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
-- second try with a renewed token or a fresh page before it is blamed, risk
-- parks grow with a streak, and a daily model limit skips the account for
-- that model only.
local plugin = require("plugin")
local ui = require("ui")
local errors = require("errors")
local json = require("json")
local crypto = require("crypto")
local time = require("time")
local jwt = require("jwt")
local t = ui.t

plugin.manifest {
  id = "theslopmachine/qwen-web",
  name = "Qwen Web",
  version = "2.0.0",
  api = "3.0",
  description = "Qwen web chat (chat.qwen.ai) with your account through a headless browser in Docker: streaming, thinking, tools, web search",
  license = "MIT",
  icon = "https://chat.qwen.ai/static/favicon.png",
  hosts = {
    "chat.qwen.ai", "auth.qwen.ai", "assets.alicdn.com", "g.alicdn.com", "at.alicdn.com", "img.alicdn.com",
    "o.alicdn.com", "d.alicdn.com", "alidt.alicdn.com", "sg-wum.alibaba.com", "fourier.alibaba.com",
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
local WEB_VERSION = "0.3.26"
local BX_VERSION = "2.5.37"
local USER_AGENT = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/156.0.0.0 Safari/537.36"
local SEARCH_SUFFIX = "-search"
local CHAT_SESSION_TTL_SECONDS = 900
local CHAT_SESSION_INDEX_KEY = "_active"
-- A token this close to its expiry is renewed before use.
local TOKEN_MARGIN_SECONDS = 60
-- The first call of an account opens its page: up to two minutes.
local EGRESS_TIMEOUT = "3m"
local STREAM_TIMEOUT = "15m"
-- Parking times per outcome. Risk control blocks a burst from one account;
-- quota resets on a daily window that the API does not state.
local RISK_PARK_SECONDS = 60
local MAX_RISK_PARK_SECONDS = 3600
local MEMORY_CHECK_SECONDS = 24 * 3600
-- A streak older than this is forgotten.
local RISK_STREAK_SECONDS = 2 * 3600
local DEFAULT_PARK_SECONDS = 60
local QUOTA_PARK_SECONDS = 3600
local MAX_PARK_SECONDS = 90 * 24 * 3600
local MAX_STEERING_RETRIES = 1
local MAX_STEERING_EXCERPT_BYTES = 4000
local MAX_EXIT_ATTEMPTS = 3
-- Empty Lua tables encode as JSON objects; JSON Schema array keywords must stay arrays.
local SCHEMA_ARRAY_KEYS = {
  required = true, enum = true, anyOf = true, oneOf = true,
  allOf = true, prefixItems = true, examples = true, type = true,
}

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
--   risk, challenge, rate, quota: transient, the account parks.
--   model_limit: the daily limit of one model, the account skips that model.
--   invalid_credentials, auth: Qwen rejects the account.
--   blocked: sign-in blocked by risk control, the account parks.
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
-- Tools
-- ---------------------------------------------------------------------------

local function is_empty_table(value)
  return type(value) == "table" and next(value) == nil
end

local function normalize_schema(schema)
  if type(schema) ~= "table" then return schema end
  local result = {}
  for key, value in pairs(schema) do
    if SCHEMA_ARRAY_KEYS[key] and is_empty_table(value) then
      result[key] = json.array({})
    elseif type(value) == "table" then
      result[key] = normalize_schema(value)
    else
      result[key] = value
    end
  end
  return result
end

local function object_schema(parameters)
  local schema = normalize_schema(parameters or {})
  if schema.type == nil then schema.type = "object" end
  if schema.type == "object" and schema.properties == nil then schema.properties = json.object() end
  return schema
end

local function normalize_tools(raw_tools)
  local tools, tool_map = {}, {}
  for index, tool in ipairs(raw_tools or {}) do
    local specification = tool["function"] or {}
    if type(specification.name) ~= "string" or specification.name == "" then
      error(errors.invalid_request("tool at index " .. tostring(index - 1) .. " is missing a name", { param = "tools" }))
    end
    local entry = {
      name = specification.name,
      description = type(specification.description) == "string" and specification.description or nil,
      parameters = object_schema(specification.parameters),
    }
    tools[#tools + 1] = entry
    tool_map[entry.name] = entry
  end
  return tools, tool_map
end

local function normalize_tool_choice(raw_choice, tools, tool_map)
  if raw_choice == nil or raw_choice == "auto" then return { mode = "auto" } end
  if raw_choice == "none" then return { mode = "none" } end
  if raw_choice == "required" then
    if #tools == 0 then error(errors.invalid_request("tool_choice 'required' requires at least one tool", { param = "tool_choice" })) end
    return { mode = "required" }
  end
  if type(raw_choice) == "table" and raw_choice.type == "function" then
    local name = type(raw_choice["function"]) == "table" and raw_choice["function"].name or nil
    if type(name) ~= "string" or name == "" then
      error(errors.invalid_request("tool_choice type 'function' requires a tool name", { param = "tool_choice" }))
    end
    if tool_map[name] == nil then
      error(errors.invalid_request("tool_choice references unknown tool: " .. name, { param = "tool_choice" }))
    end
    return { mode = "function", forced_name = name }
  end
  error(errors.invalid_request("unsupported tool_choice value", { param = "tool_choice" }))
end

local function prepare_tool_context(request)
  local tools, tool_map = normalize_tools(request.tools)
  local choice = normalize_tool_choice(request.tool_choice, tools, tool_map)
  if #tools == 0 then return nil end
  return {
    tools = tools,
    tool_map = tool_map,
    mode = choice.mode,
    forced_name = choice.forced_name,
    allow_parallel = request.parallel_tool_calls ~= false,
  }
end

local function tool_instructions_block(tool_context)
  local lines = {
    "Tool Calling Instructions:",
    "You have access to the following tools (JSON Schema definitions):",
    json.encode(json.array(tool_context.tools)),
    "",
    "Structured Output Contract:",
    "Respond ONLY with a single valid JSON object (no markdown fences, no commentary outside the JSON object) matching one of these forms:",
    '- To call one or more tools: {"tool_calls":[{"name":"<tool_name>","arguments":{<JSON object matching parameters>}}]}',
    '  (Include "content":"<brief message>" before "tool_calls" only when user-facing text accompanies the call; otherwise omit "content" or set it to null.)',
  }
  if tool_context.mode == "auto" then
    lines[#lines + 1] = '- To reply directly without calling any tool: {"content":"<your full response>"}'
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = "Rules:"
  lines[#lines + 1] = "1. Output raw valid JSON only. Escape all newlines, quotes, and backslashes inside strings."
  lines[#lines + 1] = '2. Each "name" must match a declared tool name exactly.'
  lines[#lines + 1] = '3. Each "arguments" value must be a JSON object satisfying the tool parameters schema (use {} if none).'
  if tool_context.mode == "function" then
    lines[#lines + 1] = '4. You MUST call the tool "' .. tool_context.forced_name .. '" (and only that tool). "tool_calls" must be non-empty.'
  elseif tool_context.mode == "required" then
    lines[#lines + 1] = '4. You MUST call at least one tool. "tool_calls" must be non-empty.'
  else
    lines[#lines + 1] = '4. Decide whether to call tool(s) or answer directly with "content".'
  end
  if not tool_context.allow_parallel then
    lines[#lines + 1] = '5. Parallel tool calls are disabled: include AT MOST ONE entry in "tool_calls".'
  else
    lines[#lines + 1] = '5. You may include multiple calls in "tool_calls" when helpful.'
  end
  return table.concat(lines, "\n")
end

local function build_steering_request(base_request, raw_answer, failure_reason, tool_context, content_already_streamed, disable_thinking)
  local relevant_tools = tool_context.tools
  if tool_context.mode == "function" and tool_context.tool_map[tool_context.forced_name] ~= nil then
    relevant_tools = { tool_context.tool_map[tool_context.forced_name] }
  end
  local instructions = {
    "Your previous response did not satisfy the required structured tool-call format (" .. failure_reason .. ").",
  }
  if content_already_streamed then
    instructions[#instructions + 1] = "Your text reply was already sent to the user; output ONLY the tool calls now."
  end
  if tool_context.mode == "function" then
    instructions[#instructions + 1] = 'You MUST call the tool "' .. tool_context.forced_name .. '".'
  elseif tool_context.mode == "required" then
    instructions[#instructions + 1] = "You MUST call at least one declared tool."
  end
  if not tool_context.allow_parallel then
    instructions[#instructions + 1] = "Include at most one tool call."
  end
  instructions[#instructions + 1] = "Tool definition(s):"
  instructions[#instructions + 1] = json.encode(json.array(relevant_tools))
  instructions[#instructions + 1] = "Reply ONLY with a ```tools fenced block containing a valid JSON object matching:"
  instructions[#instructions + 1] = '```tools\n{"tool_calls":[{"name":"<tool_name>","arguments":{...}}]}\n```'

  local messages = {}
  for _, message in ipairs(base_request.messages or {}) do
    messages[#messages + 1] = message
  end
  messages[#messages + 1] = { role = "assistant", content = excerpt(raw_answer, MAX_STEERING_EXCERPT_BYTES) }
  messages[#messages + 1] = { role = "user", content = table.concat(instructions, "\n") }

  local copy = {}
  for key, value in pairs(base_request) do copy[key] = value end
  copy.messages = messages
  if disable_thinking then copy.reasoning_effort = "none" end
  return copy
end

local function codepoint_to_utf8(codepoint)
  if codepoint <= 0x7F then
    return string.char(codepoint)
  elseif codepoint <= 0x7FF then
    return string.char(0xC0 + math.floor(codepoint / 0x40), 0x80 + (codepoint % 0x40))
  elseif codepoint <= 0xFFFF then
    return string.char(
      0xE0 + math.floor(codepoint / 0x1000),
      0x80 + (math.floor(codepoint / 0x40) % 0x40),
      0x80 + (codepoint % 0x40)
    )
  elseif codepoint <= 0x10FFFF then
    return string.char(
      0xF0 + math.floor(codepoint / 0x40000),
      0x80 + (math.floor(codepoint / 0x1000) % 0x40),
      0x80 + (math.floor(codepoint / 0x40) % 0x40),
      0x80 + (codepoint % 0x40)
    )
  end
  return ""
end

local function is_envelope_table(decoded, tool_map)
  if type(decoded) ~= "table" then return false end
  if decoded.tool_calls ~= nil or decoded.tool_call ~= nil or decoded.content ~= nil then return true end
  if type(decoded.name) == "string" and tool_map[decoded.name] ~= nil then return true end
  return false
end

local function strip_outer_fence(text)
  local inner = string.match(text, "^```[A-Za-z0-9_%-]*[ \t]*\r?\n(.*)\r?\n[ \t]*```$")
  if inner ~= nil then return inner end
  return string.match(text, "^```[A-Za-z0-9_%-]*[ \t]*\r?\n(.*)```$")
end

local function find_fenced_tool_blocks(text, tool_map)
  local search_start = 1
  while search_start <= #text do
    local fence_start, body_start, tag = string.find(text, "```([A-Za-z0-9_%-]*)[ \t]*\r?\n", search_start)
    if fence_start == nil then break end
    local at_line_start = fence_start == 1 or string.sub(text, fence_start - 1, fence_start - 1) == "\n"
    local normalized_tag = string.lower(tag or "")
    if at_line_start and (normalized_tag == "" or normalized_tag == "json" or normalized_tag == "tools") then
      -- Try matching closing fences from the end backwards so triple backticks
      -- inside JSON string arguments do not prematurely cut the block.
      local close_candidates = {}
      local scan = body_start + 1
      while scan <= #text do
        local close_start, close_end = string.find(text, "\r?\n[ \t]*```", scan)
        if close_start == nil then break end
        close_candidates[#close_candidates + 1] = close_start
        scan = close_end + 1
      end
      for index = #close_candidates, 1, -1 do
        local candidate = string.sub(text, body_start + 1, close_candidates[index] - 1)
        local decoded = decode_json(trim(candidate))
        if type(decoded) == "table" and (
          type(decoded.tool_calls) == "table"
          or type(decoded.tool_call) == "table"
          or (type(decoded.name) == "string" and tool_map[decoded.name] ~= nil)
        ) then
          return decoded
        end
      end
    end
    search_start = body_start + 1
  end
  return nil
end

local function extract_envelope(raw_text, tool_map)
  local trimmed = trim(raw_text)
  if trimmed == "" then return nil end
  local decoded = decode_json(trimmed)
  if is_envelope_table(decoded, tool_map) then return decoded end
  local unfenced = strip_outer_fence(trimmed)
  if unfenced ~= nil then
    decoded = decode_json(trim(unfenced))
    if is_envelope_table(decoded, tool_map) then return decoded end
  end
  return find_fenced_tool_blocks(trimmed, tool_map)
end

local function looks_like_broken_tool_call(raw_text)
  local trimmed = trim(raw_text)
  local first = string.sub(trimmed, 1, 1)
  if first ~= "{" and first ~= "`" then return false end
  return contains(trimmed, '"tool_calls"') or contains(trimmed, '"tool_call"')
end

local function normalize_arguments_json(raw_arguments)
  if raw_arguments == nil then return "{}", nil end
  if type(raw_arguments) == "table" then
    if #raw_arguments > 0 then return nil, "arguments must be a JSON object" end
    return json.encode(json.object(raw_arguments)), nil
  end
  if type(raw_arguments) == "string" then
    local trimmed = trim(raw_arguments)
    if trimmed == "" then return "{}", nil end
    if string.sub(trimmed, 1, 1) ~= "{" then
      return nil, "arguments must be a valid JSON object"
    end
    local decoded = decode_json(trimmed)
    if type(decoded) == "table" and #decoded == 0 then
      return json.encode(json.object(decoded)), nil
    end
    return nil, "arguments must be a valid JSON object"
  end
  return nil, "arguments must be a JSON object"
end

local function parse_tool_response(raw_text, tool_context)
  local envelope = extract_envelope(raw_text, tool_context.tool_map)
  if envelope == nil then
    if tool_context.mode == "required" or tool_context.mode == "function" then
      return nil, "response is not valid tool-call JSON"
    end
    if looks_like_broken_tool_call(raw_text) then
      return nil, "malformed tool_calls JSON"
    end
    return { content = raw_text, tool_calls = {} }, nil
  end

  local content = ""
  if envelope.content ~= nil then
    if type(envelope.content) == "string" then
      content = envelope.content
    elseif type(envelope.content) == "table" then
      content = json.encode(envelope.content)
    else
      content = tostring(envelope.content)
    end
  end

  local raw_calls = {}
  if envelope.tool_calls ~= nil then
    if type(envelope.tool_calls) ~= "table" then
      return nil, "tool_calls must be an array"
    end
    if type(envelope.tool_calls.name) == "string" then
      raw_calls = { envelope.tool_calls }
    else
      raw_calls = envelope.tool_calls
    end
  elseif type(envelope.tool_call) == "table" then
    raw_calls = { envelope.tool_call }
  elseif type(envelope.name) == "string" and tool_context.tool_map[envelope.name] ~= nil then
    raw_calls = { envelope }
  end

  local calls = {}
  for _, entry in ipairs(raw_calls) do
    if type(entry) ~= "table" then
      return nil, "each tool call must be an object"
    end
    local function_part = type(entry["function"]) == "table" and entry["function"] or entry
    local name = type(function_part.name) == "string" and function_part.name or entry.name
    if type(name) ~= "string" or name == "" then
      return nil, "tool call is missing a function name"
    end
    if tool_context.mode == "function" and name ~= tool_context.forced_name then
      return nil, "expected tool " .. tool_context.forced_name .. ", got " .. name
    end
    local raw_arguments = function_part.arguments
    if raw_arguments == nil then raw_arguments = entry.arguments end
    local arguments_json, arguments_error = normalize_arguments_json(raw_arguments)
    if arguments_error ~= nil then
      return nil, "invalid arguments for tool " .. name .. ": " .. arguments_error
    end
    calls[#calls + 1] = { id = "call_" .. crypto.random(12, "hex"), name = name, arguments = arguments_json }
  end

  if not tool_context.allow_parallel and #calls > 1 then
    calls = { calls[1] }
  end

  if (tool_context.mode == "required" or tool_context.mode == "function") and #calls == 0 then
    if tool_context.mode == "function" then
      return nil, "required tool " .. tool_context.forced_name .. " was not called"
    end
    return nil, "at least one tool call is required"
  end

  return { content = content, tool_calls = calls }, nil
end

local SIMPLE_ESCAPES = {
  ['"'] = '"', ["\\"] = "\\", ["/"] = "/",
  b = "\b", f = "\f", n = "\n", r = "\r", t = "\t",
}

-- Streams plain prose or the JSON "content" string field incrementally under
-- tool_choice=auto, while buffering "tool_calls" until complete JSON arrives.
local function new_answer_streamer(emit_content)
  local state = "detect"
  local raw_parts = {}
  local detect_buffer = ""
  local parse_buffer = ""
  local current_key = nil
  local content_streamed = false
  local content_closed = false
  local after_content = ""

  local function emit_piece(text)
    if text ~= "" then
      content_streamed = true
      emit_content(text)
    end
  end

  local function flush_passthrough()
    emit_piece(detect_buffer)
    detect_buffer = ""
    state = "passthrough"
  end

  local function step_json()
    while true do
      if state == "seek_key" then
        local next_position = string.find(parse_buffer, "[^%s,]")
        if next_position == nil then
          parse_buffer = ""
          break
        end
        parse_buffer = string.sub(parse_buffer, next_position)
        if string.sub(parse_buffer, 1, 1) ~= '"' then
          state = "buffer"
          break
        end
        local position, escaped, key_end = 2, false, nil
        while position <= #parse_buffer do
          local character = string.sub(parse_buffer, position, position)
          if escaped then
            escaped = false
          elseif character == "\\" then
            escaped = true
          elseif character == '"' then
            key_end = position
            break
          end
          position = position + 1
        end
        if key_end == nil then break end
        current_key = string.sub(parse_buffer, 2, key_end - 1)
        parse_buffer = string.sub(parse_buffer, key_end + 1)
        state = "seek_colon"
      elseif state == "seek_colon" then
        local next_position = string.find(parse_buffer, "%S")
        if next_position == nil then
          parse_buffer = ""
          break
        end
        parse_buffer = string.sub(parse_buffer, next_position)
        if string.sub(parse_buffer, 1, 1) == ":" then
          parse_buffer = string.sub(parse_buffer, 2)
          state = "seek_value"
        else
          state = "buffer"
          break
        end
      elseif state == "seek_value" then
        local next_position = string.find(parse_buffer, "%S")
        if next_position == nil then
          parse_buffer = ""
          break
        end
        parse_buffer = string.sub(parse_buffer, next_position)
        if current_key == "content" then
          local first = string.sub(parse_buffer, 1, 1)
          if first == '"' then
            parse_buffer = string.sub(parse_buffer, 2)
            state = "in_content_string"
          elseif first == "n" then
            if #parse_buffer < 4 then
              if string.sub("null", 1, #parse_buffer) == parse_buffer then break end
              state = "buffer"
              break
            end
            if string.sub(parse_buffer, 1, 4) == "null" then
              parse_buffer = string.sub(parse_buffer, 5)
              state = "seek_key"
            else
              state = "buffer"
              break
            end
          else
            state = "buffer"
            break
          end
        else
          state = "buffer"
          break
        end
      elseif state == "in_content_string" then
        local pieces = {}
        local position = 1
        local length = #parse_buffer
        local waiting = false
        while position <= length do
          local special = string.find(parse_buffer, '[\\"]', position)
          if special == nil then
            pieces[#pieces + 1] = string.sub(parse_buffer, position)
            position = length + 1
            break
          end
          if special > position then
            pieces[#pieces + 1] = string.sub(parse_buffer, position, special - 1)
          end
          local character = string.sub(parse_buffer, special, special)
          if character == '"' then
            emit_piece(table.concat(pieces))
            content_closed = true
            after_content = string.sub(parse_buffer, special + 1)
            parse_buffer = ""
            state = "buffer"
            return
          end
          -- Backslash escape sequence; wait if incomplete across delta boundaries.
          if special == length then
            parse_buffer = string.sub(parse_buffer, special)
            waiting = true
            break
          end
          local escape = string.sub(parse_buffer, special + 1, special + 1)
          if escape == "u" then
            if special + 5 > length then
              parse_buffer = string.sub(parse_buffer, special)
              waiting = true
              break
            end
            local hex4 = string.sub(parse_buffer, special + 2, special + 5)
            local codepoint = tonumber(hex4, 16)
            if codepoint == nil then
              pieces[#pieces + 1] = "\\u"
              position = special + 2
            elseif codepoint >= 0xD800 and codepoint <= 0xDBFF then
              local rest = string.sub(parse_buffer, special + 6)
              if #rest < 6 and (rest == "" or rest == "\\" or string.sub(rest, 1, 2) == "\\u") then
                parse_buffer = string.sub(parse_buffer, special)
                waiting = true
                break
              end
              local low_hex = string.match(string.sub(rest, 1, 6), "^\\u(%x%x%x%x)$")
              local low_codepoint = low_hex and tonumber(low_hex, 16) or nil
              if low_codepoint ~= nil and low_codepoint >= 0xDC00 and low_codepoint <= 0xDFFF then
                local combined = 0x10000 + (codepoint - 0xD800) * 0x400 + (low_codepoint - 0xDC00)
                pieces[#pieces + 1] = codepoint_to_utf8(combined)
                position = special + 12
              else
                pieces[#pieces + 1] = codepoint_to_utf8(codepoint)
                position = special + 6
              end
            else
              pieces[#pieces + 1] = codepoint_to_utf8(codepoint)
              position = special + 6
            end
          else
            pieces[#pieces + 1] = SIMPLE_ESCAPES[escape] or escape
            position = special + 2
          end
        end
        emit_piece(table.concat(pieces))
        if not waiting then parse_buffer = "" end
        break
      else
        break
      end
    end
  end

  return {
    push = function(text)
      raw_parts[#raw_parts + 1] = text
      if state == "passthrough" then
        emit_piece(text)
        return
      end
      if state == "buffer" then
        if content_closed then after_content = after_content .. text end
        return
      end
      if state == "detect" then
        detect_buffer = detect_buffer .. text
        local start = string.find(detect_buffer, "%S")
        if start == nil then return end
        local first_character = string.sub(detect_buffer, start, start)
        if first_character == "{" then
          parse_buffer = string.sub(detect_buffer, start + 1)
          detect_buffer = ""
          state = "seek_key"
        elseif first_character == "`" then
          local tail = string.sub(detect_buffer, start)
          if #tail < 3 then
            if string.match(tail, "^`+$") then return end
            flush_passthrough()
            return
          end
          if string.sub(tail, 1, 3) ~= "```" then
            flush_passthrough()
            return
          end
          local newline_position = string.find(tail, "\n", 4, true)
          if newline_position == nil then
            if #tail > 32 then flush_passthrough() end
            return
          end
          local tag = string.lower(trim(string.sub(tail, 4, newline_position - 1)))
          if tag ~= "" and tag ~= "json" and tag ~= "tools" then
            flush_passthrough()
            return
          end
          local after_fence = string.find(tail, "%S", newline_position + 1)
          if after_fence == nil then return end
          if string.sub(tail, after_fence, after_fence) == "{" then
            parse_buffer = string.sub(tail, after_fence + 1)
            detect_buffer = ""
            state = "seek_key"
          else
            flush_passthrough()
            return
          end
        else
          flush_passthrough()
          return
        end
      else
        parse_buffer = parse_buffer .. text
      end
      step_json()
    end,
    finish = function()
      if state == "in_content_string" and parse_buffer ~= "" and not content_closed then
        emit_piece(parse_buffer)
        parse_buffer = ""
      end
    end,
    raw = function() return table.concat(raw_parts) end,
    mode = function() return state end,
    has_trailing_tool_calls = function()
      return contains(after_content, '"tool_calls"') or contains(after_content, '"tool_call"')
    end,
  }
end

-- ---------------------------------------------------------------------------
-- Chat
-- ---------------------------------------------------------------------------

local function text_of(content)
  if type(content) == "string" then return content end
  if type(content) ~= "table" then return "" end
  local pieces = {}
  for _, part in ipairs(content) do
    if part.type == "text" and type(part.text) == "string" then pieces[#pieces + 1] = part.text end
  end
  return table.concat(pieces, "\n")
end

local ROLE_LABELS = { system = "System", developer = "System", user = "User", assistant = "Assistant", tool = "Tool result" }

local function format_assistant_turn(message, structured_tools)
  local text = text_of(message.content)
  local tool_calls = message.tool_calls or {}
  if structured_tools and #tool_calls > 0 then
    local serialized = {}
    for _, tool_call in ipairs(tool_calls) do
      local called = tool_call["function"] or {}
      local arguments_value = decode_json(called.arguments)
      if arguments_value == nil then arguments_value = called.arguments or json.object() end
      serialized[#serialized + 1] = { id = tool_call.id, name = called.name, arguments = arguments_value }
    end
    return json.encode({ content = text ~= "" and text or json.null, tool_calls = serialized })
  end
  for _, tool_call in ipairs(tool_calls) do
    local called = tool_call["function"] or {}
    local identifier = type(tool_call.id) == "string" and tool_call.id ~= "" and (" [" .. tool_call.id .. "]") or ""
    text = text .. "\nTool call" .. identifier .. ": " .. tostring(called.name) .. "(" .. tostring(called.arguments) .. ")"
  end
  return trim(text)
end

local function tool_result_label(message)
  local details = {}
  if type(message.tool_call_id) == "string" and message.tool_call_id ~= "" then
    details[#details + 1] = "tool_call_id: " .. message.tool_call_id
  end
  if type(message.name) == "string" and message.name ~= "" then
    details[#details + 1] = "name: " .. message.name
  end
  if #details == 0 then return "Tool result" end
  return "Tool result (" .. table.concat(details, ", ") .. ")"
end

-- Qwen takes one user turn per request. A single user message goes as is
-- unless tools are attached; a conversation becomes a labelled transcript.
local function prompt_of(messages, tool_context)
  if tool_context == nil and #messages == 1 and messages[1].role == "user" then
    return text_of(messages[1].content)
  end
  local structured_tools = tool_context ~= nil and tool_context.mode ~= "none"
  local blocks = {}
  if structured_tools then
    blocks[#blocks + 1] = tool_instructions_block(tool_context)
  end
  for _, message in ipairs(messages) do
    if message.role == "assistant" then
      blocks[#blocks + 1] = "Assistant:\n" .. format_assistant_turn(message, structured_tools)
    elseif message.role == "tool" then
      local content = trim(text_of(message.content))
      if content == "" then content = "(empty)" end
      blocks[#blocks + 1] = tool_result_label(message) .. ":\n" .. content
    else
      blocks[#blocks + 1] = (ROLE_LABELS[message.role] or "User") .. ":\n" .. trim(text_of(message.content))
    end
  end
  if tool_context ~= nil and tool_context.mode == "none" then
    blocks[#blocks + 1] = "System:\nTools are disabled for this turn (tool_choice is none). Answer directly in plain text without calling tools or emitting tool-call JSON."
  elseif structured_tools then
    if tool_context.mode == "function" then
      blocks[#blocks + 1] = 'Respond now by calling "' .. tool_context.forced_name .. '" using only the required JSON object format.'
    else
      blocks[#blocks + 1] = "Respond now using only the required JSON object format."
    end
  end
  return table.concat(blocks, "\n\n")
end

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

local function completion_body(chat_id, parent_id, messages, model, search, request, tool_context)
  local timestamp = now()
  local top_parent = (type(parent_id) == "string" and parent_id ~= "") and parent_id or ""
  local json_parent = (type(parent_id) == "string" and parent_id ~= "") and parent_id or json.null
  return json.encode({
    stream = true, version = "2.1", incremental_output = true,
    chatId = chat_id, chat_id = chat_id, chat_mode = "normal", model = model,
    parentId = top_parent, parent_id = json_parent, timestamp = timestamp,
    messages = { {
      id = json.null, fid = crypto.uuid(), parentId = json_parent, parent_id = json_parent, childrenIds = { crypto.uuid() },
      role = "user", content = prompt_of(messages, tool_context), user_action = "chat", files = json.array({}),
      timestamp = timestamp, models = { model }, model = "", chat_type = "t2t", sub_chat_type = "t2t",
      feature_config = feature_config(request.reasoning_effort, search),
      extra = { meta = { subChatType = "t2t" } },
    } },
  })
end

local function create_chat(ctx, account, token, model)
  local response, issue = page_request(ctx, account, token, "POST", "/api/v2/chats/new", json.encode({
    title = "New Chat", models = { model }, chat_mode = "normal", chat_type = "t2t",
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
  if issue ~= nil or response.status ~= 202 then
    ctx.log:warn("chat not deleted", {
      status = response and response.status or nil,
      detail = issue and issue.message or excerpt(response.body, 200),
    })
  end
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
      sink("reasoning", (i > 1 and "\n" or "") .. title .. "\n")
    end
    local thought = thoughts[i]
    local sent = state.thoughts[i] or 0
    if type(thought) == "string" and #thought > sent then
      state.thoughts[i] = #thought
      sink("reasoning", string.sub(thought, sent + 1) .. (sent == 0 and "\n" or ""))
    end
  end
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
  if type(frame.usage) == "table" then state.usage = frame.usage end
  local phase = delta.phase
  if phase == "answer" then
    if type(delta.extra) == "table" and delta.extra.update_member == true then
      -- The answer text names the limit, for example "You've reached
      -- today's Qwen4-Max limit": it is per model, not per account.
      local text = type(delta.content) == "string" and delta.content or ""
      state.issue = problem("model_limit", text ~= "" and text or "Qwen reached the limit of this model")
      return true
    end
    if type(delta.content) == "string" and delta.content ~= "" then sink("content", delta.content) end
    if delta.status == "finished" then
      state.finished = true
      return true
    end
  elseif phase == "thinking_summary" then
    emit_summary(state, delta.extra, sink)
  elseif phase == "think" then
    if type(delta.content) == "string" and delta.content ~= "" then sink("reasoning", delta.content) end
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
  local state = { titles = {}, thoughts = {}, plain = {} }
  local head_issue = nil
  local response, transport_issue = container_post(ctx,
    egress_payload(account, token, "POST", "/api/v2/chat/completions?chat_id=" .. chat_id,
      completion_body(chat_id, parent_id, messages, model, search, request, tool_context)),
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

local PARK_SECONDS = {
  risk = RISK_PARK_SECONDS, challenge = RISK_PARK_SECONDS, blocked = RISK_PARK_SECONDS,
  rate = DEFAULT_PARK_SECONDS, quota = QUOTA_PARK_SECONDS,
}
local RISK_KINDS = { risk = true, challenge = true, blocked = true }

-- Risk control escalates while an account keeps calling: each block in a
-- row doubles the park, up to an hour. An answered request resets it.
local function park_seconds(ctx, credential, kind)
  if not RISK_KINDS[kind] then return PARK_SECONDS[kind] end
  local streak = ctx.storage("risk_streak"):increment(credential.id, 1, RISK_STREAK_SECONDS)
  return math.min(RISK_PARK_SECONDS * 2 ^ (streak - 1), MAX_RISK_PARK_SECONDS)
end

-- Tries usable accounts in turn until one answers. output = {sink,
-- delivered, reset}: after the first delivered byte a failure is final. A
-- model test is a probe: like ctx:attempt in probe mode it never parks,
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
        if not probe then
          ctx.storage("risk_streak"):delete(credential.id)
          credential:stick()
        end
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
      elseif PARK_SECONDS[issue.kind] ~= nil then
        local seconds = math.min(math.max(park_seconds(ctx, credential, issue.kind), 1), MAX_PARK_SECONDS)
        credential:park(seconds, { reason = issue.kind })
        ctx.log:info("credential parked", { credential_id = credential.id, wait = seconds, reason = issue.kind, detail = issue.message })
      elseif issue.kind == "invalid_credentials" or issue.kind == "auth" then
        credential:reject("invalid_credentials")
      else
        error(call_error(issue))
      end
    end
  end
  -- usable() skips parked accounts, so an empty list means either none is
  -- signed in or every one waits out a park.
  if tried == 0 and limited > 0 then
    error(errors.rate_limit("every Qwen account reached today's limit for " .. model .. ": pick another model"))
  end
  if tried == 0 then
    error(errors.rate_limit("no Qwen account is available: sign one in or wait until a parked one returns"))
  end
  local reason = last_issue.kind == "risk" and "Qwen risk control blocked the request" or last_issue.message
  error(errors.rate_limit("no Qwen account accepted the request: " .. reason))
end

local function write_usage(reply, raw)
  if type(raw) ~= "table" then return end
  reply:usage {
    input_tokens = raw.input_tokens or raw.prompt_tokens or 0,
    output_tokens = raw.output_tokens or raw.completion_tokens or 0,
    cached_tokens = (raw.prompt_tokens_details or {}).cached_tokens or 0,
    reasoning_tokens = (raw.output_tokens_details or {}).reasoning_tokens or 0,
  }
end

-- Upstream usage summed over steering rounds.
local function add_usage(total, raw)
  if type(raw) ~= "table" then return total end
  if total == nil then return raw end
  return {
    input_tokens = (total.input_tokens or total.prompt_tokens or 0) + (raw.input_tokens or raw.prompt_tokens or 0),
    output_tokens = (total.output_tokens or total.completion_tokens or 0) + (raw.output_tokens or raw.completion_tokens or 0),
  }
end

-- The output of one serve. A stream writes to the reply as text arrives; a
-- unary answer buffers, so a failed account leaves nothing behind.
local function output_of(reply, stream, on_content)
  local buffered = { content = {}, reasoning = {} }
  local output = {}
  function output.sink(kind, text)
    if kind == "reasoning" then
      if stream then reply:reasoning(text) else buffered.reasoning[#buffered.reasoning + 1] = text end
    else
      on_content(text)
    end
  end
  function output.delivered()
    return stream and reply.started
  end
  function output.reset() end
  function output.flush_reasoning()
    if #buffered.reasoning > 0 then reply:reasoning(table.concat(buffered.reasoning)) end
    buffered.reasoning = {}
  end
  return output
end

local function chat(ctx, request, reply)
  local stream = request.stream == true
  local tool_context = prepare_tool_context(request)
  if tool_context == nil or tool_context.mode == "none" then
    local content = {}
    local output = output_of(reply, stream, function(text)
      if stream then reply:text(text) else content[#content + 1] = text end
    end)
    output.reset = function()
      if not stream then content = {} end
    end
    local usage = serve(ctx, request, output, tool_context)
    output.flush_reasoning()
    if not stream then reply:text(table.concat(content)) end
    write_usage(reply, usage)
    reply:finish("stop")
    return
  end

  local current_request = request
  local total_usage = nil
  local content_streamed = false
  local last_reason = "response is not valid tool-call JSON"
  for attempt_number = 0, MAX_STEERING_RETRIES do
    -- Plain prose streams as it arrives on the first round under auto;
    -- every other round buffers until the tool calls parse.
    local use_streamer = stream and attempt_number == 0 and tool_context.mode == "auto"
    local streamer, buffered = nil, {}
    local function reset_round()
      buffered = {}
      if use_streamer then
        streamer = new_answer_streamer(function(piece)
          content_streamed = true
          reply:text(piece)
        end)
      end
    end
    reset_round()
    local output = output_of(reply, stream, function(text)
      if use_streamer then streamer.push(text) else buffered[#buffered + 1] = text end
    end)
    output.reset = function()
      if not reply.started then reset_round() end
    end
    total_usage = add_usage(total_usage, serve(ctx, current_request, output, tool_context))
    output.flush_reasoning()

    if use_streamer then
      streamer.finish()
      if streamer.mode() == "passthrough" then
        write_usage(reply, total_usage)
        reply:finish("stop")
        return
      end
    end

    local raw_answer = use_streamer and streamer.raw() or table.concat(buffered)
    local parsed, parse_error = parse_tool_response(raw_answer, tool_context)
    if parsed ~= nil then
      if not content_streamed and parsed.content ~= "" then reply:text(parsed.content) end
      for _, call in ipairs(parsed.tool_calls) do
        reply:tool_call { id = call.id, name = call.name, arguments = call.arguments }
      end
      write_usage(reply, total_usage)
      reply:finish(#parsed.tool_calls > 0 and "tool_calls" or "stop")
      return
    end

    if use_streamer and content_streamed and not streamer.has_trailing_tool_calls() then
      write_usage(reply, total_usage)
      reply:finish("stop")
      return
    end

    last_reason = parse_error
    if attempt_number < MAX_STEERING_RETRIES then
      ctx.log:info("steering malformed tool response", { attempt = attempt_number + 1, reason = parse_error })
      current_request = build_steering_request(request, raw_answer, parse_error, tool_context, content_streamed, reply.started)
    end
  end
  ctx.log:warn("tool call parsing fails", { reason = last_reason })
  error(errors.upstream("Qwen Web did not return valid tool calls: " .. last_reason))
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
  local card = {
    name = entry.id,
    display_name = entry.name or entry.id,
    description = meta.short_description,
    context_window = meta.max_context_length,
    input_modalities = { "text" },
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
  local _, failure = errors.try(serve, ctx, {
    model = model.name,
    messages = { { role = "user", content = "hi" } },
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
