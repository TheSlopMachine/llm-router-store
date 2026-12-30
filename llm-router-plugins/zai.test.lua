local test = require("test")

local BASE = "https://api.z.ai/api/paas/v4"
local KEY = "zai-key-aaaaaaaaaaaaaaaaaaaaaa"

local function hello(model)
  return { model = model or "glm-4.6", messages = { { role = "user", content = "hi" } } }
end

local function answer(text)
  return { json = {
    id = "chatcmpl-1", object = "chat.completion", created = 1, model = "glm-4.6",
    choices = { { index = 0, finish_reason = "stop", message = { role = "assistant", content = text } } },
  } }
end

local function business(status, code, message)
  return status, { json = { error = { code = code, message = message } } }
end

test.case("the thinking switch follows the effort", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t.http:on("POST", BASE .. "/chat/completions"):reply(200, answer("ok")):reply(200, answer("ok"))
  local request = hello()
  request.reasoning_effort = "none"
  request.stop = "END"
  t:chat("zai", request)
  request.reasoning_effort = "max"
  t:chat("zai", request)

  t:equal(t.http.calls[1].json.thinking, { type = "disabled" })
  t:equal(t.http.calls[1].json.stop, { "END" })
  t:equal(t.http.calls[2].json.thinking, { type = "enabled" })
end)

test.case("an effort other than max or none is refused", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  local request = hello()
  request.reasoning_effort = "low"
  t:raises("invalid_request_error", function() t:chat("zai", request) end)
end)

test.case("an unknown model answers model_not_found", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t.http:on("POST", BASE .. "/chat/completions"):reply(business(400, "1211", "Unknown Model"))
  t:raises("model_not_found", function() t:chat("zai", hello("glm-404")) end)
end)

test.case("overload fails without touching the key", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t.http:on("POST", BASE .. "/chat/completions"):reply(business(429, "1305", "busy"))
  t:raises("overloaded", function() t:chat("zai", hello()) end)
  t:equal(t:credential("a"):blocked(), nil)
end)

test.case("no balance cools the key for the model", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t.http:on("POST", BASE .. "/chat/completions"):reply(business(429, "1113", "Insufficient balance"))
  t:raises("payment_required", function() t:chat("zai", hello()) end)
  t:equal(t:credential("a"):blocked("glm-4.6").reason, "no balance for model")
end)

test.case("a usage quota answers insufficient_quota", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t.http:on("POST", BASE .. "/chat/completions"):reply(business(429, "1308", "quota"))
  t:raises("insufficient_quota", function() t:chat("zai", hello()) end)
  t:equal(t:credential("a"):blocked(), nil)
  t:equal(t:meter("usage", { credential = "a", model = "glm-4.6" }).exhausted, true)
  t:raises("insufficient_quota", function() t:chat("zai", hello()) end)
  t:equal(#t.http.calls, 1, "the second request skips the key")
  t:equal(t:credential("a").billing, "prepaid")
end)

test.case("an auth failure rejects the key", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t.http:on("POST", BASE .. "/chat/completions"):reply(business(401, "1000", "Authentication failed"))
  t:raises("authentication_error", function() t:chat("zai", hello()) end)
end)

test.case("free models join the listing after a probe", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t.http:on("GET", BASE .. "/models"):reply(200, { json = { data = { { id = "glm-4.6" } } } })
  t.http:on("POST", BASE .. "/chat/completions")
    :reply(business(400, "1214", "empty prompt"))
    :reply(business(400, "1211", "Unknown Model"))
    :reply(business(400, "1214", "empty prompt"))

  local names, prices, outputs = {}, {}, {}
  for _, card in ipairs(t:models("zai")) do
    names[#names + 1] = card.name
    prices[card.name] = card.pricing
    outputs[card.name] = card.max_tokens
    t:equal(card.output_modalities, { "text" })
  end

  t:equal(names, { "glm-4.6", "glm-4.6v-flash", "glm-4.7-flash" })
  t:equal(prices["glm-4.7-flash"].input, 0)
  t:equal(outputs["glm-4.6v-flash"], 32768)
end)

test.case("a model test tells a missing model", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t.http:on("POST", BASE .. "/chat/completions"):reply(business(400, "1211", "Unknown Model"))
  t:equal(t:test_model("zai", "glm-404").status, "unhealthy")
  t.http:on("POST", BASE .. "/chat/completions"):reply(business(400, "1214", "empty prompt"))
  t:equal(t:test_model("zai", "glm-4.6").status, "healthy")
end)
