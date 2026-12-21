local test = require("test")

local BRIDGE = "http://bridge:8080"
local API = "https://api.anthropic.com/v1"
local API_KEY = "sk-ant-api03-test-key-000000000000"

local function hello(model)
  return { model = model or "claude-sonnet-4-6", messages = { { role = "user", content = "hi" } } }
end

test.case("subscription chat starts the bridge container and refreshes limits", function(t)
  t:credentials { { id = "sub", data = { account = "acc-1", email = "me@example.com" } } }
  t.http:on("POST", BRIDGE .. "/v1/chat/completions"):reply(200, { json = {
    choices = { { message = { role = "assistant", content = "from bridge" }, finish_reason = "stop" } },
  } })
  t.http:on("GET", BRIDGE .. "/accounts/acc-1/limits"):reply(200, { json = { windows = {} } })

  local response = t:chat("claude", hello())

  t:equal(response.choices[1].message.content, "from bridge")
  t.http:expect_done()
end)

test.case("subscription first falls back to api key when bridge fails before output", function(t)
  t:credentials {
    { id = "sub", data = { account = "acc-1", email = "me@example.com" } },
    { id = "key", data = { api_key = API_KEY } },
  }
  t.http:on("POST", BRIDGE .. "/v1/chat/completions"):reply(429, { json = {
    error = { code = "rate_limit", window = "five_hour", message = "limit hit", reset_at = 1800000000 },
  } })
  t.http:on("POST", API .. "/messages"):reply(200, { json = {
    id = "msg_1",
    role = "assistant",
    content = { { type = "text", text = "from api" } },
    stop_reason = "end_turn",
    usage = { input_tokens = 2, output_tokens = 3 },
  } })

  local response = t:chat("claude", hello())

  t:equal(response.choices[1].message.content, "from api")
  t.http:expect_done()
end)

test.case("api_key_first prefers the api key", function(t)
  t:settings { credential_order = "api_key_first" }
  t:credentials {
    { id = "sub", data = { account = "acc-1", email = "me@example.com" } },
    { id = "key", data = { api_key = API_KEY } },
  }
  t.http:on("POST", API .. "/messages"):reply(200, { json = {
    id = "msg_1",
    role = "assistant",
    content = { { type = "text", text = "direct" } },
    stop_reason = "end_turn",
    usage = { input_tokens = 1, output_tokens = 1 },
  } })

  local response = t:chat("claude", hello())

  t:equal(response.choices[1].message.content, "direct")
  t:equal(#t.http.calls, 1)
  t:equal(t.http.calls[1].headers["x-api-key"], API_KEY)
end)

test.case("rejected bridge window exhausts its meter", function(t)
  t:credentials { { id = "sub", data = { account = "acc-1", email = "me@example.com" } } }
  t.http:on("GET", BRIDGE .. "/accounts/acc-1"):reply(200, { json = { status = { signed_in = true, plan = "Pro" } } })
  t.http:on("GET", BRIDGE .. "/accounts/acc-1/limits"):reply(200, { json = {
    windows = { { name = "five_hour", status = "rejected", resets_at = 1800000000 } },
  } })

  t:equal(t:test_credential("sub").status, "healthy")
  t:equal(t:meter("five_hour", { credential = "sub" }).exhausted, true)
  t.http:expect_done()
end)

test.case("api key form validates the sk-ant prefix", function(t)
  local view = t:open_view("claude", "credential.api_key")
  view:set("api_key", "not-an-anthropic-key-000000")
  view:click("save")
  t:contains(view.error, "sk-ant-")
end)
