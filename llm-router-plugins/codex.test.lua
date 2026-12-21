local test = require("test")

local BRIDGE = "http://bridge:8080"

local function hello(model)
  return { model = model or "gpt-5", messages = { { role = "user", content = "hi" } } }
end

test.case("chat runs through the bridge container and records used_percent", function(t)
  t:credentials { { id = "a", data = { account = "acct-1", email = "me@example.com" } } }
  t.http:on("POST", BRIDGE .. "/v1/chat/completions"):reply(200, { json = {
    choices = { { message = { role = "assistant", content = "ok" }, finish_reason = "stop" } },
  } })
  t.http:on("GET", BRIDGE .. "/accounts/acct-1/limits"):reply(200, { json = {
    windows = { { name = "primary", used_percent = 40, resets_at = 1800000000 } },
  } })

  local response = t:chat("codex", hello())

  t:equal(response.choices[1].message.content, "ok")
  t:equal(t:meter("primary", { credential = "a" }).used, 40)
  t.http:expect_done()
end)

test.case("not_signed_in rejects the credential", function(t)
  t:credentials { { id = "a", data = { account = "acct-1", email = "me@example.com" } } }
  t.http:on("POST", BRIDGE .. "/v1/chat/completions"):reply(401, { json = {
    error = { code = "not_signed_in", message = "signed out" },
  } })

  t:raises("authentication_error", function() t:chat("codex", hello()) end)
end)

test.case("models converts bridge cards", function(t)
  t:credentials { { id = "a", data = { account = "acct-1", email = "me@example.com" } } }
  t.http:on("GET", BRIDGE .. "/accounts/acct-1/models"):reply(200, { json = {
    models = { { name = "gpt-5", display_name = "GPT-5", context_window = 200000, max_tokens = 16000 } },
  } })

  local models = t:models("codex")

  t:equal(#models, 1)
  t:equal(models[1].name, "gpt-5")
  t.http:expect_done()
end)

test.case("test_credential reports signed out account unhealthy", function(t)
  t:credentials { { id = "a", data = { account = "acct-1", email = "me@example.com" } } }
  t.http:on("GET", BRIDGE .. "/accounts/acct-1"):reply(200, { json = { status = { signed_in = false } } })

  local result = t:test_credential("a")

  t:equal(result.status, "unhealthy")
  t:contains(result.message, "not signed in")
end)
