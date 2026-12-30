local test = require("test")

local BASE = "https://api.cerebras.ai/v1"
local KEY = "csk-aaaaaaaaaaaaaaaaaaaaaaaa"

local function hello(model)
  return { model = model or "llama-3.3-70b", messages = { { role = "user", content = "hi" } } }
end

local function answer(text)
  return { json = {
    id = "chatcmpl-1", object = "chat.completion", created = 1, model = "llama-3.3-70b",
    choices = { { index = 0, finish_reason = "stop", message = { role = "assistant", content = text } } },
  } }
end

test.case("the body keeps known fields and sends reasoning back", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t.http:on("POST", BASE .. "/chat/completions"):reply(200, answer("ok"))

  t:chat("cerebras", {
    model = "llama-3.3-70b",
    messages = {
      { role = "user", content = "hi" },
      { role = "assistant", content = "hello", reasoning_content = "thought" },
      { role = "user", content = "again" },
    },
    metadata = { trace = "x" },
  })

  local body = t.http.calls[1].json
  t:equal(body.metadata, nil)
  t:equal(body.messages[2].reasoning, "thought")
  t:equal(body.messages[2].reasoning_content, nil)
end)

test.case("no credit closes the whole key", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t.http:on("POST", BASE .. "/chat/completions"):reply(402, { json = { message = "Payment required" } })

  local failure = t:raises("payment_required", function() t:chat("cerebras", hello()) end)

  t:contains(failure.message, "no credit left")
  local block = t:credential("a"):blocked()
  t:equal(block.reason, "credit exhausted")
  t:equal(block.model, nil)
end)

test.case("a daily limit spends the requests meter", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t.http:on("POST", BASE .. "/chat/completions")
    :reply(429, { headers = { ["retry-after"] = "3600" }, json = { message = "Requests per day limit exceeded" } })

  t:raises("insufficient_quota", function() t:chat("cerebras", hello()) end)

  t:equal(t:meter("requests", { credential = "a", model = "llama-3.3-70b" }).exhausted, true)
  t:equal(t:credential("a"):blocked(), nil)
  t:raises("insufficient_quota", function() t:chat("cerebras", hello()) end)
  t:equal(#t.http.calls, 1, "the second request skips the key")
end)

test.case("an unsupported effort is refused", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  local request = hello("gpt-oss-120b")
  request.reasoning_effort = "none"
  t:raises("invalid_request_error", function() t:chat("cerebras", request) end)
  t:equal(#t.http.calls, 0)
end)

test.case("the public catalog describes the keyed listing", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t.http:on("GET", BASE .. "/models"):reply(200, { json = { data = { { id = "qwen-3-32b" }, { id = "private-model" } } } })
  t.http:on("GET", "https://api.cerebras.ai/public/v1/models"):reply(200, { json = { data = {
    { id = "qwen-3-32b", name = "Qwen 3 32B", capabilities = { tools = true, vision = false },
      limits = { max_context_length = 65536, max_completion_tokens = 8192 } },
  } } })

  local cards = {}
  for _, card in ipairs(t:models("cerebras")) do cards[card.name] = card end

  t:equal(cards["qwen-3-32b"].display_name, "Qwen 3 32B")
  t:equal(cards["qwen-3-32b"].context_window, 65536)
  t:equal(cards["qwen-3-32b"].input_modalities, { "text" })
  t:equal(cards["qwen-3-32b"].output_modalities, { "text" })
  t:truthy(cards["private-model"], "a model the catalog does not describe stays listed")
end)

test.case("the listing survives a missing public catalog", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t.http:on("GET", BASE .. "/models"):reply(200, { json = { data = { { id = "llama-3.3-70b" } } } })
  t.http:on("GET", "https://api.cerebras.ai/public/v1/models"):reply(500, { body = "" })

  local cards = t:models("cerebras")

  t:equal(#cards, 1)
  t:equal(cards[1].name, "llama-3.3-70b")
end)

test.case("the key form trims the key", function(t)
  local view = t:open_view("cerebras", "credential.api_key")
  view:set("api_key", "  " .. KEY .. "  ")
  view:click("save")
  t:equal(view.saved_credential.api_key, KEY)
end)
