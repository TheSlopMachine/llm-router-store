local test = require("test")

local SERVER = "http://deepseek:22217"
local ACCOUNT = { email = "user@example.com", password = "secret-password-000000", device_id = "device-000000000000" }

local function hello(model)
  return { model = model or "deepseek-chat", messages = { { role = "user", content = "hi" } } }
end

test.case("chat starts the container and pins x-ds-account", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", SERVER .. "/v1/chat/completions"):reply(200, { json = {
    choices = { { message = { role = "assistant", content = "hi from ds" }, finish_reason = "stop" } },
  } })

  local response = t:chat("deepseek-web", hello())

  t:equal(response.choices[1].message.content, "hi from ds")
  t:equal(t.http.calls[1].headers["x-ds-account"], ACCOUNT.email)
  t.http:expect_done()
end)

test.case("account_not_found syncs the account and retries once", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", SERVER .. "/v1/chat/completions")
    :reply(404, { json = { error = { code = "account_not_found", message = "missing" } } })
    :reply(200, { json = { choices = { { message = { role = "assistant", content = "after sync" }, finish_reason = "stop" } } } })
  t.http:on("PUT", SERVER .. "/admin/api/accounts/user%40example.com"):reply(200, { json = { id = ACCOUNT.email, state = "idle" } })

  local response = t:chat("deepseek-web", hello())

  t:equal(response.choices[1].message.content, "after sync")
  t.http:expect_done()
end)

test.case("account_quota_exhausted closes the credential", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", SERVER .. "/v1/chat/completions"):reply(429, {
    headers = { ["retry-after"] = "120" },
    json = { error = { code = "account_quota_exhausted", message = "quota" } },
  })

  t:raises("rate_limit", function() t:chat("deepseek-web", hello()) end)
  t:equal(t:credential("a"):blocked().reason, "account_quota_exhausted")
  t:raises("rate_limit", function() t:chat("deepseek-web", hello()) end)
  t.http:expect_done()
end)

test.case("test_credential reports idle account healthy", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("GET", SERVER .. "/admin/api/accounts"):reply(200, { json = {
    accounts = { { id = ACCOUNT.email, state = "idle" } },
  } })

  t:equal(t:test_credential("a").status, "healthy")
  t.http:expect_done()
end)
