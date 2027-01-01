local test = require("test")
local aws = require("aws")
local json = require("json")
local time = require("time")

local USAGE = "https://q.us-east-1.amazonaws.com/getUsageLimits"
local OIDC = "https://oidc.us-east-1.amazonaws.com/"
local CATALOG = "https://q.us-east-1.amazonaws.com/ListAvailableModels"
local GENERATE = "https://codewhisperer.us-east-1.amazonaws.com/generateAssistantResponse"

local ACCOUNT = {
  access_token = "aoa-old-access-token-0000000000",
  refresh_token = "aor-refresh-token-00000000000000",
  client_id = "client-1", client_secret = "secret-1", region = "us-east-1", auth_method = "builder-id",
}

local NEW_ACCESS = "aoa-new-access-token-00000000000"
local NEW_REFRESH = "aor-new-refresh-token-0000000000"

local function hello(model)
  return { model = model or "claude-sonnet-5", messages = { { role = "user", content = "hi" } } }
end

test.case("device login saves the tokens and their expiry", function(t)
  local view = t:open_view("kiro", "device_login")
  t.http:on("POST", OIDC .. "client/register"):reply(200, { json = { clientId = "c1", clientSecret = "s1" } })
  t.http:on("POST", OIDC .. "device_authorization"):reply(200, { json = {
    deviceCode = "dev-1", userCode = "ABCD-EFGH", verificationUriComplete = "https://view.awsapps.com/start/#/device?user_code=ABCD-EFGH",
    interval = 5, expiresIn = 600,
  } })

  view:click("start")

  t:contains(view:text(), "ABCD-EFGH")
  t:equal(t.http.calls[2].json.startUrl, "https://view.awsapps.com/start")

  t.http:on("POST", OIDC .. "token")
    :reply(400, { json = { error = "authorization_pending" } })
    :reply(200, { json = { accessToken = NEW_ACCESS, refreshToken = NEW_REFRESH, expiresIn = 3600 } })
  t:advance("5s")
  t:equal(view.saved_credential, nil)
  t:advance("5s")

  t:equal(view.error, nil)
  t:equal(view.saved_credential.access_token, NEW_ACCESS)
  t:equal(view.saved_credential.client_id, "c1")
  t:equal(view.saved_credential.auth_method, "builder-id")
  t.http:expect_done()
end)

test.case("identity center needs a start URL", function(t)
  local view = t:open_view("kiro", "device_login")
  view:set("method", "idc")
  view:set("start_url", "  ")
  view:click("start")
  t:equal(view.error, "enter the start URL of your IAM Identity Center")
  t:equal(#t.http.calls, 0)
end)

test.case("slow_down widens the poll interval", function(t)
  local view = t:open_view("kiro", "device_login")
  t.http:on("POST", OIDC .. "client/register"):reply(200, { json = { clientId = "c1", clientSecret = "s1" } })
  t.http:on("POST", OIDC .. "device_authorization"):reply(200, { json = { deviceCode = "d", userCode = "U", interval = 5, expiresIn = 600 } })
  view:click("start")
  t.http:on("POST", OIDC .. "token"):reply(400, { json = { error = "slow_down" } })
  t:advance("5s")
  t:contains(view:text(), "10")
  t:advance("9s")
  t.http:expect_done()
end)

test.case("an expired device code starts over", function(t)
  local view = t:open_view("kiro", "device_login")
  t.http:on("POST", OIDC .. "client/register"):reply(200, { json = { clientId = "c1", clientSecret = "s1" } })
  t.http:on("POST", OIDC .. "device_authorization"):reply(200, { json = { deviceCode = "d", userCode = "U", interval = 60, expiresIn = 30 } })
  view:click("start")
  t:advance("31s")
  t:contains(view:text(), "The device login expired. Start again.")
end)

test.case("a rejected token refreshes and the test passes", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("GET", CATALOG)
    :reply(403, { body = '{"message":"The bearer token included in the request is invalid."}' })
    :reply(200, { json = { models = {} } })
  t.http:on("POST", OIDC .. "token"):reply(200, { json = { accessToken = NEW_ACCESS, refreshToken = NEW_REFRESH, expiresIn = 3600 } })
  t.http:on("GET", USAGE):reply(500, { body = "no usage" })

  t:equal(t:test_credential("a").status, "healthy")

  local credential = t:credential("a")
  t:equal(credential.data.access_token, NEW_ACCESS)
  t:equal(credential.data.refresh_token, NEW_REFRESH)
  t:equal(t.http.calls[3].headers.authorization, "Bearer " .. NEW_ACCESS)
end)

test.case("a refused refresh token makes the account unhealthy", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("GET", CATALOG):reply(401, { body = "unauthorized" })
  t.http:on("POST", OIDC .. "token"):reply(400, { json = { error = "invalid_grant" } })

  local result = t:test_credential("a")

  t:equal(result.status, "unhealthy")
  t:contains(result.message, "invalid_grant")
end)

-- An answer of getUsageLimits, as seen live on 2026-12-22.
local function usage(used, limit, trial)
  return { json = {
    nextDateReset = time.now() + 864000,
    subscriptionInfo = { subscriptionTitle = "KIRO FREE", type = "Q_DEVELOPER_STANDALONE_FREE" },
    usageBreakdownList = { {
      resourceType = "CREDIT", currentUsage = math.floor(used), currentUsageWithPrecision = used,
      usageLimit = limit, usageLimitWithPrecision = limit, nextDateReset = time.now() + 864000,
      bonuses = {}, freeTrialInfo = trial,
    } },
  } }
end

test.case("a monthly limit spends the credits until the refill", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", GENERATE):reply(429, { body = '{"message":"Maximum usage reached for this month."}' })
  t.http:on("GET", USAGE):reply(200, usage(50, 50))

  t:raises("insufficient_quota", function() t:chat("kiro", hello()) end)

  t:equal(t:credential("a"):blocked(), nil)
  t:advance("9d")
  local credits = t:meter("credits", { credential = "a" })
  t:equal(credits.exhausted, true)
  t:equal(credits.limit, 50)
  t:raises("insufficient_quota", function() t:chat("kiro", hello()) end)
  t.http:expect_done()
end)

test.case("the credential test reads the credits and the plan", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("GET", CATALOG):reply(200, { json = { models = {} } })
  t.http:on("GET", USAGE):reply(200, usage(32.84, 50, {
    freeTrialStatus = "ACTIVE", currentUsageWithPrecision = 100, usageLimitWithPrecision = 500,
  }))

  t:equal(t:test_credential("a").status, "healthy")

  local credits = t:meter("credits", { credential = "a" })
  t:equal(credits.used, 132.84)
  t:equal(credits.limit, 550)
  t:equal(credits.exhausted, false)
  t:equal(t:credential("a").billing, "subscription")
  t:equal(t:credential("a").status.text.plain, "Free")
end)

test.case("an expired trial adds no credits", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("GET", USAGE):reply(200, usage(10, 50, {
    freeTrialStatus = "EXPIRED", currentUsageWithPrecision = 500, usageLimitWithPrecision = 500,
  }))

  t:run_job("kiro", "usage")

  t:equal(t:meter("credits", { credential = "a" }).remaining, 40)
end)

test.case("an answer reports the credits it used", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  local function frame(kind, payload)
    return aws.event_stream.encode {
      headers = { [":message-type"] = "event", [":event-type"] = kind }, payload = json.encode(payload),
    }
  end
  t.http:on("POST", GENERATE):reply(200, {
    headers = { ["content-type"] = "application/vnd.amazon.eventstream" },
    body = frame("assistantResponseEvent", { content = "ok" })
      .. frame("metadataEvent", { stopReason = "END_TURN" })
      .. frame("meteringEvent", { unit = "credit", unitPlural = "credits", usage = 0.25 }),
  })

  t:equal(t:chat("kiro", hello()).choices[1].message.content, "ok")

  local consumption = t:request_record().consumption
  t:equal(consumption[1].meter, "credits")
  t:equal(consumption[1].amount, 0.25)
end)

test.case("an oversized conversation answers context_length_exceeded", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", GENERATE):reply(400, { body = '{"message":"Input is too long.","reason":"CONTENT_LENGTH_EXCEEDS_THRESHOLD"}' })

  local failure = t:raises("context_length_exceeded", function() t:chat("kiro", hello()) end)

  t:contains(failure.message, "CONTENT_LENGTH_EXCEEDS_THRESHOLD")
end)

test.case("builder ID accounts send the shared profile", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", GENERATE):reply(429, { body = '{"message":"Too many requests"}' })

  t:raises("rate_limit", function() t:chat("kiro", hello()) end)

  t:equal(t.http.calls[1].json.profileArn, "arn:aws:codewhisperer:us-east-1:638616132270:profile/AAAACCCCXXXX")
  t:equal(t.http.calls[1].headers["x-amz-target"], "AmazonCodeWhispererStreamingService.GenerateAssistantResponse")
end)

test.case("thinking on a model without it is refused", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t:raises("invalid_request_error", function() t:chat("kiro", hello("deepseek-3.2-thinking")) end)
end)

test.case("7.0.0 moves the expiry out of the data", function(t)
  local old = {}
  for key, value in pairs(ACCOUNT) do old[key] = value end
  old.expires_at = "2026-01-01T00:00:00Z"
  t:credentials { { id = "a", data = old } }

  t:migrate("6.1.0")

  t:equal(t:credential("a").data.expires_at, nil)
  t:equal(t:credential("a").data.refresh_token, ACCOUNT.refresh_token)
end)

test.case("the token form needs one token", function(t)
  local view = t:open_view("kiro", "credential.tokens")
  view:click("save")
  t:equal(view.error, "either access_token or refresh_token is required")
  view:set("refresh_token", "short")
  view:click("save")
  t:equal(view.error, "refresh_token appears invalid (too short)")
  view:set("refresh_token", NEW_REFRESH)
  view:click("save")
  t:equal(view.saved_credential.refresh_token, NEW_REFRESH)
end)

test.case("tool result images forward on userInputMessage.images", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  local function frame(kind, payload)
    return aws.event_stream.encode {
      headers = { [":message-type"] = "event", [":event-type"] = kind }, payload = json.encode(payload),
    }
  end
  t.http:on("POST", GENERATE):reply(200, {
    headers = { ["content-type"] = "application/vnd.amazon.eventstream" },
    body = frame("assistantResponseEvent", { content = "red square" })
      .. frame("metadataEvent", { stopReason = "END_TURN" }),
  })

  local result = t:chat("kiro", {
    model = "claude-sonnet-4.5",
    messages = {
      { role = "user", content = "read blind.png" },
      { role = "assistant", content = "", tool_calls = { { id = "call_1", type = "function", ["function"] = { name = "read_file", arguments = '{"path":"/work/blind.png"}' } } } },
      { role = "tool", tool_call_id = "call_1", content = {
        { type = "image_url", image_url = { url = "data:image/png;base64,iVBORw0KGgo=" } },
      } },
    },
  })

  t:equal(result.choices[1].message.content, "red square")
  local current = t.http.calls[1].json.conversationState.currentMessage.userInputMessage
  t:equal(current.images[1].format, "png")
  t:equal(current.images[1].source.bytes, "iVBORw0KGgo=")
  t:equal(current.userInputMessageContext.toolResults[1].toolUseId, "call_1")
  t:contains(current.userInputMessageContext.toolResults[1].content[1].text, "attached")
  t.http:expect_done()
end)

test.case("models_per_credential merges catalogs across accounts", function(t)
  local second = {}
  for key, value in pairs(ACCOUNT) do second[key] = value end
  second.access_token = "aoa-second-access-token-000000"
  t:credentials { { id = "a", data = ACCOUNT }, { id = "b", data = second } }
  t.http:on("GET", CATALOG)
    :reply(200, { json = { models = { { modelId = "claude-sonnet-4.5", modelName = "Sonnet" } } } })
    :reply(200, { json = { models = { { modelId = "claude-sonnet-4.5", modelName = "Sonnet" }, { modelId = "glm-5", modelName = "GLM 5" } } } })

  local models = t:models("kiro")

  t:equal(#models, 2)
  t:equal(models[1].name, "claude-sonnet-4.5")
  t:equal(models[2].name, "glm-5")
  t.http:expect_done()
end)
