local test = require("test")
local time = require("time")

local BASE = "https://openrouter.ai/api/v1"
local KEY_A = "sk-or-v1-aaaaaaaaaaaaaaaaaaaa"
local KEY_B = "sk-or-v1-bbbbbbbbbbbbbbbbbbbb"

local function hello()
  return { model = "openai/gpt-4o-mini", messages = { { role = "user", content = "hi" } } }
end

local function answer(text, cost)
  return { json = {
    id = "gen-1", object = "chat.completion", created = 1, model = "openai/gpt-4o-mini",
    choices = { { index = 0, finish_reason = "stop", message = { role = "assistant", content = text } } },
    usage = { prompt_tokens = 10, completion_tokens = 2, total_tokens = 12, cost = cost },
  } }
end

local function failure(status, message, metadata)
  return status, { json = { error = { code = status, message = message, metadata = metadata } } }
end

local function first_and_second(t)
  local first = t.http.calls[1].headers.authorization == "Bearer " .. KEY_A and "a" or "b"
  return first, first == "a" and "b" or "a"
end

test.case("the reported cost reaches the request record", function(t)
  t:credentials { { id = "a", data = { api_key = KEY_A } } }
  t.http:on("POST", BASE .. "/chat/completions"):reply(200, answer("ok", 0.00042))

  t:chat("openrouter", hello())

  local record = t:request_record()
  t:equal(record.cost, { amount = 0.00042, currency = "USD" })
  t:equal(record.usage.prompt_tokens, 10)
end)

test.case("spent credits empty the balance and close the key", function(t)
  t:credentials { { id = "a", data = { api_key = KEY_A } }, { id = "b", data = { api_key = KEY_B } } }
  t.http:on("POST", BASE .. "/chat/completions")
    :reply(failure(402, "Insufficient credits"))
    :reply(200, answer("ok"))

  t:chat("openrouter", hello())

  local first = first_and_second(t)
  t:equal(t:credential(first):blocked(), nil)
  t:equal(t:meter("balance", { credential = first }).remaining, 0)
  t.http:on("POST", BASE .. "/chat/completions"):reply(200, answer("ok"))
  t:chat("openrouter", hello())
  t:equal(t.http.calls[3].headers.authorization, t.http.calls[2].headers.authorization, "the next request skips the spent key")
end)

test.case("the daily limit of free models leaves the key to paid models", function(t)
  t:credentials { { id = "a", data = { api_key = KEY_A } } }
  t.http:on("GET", BASE .. "/models"):reply(200, { json = { data = {
    { id = "z-ai/glm-4.5-air:free", name = "GLM" }, { id = "openai/gpt-4o-mini", name = "GPT" },
  } } })
  t:models("openrouter")
  t.http:on("POST", BASE .. "/chat/completions")
    :reply(failure(429, "Rate limit exceeded: free-models-per-day. Add 10 credits to unlock 1000 free model requests per day",
      { headers = { ["X-RateLimit-Limit"] = "50", ["X-RateLimit-Remaining"] = "0", ["X-RateLimit-Reset"] = string.format("%d", (time.now() + 3600) * 1000) } }))
    :reply(200, answer("ok"))
  local request = hello()
  request.model = "z-ai/glm-4.5-air:free"

  t:raises("insufficient_quota", function() t:chat("openrouter", request) end)

  local state = t:meter("free_requests", { credential = "a", group = "free" })
  t:equal(state.limit, 50)
  t:equal(state.exhausted, true)
  t:raises("insufficient_quota", function() t:chat("openrouter", request) end)
  t:equal(t:chat("openrouter", hello()).choices[1].message.content, "ok")
end)

test.case("a request too large for the credit moves on without a cooldown", function(t)
  t:credentials { { id = "a", data = { api_key = KEY_A } }, { id = "b", data = { api_key = KEY_B } } }
  t.http:on("POST", BASE .. "/chat/completions")
    :reply(failure(402, "This request requires more credits. You can only afford 120 tokens."))
    :reply(200, answer("ok"))

  t:chat("openrouter", hello())

  local first = first_and_second(t)
  t:equal(t:credential(first):blocked(), nil)
end)

test.case("a key budget cools until its reset", function(t)
  t:credentials { { id = "a", data = { api_key = KEY_A } } }
  t.http:on("POST", BASE .. "/chat/completions")
    :reply(failure(403, "Key limit exceeded", { limit_source = "key", resets_at = "2099-01-01T00:00:00Z" }))

  t:raises("insufficient_quota", function() t:chat("openrouter", hello()) end)

  t:equal(t:credential("a"):blocked().reason, "budget limit reached")
end)

test.case("a guardrail block never tries another key", function(t)
  t:credentials { { id = "a", data = { api_key = KEY_A } }, { id = "b", data = { api_key = KEY_B } } }
  t.http:on("POST", BASE .. "/chat/completions"):reply(failure(403, "Blocked by guardrail"))

  t:raises("permission_denied", function() t:chat("openrouter", hello()) end)

  t:equal(#t.http.calls, 1)
end)

test.case("a provider failure is upstream, not the key", function(t)
  t:credentials { { id = "a", data = { api_key = KEY_A } } }
  t.http:on("POST", BASE .. "/chat/completions")
    :reply(failure(502, "Provider returned error", { raw = "backend exploded" }))

  local raised = t:raises("upstream_error", function() t:chat("openrouter", hello()) end)

  t:contains(raised.message, "backend exploded")
  t:equal(t:credential("a"):blocked(), nil)
end)

test.case("a credential test reads the balance", function(t)
  t:credentials { { id = "a", data = { api_key = KEY_A } } }
  t.http:on("GET", BASE .. "/key"):reply(200, { json = { data = { limit = 10, limit_remaining = 7.5 } } })

  t:equal(t:test_credential("a").status, "healthy")

  local balance = t:meter("balance", { credential = "a" })
  t:equal(balance.remaining, 7.5)
  t:equal(balance.limit, 10)
end)
