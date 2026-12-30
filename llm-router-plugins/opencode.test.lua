local test = require("test")

local BRIDGE = "http://bridge:8080"

local function hello(model)
  return { model = model or "opencode-free", messages = { { role = "user", content = "hi" } } }
end

test.case("keyless chat uses the free account slot", function(t)
  t.http:on("POST", BRIDGE .. "/v1/chat/completions"):reply(200, { json = {
    choices = { { message = { role = "assistant", content = "free reply" }, finish_reason = "stop" } },
  } })

  local response = t:chat("opencode", hello())

  t:equal(response.choices[1].message.content, "free reply")
  t:equal(t.http.calls[1].json.accounts, { "free" })
  t:equal(t.http.calls[1].json.anonymize_tools, nil)
  t.http:expect_done()
end)

test.case("chat forwards anonymize_tools when enabled in provider settings", function(t)
  t:settings { anonymize_tools = true }
  t.http:on("POST", BRIDGE .. "/v1/chat/completions"):reply(200, { json = {
    choices = { { message = { role = "assistant", content = "anon reply" }, finish_reason = "stop" } },
  } })

  local response = t:chat("opencode", hello())

  t:equal(response.choices[1].message.content, "anon reply")
  t:equal(t.http.calls[1].json.anonymize_tools, true)
  t.http:expect_done()
end)

test.case("rate limit without a proxy pool fails with rate_limit", function(t)
  t.http:on("POST", BRIDGE .. "/v1/chat/completions"):reply(429, { json = {
    error = { code = "rate_limit", message = "free limit reached", reset_at = 1800000000 },
  } })

  t:raises("rate_limit", function() t:chat("opencode", hello()) end)
end)

test.case("models fetches the free account listing", function(t)
  t.http:on("GET", BRIDGE .. "/accounts/free/models"):reply(200, { json = {
    models = { {
      name = "opencode-free",
      display_name = "OpenCode Free",
      context_window = 128000,
      input_modalities = { "text" },
      output_modalities = { "text" },
    } },
  } })

  local models = t:models("opencode")

  t:equal(#models, 1)
  t:equal(models[1].name, "opencode-free")
  t:equal(models[1].input_modalities, { "text" })
  t:equal(models[1].output_modalities, { "text" })
  t.http:expect_done()
end)
