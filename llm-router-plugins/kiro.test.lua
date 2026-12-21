local test = require("test")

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

test.case("a monthly limit is a week-long quota park", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", GENERATE):reply(429, { body = '{"message":"Maximum usage reached for this month."}' })

  t:raises("insufficient_quota", function() t:chat("kiro", hello()) end)

  t:equal(t:credential("a"):parked().reason, "quota exhausted")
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
