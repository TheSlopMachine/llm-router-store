local test = require("test")
local time = require("time")

local BASE = "https://openrouter.ai/api/v1"
local KEY_A = "sk-or-v1-aaaaaaaaaaaaaaaaaaaa"
local KEY_B = "sk-or-v1-bbbbbbbbbbbbbbbbbbbb"

local function hello(model)
  return { model = model or "openai/gpt-4o-mini", messages = { { role = "user", content = "hi" } } }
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

local function catalog_reply()
  return 200, { json = { data = {
    { id = "openrouter/free", name = "Free Router", pricing = { prompt = "0", completion = "0" } },
    { id = "z-ai/glm-4.5-air:free", name = "GLM", pricing = { prompt = "0", completion = "0" } },
    { id = "openai/gpt-4o-mini", name = "GPT", pricing = { prompt = "0.00000015", completion = "0.0000006" } },
  } } }
end

local function first_and_second(t)
  local first = t.http.calls[1].headers.authorization == "Bearer " .. KEY_A and "a" or "b"
  return first, first == "a" and "b" or "a"
end

test.case("the reported cost reaches the request record", function(t)
  t:credentials { { id = "a", data = { api_key = KEY_A } } }
  t.http:on("GET", BASE .. "/models"):reply(catalog_reply())
  t.http:on("GET", BASE .. "/key"):reply(200, { json = { data = { is_free_tier = false } } })
  t:models("openrouter")
  t.http:on("POST", BASE .. "/chat/completions"):reply(200, answer("ok", 0.00042))

  t:chat("openrouter", hello())

  local record = t:request_record()
  t:equal(record.cost, { amount = 0.00042, currency = "USD" })
  t:equal(record.usage.prompt_tokens, 10)
end)

test.case("spent credits empty paid balance but leave free models usable", function(t)
  t:credentials { { id = "a", data = { api_key = KEY_A } }, { id = "b", data = { api_key = KEY_B } } }
  t.http:on("GET", BASE .. "/models"):reply(catalog_reply())
  t.http:on("GET", BASE .. "/key")
    :reply(200, { json = { data = { is_free_tier = false } } })
    :reply(200, { json = { data = { is_free_tier = false } } })
  t:models("openrouter")
  t.http:on("POST", BASE .. "/chat/completions")
    :reply(failure(402, "Insufficient credits"))
    :reply(200, answer("ok"))

  t:chat("openrouter", hello())

  local calls_before = #t.http.calls
  local failed_auth = t.http.calls[calls_before - 1].headers.authorization
  local failed_id = failed_auth == "Bearer " .. KEY_A and "a" or "b"
  t:equal(t:credential(failed_id):blocked(), nil)
  local paid_meter = t:meter("balance", { credential = failed_id, group = "paid" })
  t:equal(paid_meter.exhausted, true)
  t:equal(paid_meter.remaining, nil)

  -- Next paid request skips the spent key.
  t.http:on("POST", BASE .. "/chat/completions"):reply(200, answer("ok"))
  t:chat("openrouter", hello())
  t:equal(t.http.calls[#t.http.calls].headers.authorization, t.http.calls[calls_before].headers.authorization, "paid request skips spent key")
end)

test.case("a key with empty paid balance still serves free models", function(t)
  t:credentials { { id = "a", data = { api_key = KEY_A } } }
  t.http:on("GET", BASE .. "/models"):reply(catalog_reply())
  t.http:on("GET", BASE .. "/key"):reply(200, { json = { data = { is_free_tier = false } } })
  t:models("openrouter")
  t.http:on("POST", BASE .. "/chat/completions")
    :reply(failure(402, "Insufficient credits"))
    :reply(200, answer("free-ok", 0))

  t:raises("payment_required", function() t:chat("openrouter", hello()) end)
  t:equal(t:chat("openrouter", hello("z-ai/glm-4.5-air:free")).choices[1].message.content, "free-ok")
end)

test.case("negative balance cools the whole key", function(t)
  t:credentials { { id = "a", data = { api_key = KEY_A } } }
  t.http:on("GET", BASE .. "/models"):reply(catalog_reply())
  t.http:on("GET", BASE .. "/key"):reply(200, { json = { data = { is_free_tier = false } } })
  t:models("openrouter")
  t.http:on("POST", BASE .. "/chat/completions")
    :reply(failure(402, "Your account has a negative credit balance"))

  t:raises("payment_required", function() t:chat("openrouter", hello("z-ai/glm-4.5-air:free")) end)

  t:equal(t:credential("a"):blocked().reason, "negative balance")
end)

test.case("the daily limit of free models leaves the key to paid models", function(t)
  t:credentials { { id = "a", data = { api_key = KEY_A } } }
  t.http:on("GET", BASE .. "/models"):reply(catalog_reply())
  t.http:on("GET", BASE .. "/key"):reply(200, { json = { data = { is_free_tier = false } } })
  t:models("openrouter")
  t.http:on("POST", BASE .. "/chat/completions")
    :reply(failure(429, "Rate limit exceeded: free-models-per-day. Add 10 credits to unlock 1000 free model requests per day",
      { headers = { ["X-RateLimit-Limit"] = "50", ["X-RateLimit-Remaining"] = "0", ["X-RateLimit-Reset"] = string.format("%d", (time.now() + 3600) * 1000) } }))
    :reply(200, answer("ok"))

  t:raises("insufficient_quota", function() t:chat("openrouter", hello("z-ai/glm-4.5-air:free")) end)

  local state = t:meter("free_requests", { credential = "a", group = "free" })
  t:equal(state.limit, 50)
  t:equal(state.exhausted, true)
  -- openrouter/free shares the same free meter group.
  t:raises("insufficient_quota", function() t:chat("openrouter", hello("openrouter/free")) end)
  t:equal(t:chat("openrouter", hello()).choices[1].message.content, "ok")
end)

test.case("free per-minute limit cools only the free group", function(t)
  t:credentials { { id = "a", data = { api_key = KEY_A } } }
  t.http:on("GET", BASE .. "/models"):reply(catalog_reply())
  t.http:on("GET", BASE .. "/key"):reply(200, { json = { data = { is_free_tier = false } } })
  t:models("openrouter")
  t.http:on("POST", BASE .. "/chat/completions")
    :reply(failure(429, "Rate limit exceeded: free-models-per-min",
      { headers = { ["X-RateLimit-Reset"] = string.format("%d", (time.now() + 45) * 1000) } }))
    :reply(200, answer("paid-ok"))

  t:raises("rate_limit", function() t:chat("openrouter", hello("z-ai/glm-4.5-air:free")) end)

  local block = t:credential("a"):blocked()
  t:equal(block.group, "free")
  t:equal(block.reason, "free models rate limited")
  t:equal(t:chat("openrouter", hello()).choices[1].message.content, "paid-ok")
end)

test.case("upstream 429 provider error does not cool the key", function(t)
  t:credentials { { id = "a", data = { api_key = KEY_A } } }
  t.http:on("GET", BASE .. "/models"):reply(catalog_reply())
  t.http:on("GET", BASE .. "/key"):reply(200, { json = { data = { is_free_tier = false } } })
  t:models("openrouter")
  t.http:on("POST", BASE .. "/chat/completions")
    :reply(failure(429, "Provider returned error", { raw = "upstream model saturated" }))

  local raised = t:raises("upstream_error", function() t:chat("openrouter", hello("z-ai/glm-4.5-air:free")) end)

  t:contains(raised.message, "upstream model saturated")
  t:equal(t:credential("a"):blocked(), nil)
end)

test.case("a request too large for the credit moves on without a cooldown", function(t)
  t:credentials { { id = "a", data = { api_key = KEY_A } }, { id = "b", data = { api_key = KEY_B } } }
  t.http:on("GET", BASE .. "/models"):reply(catalog_reply())
  t.http:on("GET", BASE .. "/key")
    :reply(200, { json = { data = { is_free_tier = false } } })
    :reply(200, { json = { data = { is_free_tier = false } } })
  t:models("openrouter")
  t.http:on("POST", BASE .. "/chat/completions")
    :reply(failure(402, "This request requires more credits. You can only afford 120 tokens."))
    :reply(200, answer("ok"))

  t:chat("openrouter", hello())

  local first = t.http.calls[#t.http.calls - 1].headers.authorization == "Bearer " .. KEY_A and "a" or "b"
  t:equal(t:credential(first):blocked(), nil)
end)

test.case("a key budget cools until its reset", function(t)
  t:credentials { { id = "a", data = { api_key = KEY_A } } }
  t.http:on("GET", BASE .. "/models"):reply(catalog_reply())
  t.http:on("GET", BASE .. "/key"):reply(200, { json = { data = { is_free_tier = false } } })
  t:models("openrouter")
  t.http:on("POST", BASE .. "/chat/completions")
    :reply(failure(403, "Key limit exceeded", { limit_source = "key", resets_at = "2099-01-01T00:00:00Z" }))

  t:raises("insufficient_quota", function() t:chat("openrouter", hello()) end)

  t:equal(t:credential("a"):blocked().reason, "budget limit reached")
end)

test.case("a guardrail block never tries another key", function(t)
  t:credentials { { id = "a", data = { api_key = KEY_A } }, { id = "b", data = { api_key = KEY_B } } }
  t.http:on("GET", BASE .. "/models"):reply(catalog_reply())
  t.http:on("GET", BASE .. "/key")
    :reply(200, { json = { data = { is_free_tier = false } } })
    :reply(200, { json = { data = { is_free_tier = false } } })
  t:models("openrouter")
  local calls_before = #t.http.calls
  t.http:on("POST", BASE .. "/chat/completions"):reply(failure(403, "Blocked by guardrail"))

  t:raises("permission_denied", function() t:chat("openrouter", hello()) end)

  t:equal(#t.http.calls - calls_before, 1)
end)

test.case("a provider failure is upstream, not the key", function(t)
  t:credentials { { id = "a", data = { api_key = KEY_A } } }
  t.http:on("GET", BASE .. "/models"):reply(catalog_reply())
  t.http:on("GET", BASE .. "/key"):reply(200, { json = { data = { is_free_tier = false } } })
  t:models("openrouter")
  t.http:on("POST", BASE .. "/chat/completions")
    :reply(failure(502, "Provider returned error", { raw = "backend exploded" }))

  local raised = t:raises("upstream_error", function() t:chat("openrouter", hello()) end)

  t:contains(raised.message, "backend exploded")
  t:equal(t:credential("a"):blocked(), nil)
end)

test.case("free-tier key sets free billing, seeds quota and lists only free models", function(t)
  t:credentials { { id = "a", data = { api_key = KEY_A } } }
  t.http:on("GET", BASE .. "/models"):reply(catalog_reply())
  t.http:on("GET", BASE .. "/key"):reply(200, { json = { data = { is_free_tier = true } } })

  local cards = t:models("openrouter")

  t:equal(#cards, 2)
  t:equal(cards[1].name, "openrouter/free")
  t:equal(cards[2].name, "z-ai/glm-4.5-air:free")
  t:equal(t:credential("a").billing, "free")
  local free_meter = t:meter("free_requests", { credential = "a", group = "free" })
  t:equal(free_meter.limit, 50)
end)

test.case("a credential test reads key cap, reset and clears exhaustion after top-up", function(t)
  t:credentials { { id = "a", data = { api_key = KEY_A } } }
  t.http:on("GET", BASE .. "/key")
    :reply(200, { json = { data = { is_free_tier = false, limit = 10, limit_remaining = 7.5, limit_reset = "monthly" } } })
    :reply(200, { json = { data = { is_free_tier = false } } })

  t:equal(t:test_credential("a").status, "healthy")

  local balance = t:meter("balance", { credential = "a", group = "paid" })
  t:equal(balance.remaining, 7.5)
  t:equal(balance.limit, 10)
  t:equal(balance.resets_at ~= nil, true)

  -- Removing the cap (limit_remaining = null) clears the balance meter.
  t:equal(t:test_credential("a").status, "healthy")
  t:equal(t:meter("balance", { credential = "a", group = "paid" }), nil)
end)

test.case("free-tier key upgrades to prepaid after purchasing credits", function(t)
  t:credentials { { id = "a", data = { api_key = KEY_A } } }
  t.http:on("GET", BASE .. "/key")
    :reply(200, { json = { data = { is_free_tier = true } } })
    :reply(200, { json = { data = { is_free_tier = false } } })

  t:equal(t:test_credential("a").status, "healthy")
  t:equal(t:credential("a").billing, "free")

  t:equal(t:test_credential("a").status, "healthy")
  t:equal(t:credential("a").billing, "prepaid")
end)
