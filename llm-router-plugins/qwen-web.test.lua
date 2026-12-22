local test = require("test")

local AUTH = "https://auth.qwen.ai/api/v2/auths/signin"
local EGRESS = "http://qwen:8790/fetch"
-- Unsigned JWT with {"exp":4102444800} (2100-01-01).
local TOKEN = "eyJhbGciOiJub25lIn0.eyJleHAiOjQxMDI0NDQ4MDB9.sig"
local ACCOUNT = {
  email = "qwen@example.com",
  password_hash = string.rep("a", 64),
}

test.case("models signs in and fetches the list through the egress container", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  t.http:on("POST", EGRESS):reply(200, { json = {
    data = {
      data = {
        { id = "qwen3-max", name = "Qwen3 Max", info = { is_active = true, meta = { chat_type = { "t2t" }, capabilities = { vision = true, thinking = true } } } },
      },
    },
  } })

  local models = t:models("qwen-web")

  t:truthy(#models >= 1)
  t:equal(t.http.calls[2].json.path, "/api/v2/models/")
  t.http:expect_done()
end)

test.case("a daily model limit keeps the account for other models", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  t.http:on("POST", EGRESS)
    :reply(200, { json = { success = true } })
    :reply(200, { json = { success = true, data = { id = "chat-1" } } })
    :reply(200, { events = { { data = {
      response_id = "r1",
      choices = { { delta = { phase = "answer", content = "You've reached today's Qwen3-Max limit", extra = { update_member = true } } } },
    } } } })
    :reply(202, { json = {} })
  local request = { model = "qwen3-max", messages = { { role = "user", content = "hi" } } }

  t:raises("rate_limit", function() t:chat("qwen-web", request) end)

  t:equal(t:credential("a"):blocked(), nil)
  t:equal(t:credential("a").billing, "free")
  t:equal(t:meter("daily_model", { credential = "a", model = "qwen3-max" }).exhausted, true)
  request.model = "qwen3-max-search"
  local failure = t:raises("rate_limit", function() t:chat("qwen-web", request) end)
  t:contains(failure.message, "today's limit")
  t.http:expect_done()
end)

test.case("test_credential reports invalid credentials unhealthy", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(400, { json = {
    data = { code = "Unauthorized", details = "bad password" },
  } })

  local result = t:test_credential("a")

  t:equal(result.status, "unhealthy")
  t:contains(result.message, "bad password")
end)

test.case("test_credential succeeds after sign-in", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })

  t:equal(t:test_credential("a").status, "healthy")
  t.http:expect_done()
end)
