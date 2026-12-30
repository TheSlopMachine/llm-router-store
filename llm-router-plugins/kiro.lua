-- AWS Kiro models through device login (OAuth2 device code with token
-- refresh). Generation answers with an AWS event stream.
local plugin = require("plugin")
local ui = require("ui")
local errors = require("errors")
local attempt = require("attempt")
local json = require("json")
local crypto = require("crypto")
local time = require("time")
local t = ui.t

local ICON = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAADAAAAAwCAYAAABXAvmHAAAAAXNSR0IArs4c6QAAAERlWElmTU0AKgAAAAgAAYdpAAQAAAABAAAAGgAAAAAAA6ABAAMAAAABAAEAAKACAAQAAAABAAAAMKADAAQAAAABAAAAMAAAAADbN2wMAAAEJElEQVRoBdVaPUwUQRR+e5JQaPAoUAtNDrHSRH4qrmJNNIKNZ2ElyUGl3eViYQmJlQ13l1iZGCDRykKwMCRanI3YQTShAnOJNEJzMVrQsL5v17nbvdvFebN3x/ES2NmZN2++b+bN2/k5iyKkMOnYZNFdLrYdohQ5lIxQbU+2RVWLqMLGy4xjOf/e2gxriHWCwsBTnLPIoO1gyfG+WRatcCfm82tWxY8k4X9ZmHSyjkUb3QYeGB2HMsBWYox+zLURAHguWPIXdmv6FNFMbs1aBj6XANwG7Dru56Y9hPnh0CjcyXMhiwonBjxIewFlEUmrcMcZcQ6590+gsPvcSPDkmDmB2F3I7PaZHk5NtJrAxetEV8aJ8Ow941k/+E30a49o+zPR7jdO/4zfKo/ABAik4pvyLFy9RZR+QNR3PsQi5w0MEQ2lvbKtD0Trr+MRcRh7Tysmb+9p/uo9JAIBXYEuRujdU6L9Hd1aDXo8mQMfsoZirVeAv/9MBl4ZxkhNP+e6N1WO/BmbQHracw150/Ua9iNzG7EIwA1GM3UgpimM4u28We1YBDBhWyWY4CauZEwAEzA02sRgNHZPXtmYgAqH8iajawxc9iJTtEZziTGBSzwCOpLP58nixXypVKqpVyoV6u/vp8HBQapWq7V8JEBCIsYEdBsqFosunvn5+RoukAFwEFldXa3lI6FrV1UyIqDbiL93o9Ig4ZdzPJklYkRArW/+11AymST8QdSzMT08POyWq3/SwGBEQNLI3NycCz6XyymMlM1mKZVKkW3blMkEPyT4JkjE4q0kr4lkMs7xH1/gdklhSt9y20dAH0pdUzIKRgTOhi2X6+3HTh380TdhRACf/W4RMQF3lyWcaBKy+98l2kRiAtdirN11oGHrKRERAYRPya5LAkTpSndnIgKtXD4rwI3P7S+NOUe/iwi0u/cBtW0jIInNR/dZdOn2OpEkhMKS9gjA8O7XYOPSxoK1m992+MxIKjgX0pY3T7xzHSzmcDCFVSmOU1ohsLf1UW5JRADmd3iYlYzh/qZFsv7KzJC2C4WZ77sQlivPM+19tBSLQCsmNuYRXNNUYhHQOaA9aqIr8Dp2oggm+I4muKuO0gzJL7+IDnsAh8Pbl9nm6AVTAI2el8b9AAzc1CxMObhaGgkUCF6wvMAGB3tZuNQeL8awINt4WyendHCSAeA/+HjdXy5oLqDKhx2bIFBkAvX9XkCly1/4tCbBl2UrXQ4zEh6PwFKCb/rKfNNRjtTq0gIGv4LbexWFZuNM5k5zZPBVdnv3PNslgPtWdiU3o9NgTNo79P3kQI0AMYkldqWuHgn0PJ8BzT5mrIo4Yw6K+2MPvvjGbxOCJcf79m+ezsJb/EiaCKhC9wKc75BZYYLzUkwoqco68XT9nH9uwz3+CZESwSas3b8/ExZRJVh0vQAAAABJRU5ErkJggg=="

plugin.manifest {
  id = "theslopmachine/kiro-ai",
  name = "Kiro AI",
  version = "7.0.0",
  api = "3.0",
  description = "AWS Kiro models via device login.",
  hosts = {
    "codewhisperer.us-east-1.amazonaws.com",
    "oidc.us-east-1.amazonaws.com",
    "q.us-east-1.amazonaws.com",
    "q.eu-central-1.amazonaws.com",
  },
  icon = ICON,
}

plugin.locales {
  en = {
    ["kiro.access_token"] = "Access token",
    ["kiro.refresh_token"] = "Refresh token",
    ["kiro.method"] = "Method",
    ["kiro.builder_id"] = "AWS Builder ID",
    ["kiro.idc"] = "IAM Identity Center",
    ["kiro.start_url"] = "Start URL",
    ["kiro.device_login"] = "Device login",
    ["kiro.method_subtitle"] = "Use the same Kiro account as in the IDE.",
    ["kiro.start_device"] = "Start device login",
    ["kiro.complete_subtitle"] = "Open the verification page, then enter the code below.",
    ["kiro.device_code"] = "Device code",
    ["kiro.open_verify"] = "Open verification page",
    ["kiro.waiting"] = "Waiting for sign-in. Checks every {seconds} s.",
    ["kiro.expired"] = "The device login expired. Start again.",
    ["kiro.start_over"] = "Start over",
    ["kiro.meter.credits"] = "Credits",
    ["kiro.manual"] = "Tokens",
    ["kiro.manual_subtitle"] = "Paste tokens from a previous login, or use device login instead.",
  },
  ru = {
    ["kiro.access_token"] = "Токен доступа",
    ["kiro.refresh_token"] = "Токен обновления",
    ["kiro.method"] = "Метод",
    ["kiro.builder_id"] = "AWS Builder ID",
    ["kiro.idc"] = "IAM Identity Center",
    ["kiro.start_url"] = "Стартовый URL",
    ["kiro.device_login"] = "Вход устройства",
    ["kiro.method_subtitle"] = "Используйте ту же учетную запись Kiro, что и в IDE.",
    ["kiro.start_device"] = "Начать вход устройства",
    ["kiro.complete_subtitle"] = "Откройте страницу подтверждения и введите код ниже.",
    ["kiro.device_code"] = "Код устройства",
    ["kiro.open_verify"] = "Открыть страницу подтверждения",
    ["kiro.waiting"] = "Ожидание входа. Проверка каждые {seconds} с.",
    ["kiro.expired"] = "Вход устройства истек. Начните заново.",
    ["kiro.start_over"] = "Начать заново",
    ["kiro.meter.credits"] = "Кредиты",
    ["kiro.manual"] = "Токены",
    ["kiro.manual_subtitle"] = "Вставьте токены из прошлого входа или используйте вход устройства.",
  },
}

-- The client identity every Kiro call sends. AWS answers "This version of Kiro
-- is no longer supported" (FEATURE_NOT_SUPPORTED) when the identifier carries
-- no KiroIDE version or a retired one (0.x, kiro-ide/1.0.0 included). Bump
-- KIRO_IDE_VERSION to the newest IDE release (kiro.dev/changelog/ide) when that
-- error comes back. 1.4.154: Nov 10, 2026.
local KIRO_IDE_VERSION = "1.4.154"
local KIRO_SDK_VERSION = "3.738.0"
local USER_AGENT = "aws-sdk-js/" .. KIRO_SDK_VERSION .. " KiroIDE-" .. KIRO_IDE_VERSION

-- The OIDC host of sign-in and refresh. Only this region is in `hosts`.
local OIDC_REGION = "us-east-1"
local BUILDER_START_URL = "https://view.awsapps.com/start"
local ISSUER_URL = "https://identitycenter.amazonaws.com/ssoins-722374e8c3c8e6c6"
local CONVERSATION_NAMESPACE = "34f7193f-561d-4050-bc84-9547d953d6bf"
-- Kiro's 429 (AWS ThrottlingException) carries no Retry-After in practice:
-- the AWS SDK backs off client-side. The short cooldown only keeps the next
-- attempt off the same account for a moment.
local RATE_LIMIT_SECONDS = 5

local function oidc_url(path)
  return "https://oidc." .. OIDC_REGION .. ".amazonaws.com/" .. path
end

local function trim(value)
  return (tostring(value or ""):match("^%s*(.-)%s*$"))
end

-- ---------------------------------------------------------------------------
-- Runtime region and profile
-- ---------------------------------------------------------------------------

-- Q Developer profiles live in us-east-1 and eu-central-1 only. A stored IdC
-- region is a token region, not a runtime region. The profileArn region
-- wins when present; hosts come from a fixed list, never raw input.
local PROFILE_REGIONS = { ["us-east-1"] = true, ["eu-central-1"] = true }

local function region_from_arn(arn)
  if type(arn) ~= "string" then
    return nil
  end
  local region = arn:lower():match("^arn:aws:codewhisperer:([a-z0-9-]+):")
  if region and PROFILE_REGIONS[region] then
    return region
  end
  return nil
end

local function runtime_region(credential)
  local data = credential.data
  local arn_region = region_from_arn(data.profile_arn) or region_from_arn(data.profileArn)
  if arn_region then
    return arn_region
  end
  local stored = tostring(data.region or ""):lower()
  if PROFILE_REGIONS[stored] then
    return stored
  end
  return "us-east-1"
end

local function runtime_host(region)
  if region == "us-east-1" then
    return "https://codewhisperer.us-east-1.amazonaws.com"
  end
  return "https://q." .. region .. ".amazonaws.com"
end

-- GenerateAssistantResponse demands a profileArn from every account. Builder
-- ID accounts have no Q Developer profile of their own: kiro-cli sends AWS's
-- shared Builder ID profile for them, and so does this plugin. Accounts with
-- a stored profile (IdC, desktop imports) send theirs.
local BUILDER_ID_PROFILE_ARN = "arn:aws:codewhisperer:us-east-1:638616132270:profile/AAAACCCCXXXX"

local function profile_arn_for(credential)
  local data = credential.data
  local arn = data.profile_arn
  if type(arn) ~= "string" or arn == "" then
    arn = data.profileArn
  end
  if type(arn) == "string" and arn ~= "" then
    return arn
  end
  if (data.start_url or "") == "" or data.start_url == BUILDER_START_URL then
    return BUILDER_ID_PROFILE_ARN
  end
  return nil
end

-- ---------------------------------------------------------------------------
-- Model catalogue
-- ---------------------------------------------------------------------------

-- Only these models accept Kiro thinking controls. Adaptive envelope
-- (output_config + thinking type) for Claude; native reasoning.effort for
-- GPT-5.6. Anything else with a -thinking suffix fails closed: Kiro 400s
-- unknown thinking requests.
local ADAPTIVE_THINKING_MODELS = { ["claude-opus-5"] = true, ["claude-sonnet-5"] = true }
local NATIVE_REASONING_MODELS = { ["gpt-5.6-sol"] = true, ["gpt-5.6-terra"] = true, ["gpt-5.6-luna"] = true }
local EFFORT_BUDGETS = { low = 8000, medium = 16000, high = 32000, xhigh = 64000, max = 120000 }
local EFFORTS = { "max", "xhigh", "high", "medium", "low" }

local function thinks(model)
  return ADAPTIVE_THINKING_MODELS[model] or NATIVE_REASONING_MODELS[model]
end

local function cards_of(body)
  local items = type(body) == "table" and (body.models or body.availableModels) or nil
  if type(items) ~= "table" then
    return nil
  end
  local cards, seen = {}, {}
  for _, item in ipairs(items) do
    local id = item.modelId
    if type(id) ~= "string" or id == "" then
      id = item.id
    end
    if type(id) == "string" and id ~= "" and not seen[id] then
      seen[id] = true
      local name = item.modelName
      if type(name) ~= "string" or name == "" then
        name = item.name
      end
      if type(name) ~= "string" or name == "" then
        name = id
      end
      local card = { name = id, display_name = name, parameters = { "tools" }, input_modalities = { "text" }, output_modalities = { "text" } }
      local limits = item.tokenLimits
      if type(limits) == "table" then
        local input = tonumber(limits.maxInputTokens)
        if input and input > 0 then
          card.context_window = math.floor(input)
        end
        local output = tonumber(limits.maxOutputTokens)
        if output and output > 0 then
          card.max_output_tokens = math.floor(output)
        end
      end
      for _, kind in ipairs(type(item.supportedInputTypes) == "table" and item.supportedInputTypes or {}) do
        if tostring(kind):upper() == "IMAGE" then
          card.input_modalities = { "text", "image" }
        end
      end
      cards[#cards + 1] = card
      if thinks(id) then
        cards[#cards + 1] = {
          name = id .. "-thinking",
          display_name = name .. " (Thinking)",
          context_window = card.context_window,
          max_output_tokens = card.max_output_tokens,
          parameters = { "tools" },
          input_modalities = card.input_modalities,
          output_modalities = card.output_modalities,
          reasoning = { efforts = EFFORTS, default_effort = "high", enabled_by_default = true, mandatory = true },
        }
      end
    end
  end
  if #cards == 0 then
    return nil
  end
  return cards
end

-- Catalog targets of one account: the runtime region, then us-east-1. Since
-- Nov 2026 the catalog answers "Invalid profileArn." without one: the stored
-- profile, or the shared Builder ID profile, is the last target.
local function catalog_targets(credential)
  local region = runtime_region(credential)
  local targets = { { url = "https://q." .. region .. ".amazonaws.com/ListAvailableModels" } }
  if region ~= "us-east-1" then
    targets[#targets + 1] = { url = "https://q.us-east-1.amazonaws.com/ListAvailableModels" }
  end
  local arn = profile_arn_for(credential)
  if arn then
    targets[#targets + 1] = { url = targets[1].url, arn = arn }
  end
  return targets
end

local function catalog_get(ctx, credential, target)
  local query = { origin = "AI_EDITOR", profileArn = target.arn }
  return ctx.http:get(target.url, {
    bearer = credential.data.access_token,
    headers = { accept = "application/json", ["user-agent"] = USER_AGENT },
    query = query,
    timeout = "20s",
  })
end

-- AWS answers an expired or revoked bearer token with 403 as often as 401.
local function token_rejected(response)
  if response.status == 401 then
    return true
  end
  local lower = string.lower(response.body or "")
  return response.status == 403
    and (lower:find("invalid token", 1, true) ~= nil or lower:find("bearer token", 1, true) ~= nil
      or lower:find("expired", 1, true) ~= nil)
end

-- ---------------------------------------------------------------------------
-- Plan usage
-- ---------------------------------------------------------------------------

local function usage_get(http, credential)
  return http:get("https://q." .. runtime_region(credential) .. ".amazonaws.com/getUsageLimits", {
    bearer = credential.data.access_token,
    headers = { accept = "application/json", ["user-agent"] = USER_AGENT },
    query = { origin = "AI_EDITOR", resourceType = "AGENTIC_REQUEST", profileArn = profile_arn_for(credential) },
    timeout = "20s",
  })
end

-- API titles arrive as uppercase with a redundant provider prefix ("KIRO FREE", "KIRO PRO+").
local function format_plan_title(title)
  if type(title) ~= "string" then
    return nil
  end
  local trimmed = title:match("^%s*(.-)%s*$")
  if trimmed == "" then
    return nil
  end
  local stripped = trimmed:gsub("^[Kk][Ii][Rr][Oo]%s+", "")
  if stripped == stripped:upper() then
    stripped = stripped:lower():gsub("(%a)([%w]*)", function(first, rest)
      return first:upper() .. rest
    end)
  end
  return stripped
end

-- Records the credits of the plan (checked live 2026-12-22) and shows the
-- plan name. Active trials and bonuses add to the allowance. `refused` is
-- true when Kiro just turned a request down for its credits. Returns whether
-- there was a reading.
local function observe_usage(http, credential, refused)
  local response = errors.try(usage_get, http, credential)
  local body = response and response.ok and errors.try(function()
    return response:json()
  end)
  if type(body) ~= "table" then
    return false
  end
  local plan = format_plan_title(type(body.subscriptionInfo) == "table" and body.subscriptionInfo.subscriptionTitle or nil)
  if plan ~= nil then
    credential:status { text = plan, tint = "neutral" }
  end
  for _, entry in ipairs(type(body.usageBreakdownList) == "table" and body.usageBreakdownList or {}) do
    if entry.resourceType == "CREDIT" then
      local used, limit = tonumber(entry.currentUsageWithPrecision), tonumber(entry.usageLimitWithPrecision)
      if used == nil or limit == nil then
        return false
      end
      local extras = type(entry.bonuses) == "table" and entry.bonuses or {}
      if type(entry.freeTrialInfo) == "table" then
        extras[#extras + 1] = entry.freeTrialInfo
      end
      for _, extra in ipairs(extras) do
        if (extra.status or extra.freeTrialStatus) == "ACTIVE" then
          used = used + (tonumber(extra.currentUsageWithPrecision or extra.currentUsage) or 0)
          limit = limit + (tonumber(extra.usageLimitWithPrecision or extra.usageLimit) or 0)
        end
      end
      credential:observe("credits", { used = used, limit = limit, resets_at = tonumber(entry.nextDateReset), exhausted = refused })
      return true
    end
  end
  return false
end

-- The catalog of one account: cards, or nil plus the last status seen and
-- its detail. An expired token is refreshed once.
local function account_catalog(ctx, credential)
  local last_status, detail = nil, nil
  local refreshed = false
  for _, target in ipairs(catalog_targets(credential)) do
    local response, failure = errors.try(catalog_get, ctx, credential, target)
    if failure == nil and token_rejected(response) and not refreshed then
      refreshed = true
      local _, refresh_failure = errors.try(function()
        credential:refresh()
      end)
      if refresh_failure then
        ctx.log:warn("token refresh fails", { credential_id = credential.id, detail = refresh_failure.message })
      else
        response, failure = errors.try(catalog_get, ctx, credential, target)
      end
    end
    if failure then
      last_status = failure.message
    elseif response.ok then
      local cards = cards_of(errors.try(function()
        return response:json()
      end))
      if cards then
        return cards
      end
      last_status = "unreadable catalog"
    else
      last_status, detail = response.status, (response.body or ""):sub(1, 300)
    end
  end
  return nil, last_status, detail
end

local function list_models(ctx)
  local usable = ctx.credentials:usable()
  for _, credential in ipairs(usable) do
    if (credential.data.access_token or "") ~= "" then
      local cards, status, detail = account_catalog(ctx, credential)
      if cards then
        return cards
      end
      ctx.log:warn("model listing fails", { credential_id = credential.id, status = status, detail = detail })
    end
  end
  if #usable == 0 then
    return {}
  end
  error(errors.upstream("Kiro model discovery failed on every account and region"))
end

-- ---------------------------------------------------------------------------
-- Request transform
-- ---------------------------------------------------------------------------

-- The upstream model and whether thinking runs. A -thinking suffix enables
-- thinking; an explicit effort on an allowlisted model does the same.
local function resolve_model(request)
  local effort = type(request.reasoning_effort) == "string" and request.reasoning_effort:lower() or ""
  if effort == "minimal" then
    effort = "low"
  end
  if not EFFORT_BUDGETS[effort] then
    effort = ""
  end
  local model, thinking = request.model, false
  if model:sub(-9) == "-thinking" then
    thinking = true
    model = model:sub(1, -10)
  elseif effort ~= "" and thinks(model) then
    thinking = true
  end
  if thinking and not thinks(model) then
    error(errors.invalid_request("model " .. request.model .. " does not support thinking on Kiro", { param = "model" }))
  end
  if thinking and effort == "" then
    effort = "high"
  end
  return model, thinking, effort
end

-- Plain-text view of a chat message.
local function message_text(message)
  local content = message.content
  if type(content) == "string" then
    return content
  end
  local parts = {}
  for _, part in ipairs(type(content) == "table" and content or {}) do
    if type(part.text) == "string" and part.text ~= "" then
      parts[#parts + 1] = part.text
    end
  end
  return table.concat(parts, "\n")
end

local IMAGE_FORMATS =
  { ["image/png"] = "png", ["image/jpeg"] = "jpeg", ["image/jpg"] = "jpeg", ["image/gif"] = "gif", ["image/webp"] = "webp" }

-- Image parts of a user or tool message as Kiro images. Kiro takes inline
-- base64 only, so remote URLs are refused instead of being dropped silently.
local function message_images(message)
  local images = {}
  for _, part in ipairs(type(message.content) == "table" and message.content or {}) do
    if part.type == "image_url" then
      local url = part.image_url and part.image_url.url or ""
      local mime, data = url:match("^data:([^;,]+);base64,(.+)$")
      if not mime then
        error(errors.invalid_request("Kiro accepts images only as base64 data URLs"))
      end
      local format = IMAGE_FORMATS[mime:lower()]
      if not format then
        error(errors.invalid_request("unsupported image type: " .. mime))
      end
      images[#images + 1] = { format = format, source = { bytes = data } }
    end
  end
  return images
end

-- Bedrock rejects a tool schema whose required field is not an array of
-- property names, and an empty Lua table encodes as a JSON object: an empty
-- required list is omitted.
local function tool_specifications(tools)
  local specifications = {}
  for position, tool in ipairs(tools or {}) do
    local fn = tool["function"] or {}
    local name = fn.name or ""
    if name ~= "" then
      local schema = fn.parameters or { type = "object", properties = json.object() }
      local required = schema.required
      if required ~= nil then
        local valid = type(required) == "table"
        for key, value in pairs(valid and required or {}) do
          if type(key) ~= "number" or type(value) ~= "string" then
            valid = false
          end
        end
        if not valid then
          error(
            errors.invalid_request(
              "tool '" .. name .. "' at index " .. tostring(position - 1) .. " has invalid required field: array expected",
              { param = "tools" }
            )
          )
        end
        if next(required) == nil then
          local copy = {}
          for key, value in pairs(schema) do
            if key ~= "required" then
              copy[key] = value
            end
          end
          schema = copy
        end
      end
      specifications[#specifications + 1] = {
        toolSpecification = {
          name = name,
          description = (fn.description or "") ~= "" and fn.description or ("Tool: " .. name),
          inputSchema = { json = schema },
          strict = true,
        },
      }
    end
  end
  return specifications
end

-- Returns history, current message.
local function convert_messages(messages, tools, model)
  local history = {}
  local current_role = nil
  local user_parts, user_images, assistant_parts, tool_results = {}, {}, {}, {}
  local specifications = #tools > 0 and tool_specifications(tools) or nil

  local function flush_user()
    local content = trim(table.concat(user_parts, "\n\n"))
    if content == "" and #tool_results == 0 and #user_images == 0 then
      user_parts = {}
      return
    end
    local message = { content = content, modelId = model }
    if message.content == "" then
      message.content = (#user_images > 0) and "See the image(s) attached from the tool result." or "continue"
    end
    if #user_images > 0 then
      message.images = user_images
    end
    if #tool_results > 0 then
      message.userInputMessageContext = { toolResults = tool_results }
    end
    history[#history + 1] = { userInputMessage = message }
    user_parts, user_images, tool_results = {}, {}, {}
  end

  local function flush_assistant()
    local content = trim(table.concat(assistant_parts, "\n\n"))
    history[#history + 1] = { assistantResponseMessage = { content = content ~= "" and content or "..." } }
    assistant_parts = {}
  end

  for _, message in ipairs(messages) do
    local role = message.role == "assistant" and "assistant" or "user"
    if current_role and current_role ~= role then
      if current_role == "user" then
        flush_user()
      else
        flush_assistant()
      end
    end
    current_role = role
    if role == "assistant" then
      local text = trim(message_text(message))
      if text ~= "" then
        assistant_parts[#assistant_parts + 1] = text
      end
      local uses = {}
      for _, tool_call in ipairs(message.tool_calls or {}) do
        local fn = tool_call["function"] or {}
        if (fn.name or "") ~= "" then
          local decoded, input = pcall(json.decode, fn.arguments or "{}")
          if not decoded or type(input) ~= "table" then
            input = json.object()
          end
          uses[#uses + 1] = { toolUseId = tool_call.id or "", name = fn.name, input = input }
        end
      end
      if #uses > 0 then
        flush_assistant()
        history[#history].assistantResponseMessage.toolUses = uses
        current_role = nil
      end
    elseif message.role == "tool" then
      local images = message_images(message)
      for _, image in ipairs(images) do
        user_images[#user_images + 1] = image
      end
      local text = message_text(message)
      if #images > 0 then
        local note = "Image returned by tool call (attached to this message)."
        text = text ~= "" and (text .. "\n" .. note) or note
      end
      tool_results[#tool_results + 1] =
        { toolUseId = message.tool_call_id or "", status = "success", content = { { text = text } } }
    else
      local text = trim(message_text(message))
      if text ~= "" then
        user_parts[#user_parts + 1] = text
      end
      for _, image in ipairs(message_images(message)) do
        user_images[#user_images + 1] = image
      end
    end
  end
  if current_role == "user" then
    flush_user()
  elseif current_role == "assistant" then
    flush_assistant()
  end

  local current = nil
  if #history > 0 and history[#history].userInputMessage then
    current = table.remove(history).userInputMessage
  end
  if current == nil or current.content == "" then
    current = { content = "continue", modelId = model }
  end
  -- Tool specifications ride on the current message only.
  if specifications then
    current.userInputMessageContext = current.userInputMessageContext or {}
    current.userInputMessageContext.tools = specifications
  end
  return history, current
end

local function build_payload(ctx, request, model, thinking, effort)
  local history, current = convert_messages(request.messages, request.tools or {}, model)
  current.content = "[Context: Current time is "
    .. time.format(time.now(), "2006-01-02T15:04:05Z")
    .. "]\n\n"
    .. current.content
  if thinking then
    current.content = "<thinking_mode>enabled</thinking_mode><max_thinking_length>"
      .. tostring(EFFORT_BUDGETS[effort])
      .. "</max_thinking_length>\n\n"
      .. current.content
  end
  current.origin = "AI_EDITOR"
  local conversation_id = ctx.session and ctx.session.id or nil
  if (conversation_id or "") == "" then
    local seed = current.content
    local first = history[1] and history[1].userInputMessage
    if first and type(first.content) == "string" and first.content ~= "" then
      seed = first.content
    end
    conversation_id = crypto.uuid5(CONVERSATION_NAMESPACE, seed:sub(1, 4000))
  end
  local state = {
    chatTriggerType = "MANUAL",
    conversationId = conversation_id,
    currentMessage = { userInputMessage = current },
  }
  if #history > 0 then
    state.history = history
  end
  local payload = { conversationState = state }
  local inference = {}
  local max_tokens = request.max_completion_tokens or request.max_tokens
  if type(max_tokens) == "number" and max_tokens > 0 then
    inference.maxTokens = max_tokens
  end
  if not thinking then
    if type(request.temperature) == "number" and request.temperature > 0 then
      inference.temperature = request.temperature
    end
    if type(request.top_p) == "number" and request.top_p > 0 then
      inference.topP = request.top_p
    end
  end
  if next(inference) ~= nil then
    payload.inferenceConfig = inference
  end
  if thinking then
    if NATIVE_REASONING_MODELS[model] then
      payload.additionalModelRequestFields = { reasoning = { effort = effort } }
    else
      payload.additionalModelRequestFields = {
        output_config = { effort = effort },
        thinking = { type = "adaptive", display = "summarized" },
      }
    end
  end
  return payload
end

local function generate_headers(credential)
  return {
    authorization = "Bearer " .. tostring(credential.data.access_token or ""),
    accept = "application/vnd.amazon.eventstream",
    ["x-amz-target"] = "AmazonCodeWhispererStreamingService.GenerateAssistantResponse",
    ["user-agent"] = USER_AGENT,
    ["x-amz-user-agent"] = USER_AGENT,
    ["amz-sdk-request"] = "attempt=1; max=3",
    ["amz-sdk-invocation-id"] = crypto.uuid(),
    ["x-amzn-bedrock-cache-control"] = "enable",
    ["anthropic-beta"] = "prompt-caching-2024-07-31",
  }
end

-- ---------------------------------------------------------------------------
-- Upstream failures
-- ---------------------------------------------------------------------------

-- Short readable reason from an upstream error body ({message, reason} JSON
-- or raw text), so a rejected request says why instead of only its status.
local function upstream_detail(body)
  body = tostring(body or "")
  local text = ""
  local decoded, parsed = pcall(json.decode, body)
  if decoded and type(parsed) == "table" then
    text = type(parsed.message) == "string" and parsed.message or ""
    if type(parsed.reason) == "string" and parsed.reason ~= "" then
      text = (text ~= "" and (text .. " ") or "") .. "[" .. parsed.reason .. "]"
    end
  end
  if text == "" then
    text = body
  end
  text = text:gsub("%s+", " ")
  if #text > 300 then
    text = text:sub(1, 300) .. "..."
  end
  return text
end

-- The credits meter keeps the account out until the plan refills.
local function quota_verdict(try)
  if not observe_usage(try.http, try.credential, true) then
    try:observe("credits", { exhausted = true })
  end
  return try:next_credential {
    reason = "credits spent",
    error = errors.quota("Kiro credits are spent"),
  }
end

local function rate_verdict(try, response)
  local wait = response and tonumber(response:header("retry-after")) or nil
  wait = (wait and wait > 0) and math.floor(wait) or RATE_LIMIT_SECONDS
  return try:cool(wait, {
    reason = "rate limited",
    error = errors.rate_limit("Kiro rate limited", { retry_after = wait }),
  })
end

-- Monthly-limit 429s read "Maximum ... reached for this month" and never
-- say "quota"; the short-window throttle says "Too many requests".
local function is_quota_text(text)
  local lower = tostring(text or ""):lower()
  return lower:find("quota", 1, true) ~= nil
    or lower:find("this month", 1, true) ~= nil
    or lower:find("monthly", 1, true) ~= nil
end

-- Kiro answers an oversized conversation with a 400 naming
-- CONTENT_LENGTH_EXCEEDS_THRESHOLD ("input is too long"). The context
-- length code lets clients compact and retry.
local function rejected(response, try)
  local body = response.body or ""
  local upper = body:upper()
  local message = "Kiro rejected the request with status " .. tostring(response.status) .. ": " .. upstream_detail(body)
  if upper:find("CONTENT_LENGTH_EXCEEDS_THRESHOLD", 1, true) or upper:find("TOO LONG", 1, true) then
    return try:fail(errors.context_length(message))
  end
  return try:fail(errors.invalid_request(message, { status = response.status }))
end

local POLICY = attempt.policy {
  [400] = rejected,
  [404] = rejected,
  [402] = function(_, try)
    return quota_verdict(try)
  end,
  -- An egress block answers 403 too: only a token signal refreshes.
  [403] = function(response, try)
    if token_rejected(response) then
      return try:refresh()
    end
    return try:next_proxy()
  end,
  [429] = function(response, try)
    if is_quota_text(response.body) then
      return quota_verdict(try)
    end
    return rate_verdict(try, response)
  end,
}

-- The verdict of an AWS exception frame inside a 200 stream, so an in-stream
-- failure gets the same verdict as a status one.
local function exception_verdict(try, kind, message)
  local lower = tostring(kind):lower()
  if lower:find("throttl", 1, true) or lower:find("quota", 1, true) then
    if is_quota_text(message) then
      return quota_verdict(try)
    end
    return rate_verdict(try, nil)
  end
  if lower:find("validation", 1, true) then
    return try:fail(errors.invalid_request("Kiro rejected the request: " .. message))
  end
  if lower:find("expiredtoken", 1, true) or lower:find("unauthorized", 1, true) then
    return try:refresh()
  end
  if lower:find("accessdenied", 1, true) then
    return try:next_proxy { reason = "access denied", error = errors.permission("Kiro denied access: " .. message) }
  end
  return try:upstream_fault(errors.upstream("Kiro stream failed: " .. kind .. ": " .. message))
end

-- ---------------------------------------------------------------------------
-- Response decoding
-- ---------------------------------------------------------------------------

local THINK_OPEN, THINK_CLOSE = "<thinking>", "</thinking>"

-- Routes content into text or reasoning by <thinking> state. A tag split
-- across frames is held in pending and completed on the next slice.
local function thinking_splitter(reply)
  local splitter = { thinking = false, pending = "" }
  local function emit(text)
    if text == "" then
      return
    end
    if splitter.thinking then
      reply:reasoning(text)
    else
      reply:text(text)
    end
  end
  function splitter.add(raw)
    local text = splitter.pending .. raw
    splitter.pending = ""
    while #text > 0 do
      local tag = splitter.thinking and THINK_CLOSE or THINK_OPEN
      local start, stop = text:find(tag, 1, true)
      if not start then
        local hold = #text + 1
        for index = math.max(1, #text - #tag + 2), #text do
          if tag:sub(1, #text - index + 1) == text:sub(index) then
            hold = index
            break
          end
        end
        emit(text:sub(1, hold - 1))
        splitter.pending = text:sub(hold)
        return
      end
      emit(text:sub(1, start - 1))
      splitter.thinking = not splitter.thinking
      text = text:sub(stop + 1)
    end
  end
  function splitter.flush()
    emit(splitter.pending)
    splitter.pending = ""
  end
  return splitter
end

-- Reasoning trace of a reasoningContentEvent payload: object form ({text}
-- or {Text}), plain string form, or flat {text}.
local function reasoning_text(payload)
  local trace = payload.reasoningText
  if type(trace) == "table" then
    return trace.text or trace.Text or ""
  end
  if type(trace) == "string" then
    return trace
  end
  return type(payload.text) == "string" and payload.text or ""
end

-- One retry covers a transient empty reply. A prompt that keeps getting
-- nothing must not drain every account.
local MAX_EMPTY_ANSWERS = 2

-- Reads one event stream into reply. Returns a verdict when the stream
-- carries a failure before any output.
local function read_stream(response, try, reply, thinking, empty)
  local splitter = thinking and thinking_splitter(reply) or nil
  local builders, order, open_tool = {}, {}, nil
  local has_output, calls, stop_reason = false, 0, ""

  local function flush_tool(id)
    local builder = builders[id]
    if builder == nil or builder.name == "" then
      return
    end
    local arguments = trim(builder.arguments)
    reply:tool_call { id = id, name = builder.name, arguments = arguments ~= "" and arguments or "{}" }
    calls = calls + 1
    has_output = true
    builders[id] = nil
    if open_tool == id then
      open_tool = nil
    end
  end

  for event in response:events("aws-eventstream") do
    local headers = event.headers
    local payload = errors.try(function()
      return event:json()
    end) or {}
    local message_type = headers[":message-type"]
    if message_type ~= nil and message_type ~= "event" then
      -- A 200 stream can still end in an AWS exception frame (throttling, a
      -- mid-stream fault). It replaces the answer.
      local kind = headers[":exception-type"] or headers[":error-code"] or message_type
      local message = tostring(headers[":error-message"] or payload.message or payload.Message or event.payload or "")
      if reply.started then
        error(errors.upstream("Kiro stream failed after output: " .. kind .. ": " .. message))
      end
      return exception_verdict(try, kind, message)
    end
    local event_type = headers[":event-type"]
    if event_type == "assistantResponseEvent" or event_type == "codeEvent" then
      local content = payload.content
      if type(content) == "string" and content ~= "" then
        if content:match("%S") then
          has_output = true
        end
        if splitter then
          splitter.add(content)
        else
          reply:text(content)
        end
      end
    elseif event_type == "reasoningContentEvent" then
      local text = reasoning_text(payload)
      if text ~= "" then
        reply:reasoning(text)
      end
    elseif event_type == "metricsEvent" then
      local metrics = payload.metricsEvent or payload
      local input, output = tonumber(metrics.inputTokens) or 0, tonumber(metrics.outputTokens) or 0
      if input > 0 or output > 0 then
        reply:usage { input_tokens = input, output_tokens = output }
      end
    elseif event_type == "meteringEvent" then
      local credits = tonumber(payload.usage)
      if payload.unit == "credit" and credits and credits > 0 then
        reply:consume("credits", credits)
      end
    elseif event_type == "metadataEvent" then
      if type(payload.stopReason) == "string" then
        stop_reason = payload.stopReason
      end
    elseif event_type == "toolUseEvent" then
      local id = payload.toolUseId or ""
      if id == "" then
        id = open_tool or ("call_" .. crypto.random(12, "hex"))
      end
      local builder = builders[id]
      if builder == nil then
        builder = { name = "", arguments = "" }
        builders[id] = builder
        order[#order + 1] = id
      end
      open_tool = id
      if type(payload.name) == "string" and payload.name ~= "" then
        builder.name = payload.name
      end
      local streamed = type(payload.input) == "string"
      if streamed then
        builder.arguments = builder.arguments .. payload.input
      elseif payload.input ~= nil then
        builder.arguments = json.encode(payload.input)
      end
      if payload.stop == true or (not streamed and payload.input ~= nil and builder.name ~= "") then
        flush_tool(id)
      end
    end
  end

  if splitter then
    splitter.flush()
  end
  -- Tool calls whose stop flag never came.
  for _, id in ipairs(order) do
    flush_tool(id)
  end
  local reason = stop_reason:upper()
  local finish = "stop"
  if calls > 0 then
    finish = "tool_calls"
  elseif reason:find("MAX_TOKENS", 1, true) or reason:find("LENGTH", 1, true) then
    finish = "length"
  elseif reason:find("CONTENT_FILTER", 1, true) or reason:find("GUARDRAIL", 1, true) then
    finish = "content_filter"
  end
  -- A plain stop with no text and no tool call is a failed attempt. A
  -- length or content filter finish is an answer even without text.
  if not has_output and finish == "stop" and not reply.started then
    empty.count = empty.count + 1
    local failure = errors.upstream("Kiro returned an empty response")
    if empty.count >= MAX_EMPTY_ANSWERS then
      return try:fail(failure)
    end
    return try:next_proxy { reason = "empty response", error = failure }
  end
  reply:finish(finish)
end

-- ---------------------------------------------------------------------------
-- Sign-in
-- ---------------------------------------------------------------------------

local function oidc_post(ctx, path, body)
  local response = ctx.http:post(oidc_url(path), { json = body, headers = { accept = "application/json" }, timeout = "30s" })
  local parsed = errors.try(function()
    return response:json()
  end)
  return response, type(parsed) == "table" and parsed or {}
end

local function refresh(ctx, credential)
  local data = credential.data
  if (data.refresh_token or "") == "" or (data.client_id or "") == "" then
    error(errors.authentication("this credential has no refresh token; sign in again"))
  end
  local response, body = oidc_post(ctx, "token", {
    clientId = data.client_id,
    clientSecret = data.client_secret or "",
    refreshToken = data.refresh_token,
    grantType = "refresh_token",
  })
  if response.status == 400 or response.status == 401 then
    -- The OAuth error code only: the body can echo client or token material.
    error(errors.authentication("Kiro refused the refresh token (" .. tostring(body.error or response.status) .. "); sign in again"))
  end
  if not response.ok or (body.accessToken or "") == "" then
    error(errors.upstream("Kiro token refresh answered status " .. tostring(response.status)))
  end
  local patch = { access_token = body.accessToken }
  if (body.refreshToken or "") ~= "" then
    patch.refresh_token = body.refreshToken
  end
  return patch, time.now() + (tonumber(body.expiresIn) or 3600)
end

local device_login = ui.view("device_login", {
  init = function()
    return { step = "method", method = "builder-id", start_url = BUILDER_START_URL }
  end,

  render = function(view)
    local state = view.state
    if state.step == "method" then
      return ui.vstack {
        gap = "group",
        ui.when(state.notice ~= nil, ui.banner { state.notice or "", tint = "info" }),
        ui.text { t"kiro.method_subtitle", tint = "neutral" },
        ui.select {
          bind = "method",
          label = t"kiro.method",
          options = { { "builder-id", t"kiro.builder_id" }, { "idc", t"kiro.idc" } },
        },
        ui.when(state.method == "idc", ui.input { bind = "start_url", label = t"kiro.start_url", kind = "url" }),
        ui.button { t"kiro.start_device", style = "primary", on_click = "start", busy = true },
      }
    end
    return ui.vstack {
      gap = "group",
      ui.text { t"kiro.complete_subtitle", tint = "neutral" },
      ui.hstack { gap = "section", align = "center",
        ui.qr { value = state.verification_url, size = 112 },
        ui.vstack { gap = "group",
          ui.code { state.user_code, label = t"kiro.device_code", copy = true },
          ui.link { t"kiro.open_verify", url = state.verification_url, style = "button" },
        },
      },
      ui.progress { t("kiro.waiting", { seconds = state.interval }) },
      ui.interval { key = "poll", every = state.interval, on_tick = "poll" },
      ui.timeout { key = "expiry", at = state.expires_at, on_fire = "expired" },
      ui.button { t"kiro.start_over", on_click = "restart" },
    }
  end,

  actions = {
    start = function(view, ctx)
      local state = view.state
      local start_url = BUILDER_START_URL
      if state.method == "idc" then
        start_url = trim(state.start_url)
        if start_url == "" then
          error(errors.invalid_request("enter the start URL of your IAM Identity Center", { param = "start_url" }))
        end
      end
      local registration, client = oidc_post(ctx, "client/register", {
        clientName = "kiro-oauth-client",
        clientType = "public",
        scopes = { "codewhisperer:completions", "codewhisperer:analysis", "codewhisperer:conversations" },
        grantTypes = { "urn:ietf:params:oauth:grant-type:device_code", "refresh_token" },
        issuerUrl = ISSUER_URL,
      })
      if not registration.ok or not client.clientId or not client.clientSecret then
        error(errors.upstream("Kiro client registration failed with status " .. tostring(registration.status)))
      end
      local authorization, device = oidc_post(ctx, "device_authorization", {
        clientId = client.clientId,
        clientSecret = client.clientSecret,
        startUrl = start_url,
      })
      if not authorization.ok or not device.deviceCode or not device.userCode then
        error(errors.upstream("Kiro device authorization failed with status " .. tostring(authorization.status)))
      end
      state.step = "device"
      state.start_url = start_url
      state.client_id = client.clientId
      state.client_secret = client.clientSecret
      state.device_code = device.deviceCode
      state.user_code = device.userCode
      state.verification_url = device.verificationUriComplete or device.verificationUri or ""
      state.interval = math.max(1, tonumber(device.interval) or 5)
      state.expires_at = math.floor(time.now()) + (tonumber(device.expiresIn) or 600)
      state.notice = nil
    end,

    poll = function(view, ctx)
      local state = view.state
      local response, token = oidc_post(ctx, "token", {
        clientId = state.client_id,
        clientSecret = state.client_secret,
        deviceCode = state.device_code,
        grantType = "urn:ietf:params:oauth:grant-type:device_code",
      })
      if not response.ok or (token.error or "") ~= "" then
        if token.error == "authorization_pending" then
          return
        end
        if token.error == "slow_down" then
          state.interval = state.interval + 5
          return
        end
        error(errors.authentication(token.error_description or "Kiro device login failed"))
      end
      local data = {
        access_token = token.accessToken,
        refresh_token = token.refreshToken,
        auth_method = state.method,
        region = OIDC_REGION,
        client_id = state.client_id,
        client_secret = state.client_secret,
      }
      if state.method == "idc" then
        data.start_url = state.start_url
      end
      view:save_credential(data, { expires_at = time.now() + (tonumber(token.expiresIn) or 3600) })
    end,

    expired = function(view)
      view:reset { notice = view:t("kiro.expired") }
    end,

    restart = function(view)
      view:reset()
    end,
  },
})

-- ---------------------------------------------------------------------------
-- Tests
-- ---------------------------------------------------------------------------

-- Account liveness: the catalog answers 200 for live tokens and 401 for dead
-- ones. Region and profile mismatches surface as 403s, which stay unknown.
local function test_credential(ctx, credential)
  if (credential.data.access_token or "") == "" then
    return "unhealthy", "access_token is required"
  end
  local targets = catalog_targets(credential)
  -- The primary region with the profile: the catalog refuses a request
  -- without one.
  local target = { url = targets[1].url, arn = profile_arn_for(credential) }
  local response, failure = errors.try(catalog_get, ctx, credential, target)
  if failure == nil and token_rejected(response) then
    local _, refresh_failure = errors.try(function()
      credential:refresh()
    end)
    if refresh_failure then
      local status = errors.is(refresh_failure, "authentication_error") and "unhealthy" or "unknown"
      return status, "Kiro token refresh fails: " .. refresh_failure.message
    end
    response, failure = errors.try(catalog_get, ctx, credential, target)
  end
  if failure then
    return "unknown", failure.message
  end
  if response.ok then
    observe_usage(ctx.http, credential)
    return "healthy"
  end
  if token_rejected(response) then
    return "unhealthy", "Kiro rejected the access token: " .. upstream_detail(response.body)
  end
  return "unknown", "Kiro answered " .. tostring(response.status) .. ": " .. upstream_detail(response.body)
end

-- Model liveness without generation spend: the model is in the catalog of
-- an account. Unhealthy needs every account to miss it.
local function test_model(ctx, model)
  if model.family ~= "chat" then
    return "unknown", "no probe for " .. tostring(model.family)
  end
  local tried, missing, limited, unknown = 0, 0, false, nil
  for _, credential in ipairs(ctx.credentials:usable()) do
    tried = tried + 1
    local cards, status = account_catalog(ctx, credential)
    if cards then
      for _, card in ipairs(cards) do
        if card.name == model.name then
          return "healthy", nil, "listed"
        end
      end
      missing = missing + 1
    elseif status == 402 or status == 429 then
      limited = true
    else
      unknown = unknown or ("catalog failed: " .. tostring(status))
    end
  end
  if tried > 0 and missing == tried then
    return "unhealthy", "model not found upstream"
  end
  if limited then
    return "limited", "quota exhausted"
  end
  return "unknown", unknown or "no usable credential"
end

-- ---------------------------------------------------------------------------
-- Handlers
-- ---------------------------------------------------------------------------

local function chat(ctx, request, reply)
  local model, thinking, effort = resolve_model(request)
  local payload = build_payload(ctx, request, model, thinking, effort)
  local empty = { count = 0 }
  ctx:attempt {
    policy = POLICY,
    send = function(try)
      local credential = try.credential
      payload.profileArn = profile_arn_for(credential)
      return try.http:post(runtime_host(runtime_region(credential)) .. "/generateAssistantResponse", {
        headers = generate_headers(credential),
        json = payload,
        stream = true,
        timeout = "5m",
      })
    end,
    read = function(response, try)
      return read_stream(response, try, reply, thinking, empty)
    end,
  }
end

-- ---------------------------------------------------------------------------
-- Provider
-- ---------------------------------------------------------------------------

plugin.migrations {
  {
    version = "7.0.0",
    description = "Move the token expiry out of the credential data",
    -- 2.x kept an ISO expiry in the data. The router now tracks expiry on
    -- the credential; a missing expiry refreshes on the first 401.
    credentials = function(_, data)
      data.expires_at = nil
      return data
    end,
  },
}

plugin.provider("kiro", {
  proxy = {},
  credentials = {
    { id = "device", label = t"kiro.device_login", view = device_login, reauth = true },
    ui.credential_form {
      id = "tokens",
      label = t"kiro.manual",
      ui.text { t"kiro.manual_subtitle", tint = "neutral" },
      ui.secret { bind = "access_token", label = t"kiro.access_token" },
      ui.secret { bind = "refresh_token", label = t"kiro.refresh_token" },
    },
    validate = function(_, data)
      local access, refresh_token = trim(data.access_token), trim(data.refresh_token)
      if access == "" and refresh_token == "" then
        error(errors.invalid_request("either access_token or refresh_token is required"))
      end
      if access ~= "" and #access < 20 then
        error(errors.invalid_request("access_token appears invalid (too short)", { param = "access_token" }))
      end
      if refresh_token ~= "" and #refresh_token < 20 then
        error(errors.invalid_request("refresh_token appears invalid (too short)", { param = "refresh_token" }))
      end
      return data
    end,
    refresh = refresh,
    billing = "subscription",
  },

  meters = {
    -- Plans with overage on pay 0.04 USD per extra credit.
    credits = {
      title = t"kiro.meter.credits", unit = "credits", scope = "credential", window = "month",
      overage = { amount = 0.04, currency = "USD" },
    },
  },

  models = list_models,
  chat = chat,
  test_credential = test_credential,
  test_model = test_model,

  jobs = {
    -- Requests count their own credits. This picks up use outside the
    -- router, such as the Kiro IDE.
    usage = {
      every = "6h",
      on_start = true,
      timeout = "5m",
      run = function(ctx)
        for _, credential in ipairs(ctx.credentials:all()) do
          if credential.state ~= "disabled" and not observe_usage(ctx.http, credential) then
            local _, failure = errors.try(function()
              credential:refresh()
            end)
            if failure == nil then
              observe_usage(ctx.http, credential)
            end
          end
        end
      end,
    },
  },
})
