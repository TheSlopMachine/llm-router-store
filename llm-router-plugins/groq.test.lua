local test = require("test")

local BASE = "https://api.groq.com/openai/v1"

local function hello(model)
  return { model = model or "llama-3.3-70b-versatile", messages = { { role = "user", content = "hi" } } }
end

local function answer(text)
  return { json = {
    id = "chatcmpl-1", object = "chat.completion", created = 1, model = "llama-3.3-70b-versatile",
    choices = { { index = 0, finish_reason = "stop", message = { role = "assistant", content = text } } },
    usage = { prompt_tokens = 3, completion_tokens = 1, total_tokens = 4 },
  } }
end

test.case("sends the key and returns the answer", function(t)
  t:credentials { { id = "a", data = { api_key = "gsk_aaaaaaaaaaaaaaaaaaaa" } } }
  t.http:on("POST", BASE .. "/chat/completions"):reply(200, answer("hello"))

  local result = t:chat("groq", hello())

  t:equal(result.choices[1].message.content, "hello")
  t:equal(t.http.calls[1].headers.authorization, "Bearer gsk_aaaaaaaaaaaaaaaaaaaa")
  t:equal(t.http.calls[1].json.model, "llama-3.3-70b-versatile")
  t.http:expect_done()
end)

test.case("a daily limit spends the requests meter and moves to the next key", function(t)
  t:credentials {
    { id = "a", data = { api_key = "gsk_aaaaaaaaaaaaaaaaaaaa" } },
    { id = "b", data = { api_key = "gsk_bbbbbbbbbbbbbbbbbbbb" } },
  }
  t.http:on("POST", BASE .. "/chat/completions")
    :reply(429, { json = { error = { message = "Rate limit reached on requests per day (RPD). Please try again in 7m12s." } } })
    :reply(200, answer("second"))

  local result = t:chat("groq", hello())

  t:equal(result.choices[1].message.content, "second")
  local first = t.http.calls[1].headers.authorization == "Bearer gsk_aaaaaaaaaaaaaaaaaaaa" and "a" or "b"
  t:equal(t:credential(first):blocked(), nil)
  t:equal(t:meter("requests", { credential = first, model = "llama-3.3-70b-versatile" }).exhausted, true)
  t.http:on("POST", BASE .. "/chat/completions"):reply(200, answer("third"))
  t:chat("groq", hello())
  t:equal(t.http.calls[3].headers.authorization, t.http.calls[2].headers.authorization, "the next request skips the spent key")
end)

test.case("a minute limit with one key answers rate_limit", function(t)
  t:credentials { { id = "a", data = { api_key = "gsk_aaaaaaaaaaaaaaaaaaaa" } } }
  t.http:on("POST", BASE .. "/chat/completions")
    :reply(429, { headers = { ["retry-after"] = "12" }, json = { error = { message = "tokens per minute" } } })

  local failure = t:raises("rate_limit", function() t:chat("groq", hello()) end)

  t:contains(failure.message, "Groq rate limit reached")
  t:equal(t:credential("a"):blocked("llama-3.3-70b-versatile").reason, "rate limited")
end)

test.case("unaccepted model terms answer permission_denied", function(t)
  t:credentials { { id = "a", data = { api_key = "gsk_aaaaaaaaaaaaaaaaaaaa" } } }
  t.http:on("POST", BASE .. "/chat/completions")
    :reply(400, { json = { error = { code = "model_terms_required", message = "terms" } } })

  local failure = t:raises("permission_denied", function() t:chat("groq", hello("canopylabs/orpheus-v1-english")) end)

  t:contains(failure.message, "terms accepted")
end)

test.case("an unsupported effort is refused before any request", function(t)
  t:credentials { { id = "a", data = { api_key = "gsk_aaaaaaaaaaaaaaaaaaaa" } } }
  local request = hello("openai/gpt-oss-120b")
  request.reasoning_effort = "none"

  local failure = t:raises("invalid_request_error", function() t:chat("groq", request) end)

  t:contains(failure.message, "supported: high, medium, low")
  t:equal(#t.http.calls, 0)
end)

test.case("speech checks the voice", function(t)
  t:credentials { { id = "a", data = { api_key = "gsk_aaaaaaaaaaaaaaaaaaaa" } } }
  local failure = t:raises("invalid_request_error", function()
    t:speech("groq", { model = "canopylabs/orpheus-v1-english", input = "hi", voice = "nobody" })
  end)
  t:contains(failure.message, "voice nobody is not supported")
end)

test.case("the listing becomes model cards", function(t)
  t:credentials { { id = "a", data = { api_key = "gsk_aaaaaaaaaaaaaaaaaaaa" } } }
  t.http:on("GET", BASE .. "/models"):reply(200, { json = { data = {
    { id = "whisper-large-v3", active = true, input_modalities = { "audio" }, output_modalities = { "text" } },
    { id = "canopylabs/orpheus-v1-english", active = true, input_modalities = { "text" }, output_modalities = { "audio" } },
    { id = "llama-guard", active = false, input_modalities = { "text" }, output_modalities = { "text" } },
    { id = "qwen/qwen3-32b", active = true, input_modalities = { "text" }, output_modalities = { "text" },
      supported_features = { "tools", "reasoning" }, context_window = 131072 },
  } } })

  local cards = {}
  for _, card in ipairs(t:models("groq")) do cards[card.name or card.id] = card end

  t:truthy(cards["whisper-large-v3"], "whisper is listed")
  t:equal(cards["whisper-large-v3"].input_modalities, { "audio" })
  t:equal(cards["whisper-large-v3"].output_modalities, { "text" })
  t:equal(cards["canopylabs/orpheus-v1-english"].input_modalities, { "text" })
  t:equal(cards["canopylabs/orpheus-v1-english"].output_modalities, { "audio" })
  t:equal(cards["llama-guard"], nil)
  t:truthy(cards["qwen/qwen3-32b"], "qwen is listed")
  t:equal(cards["qwen/qwen3-32b"].input_modalities, { "text" })
  t:equal(cards["qwen/qwen3-32b"].output_modalities, { "text" })
end)

test.case("a model test reads the model metadata", function(t)
  t:credentials { { id = "a", data = { api_key = "gsk_aaaaaaaaaaaaaaaaaaaa" } } }
  t.http:on("GET", BASE .. "/models/llama-3.3-70b-versatile"):reply(200, { json = { id = "llama-3.3-70b-versatile" } })
  t:equal(t:test_model("groq", "llama-3.3-70b-versatile").status, "healthy")

  t.http:on("GET", BASE .. "/models/gone"):reply(404, { json = { error = { message = "not found" } } })
  t:equal(t:test_model("groq", "gone").status, "unhealthy")
end)

test.case("413 upgrade prompt marks the key as free", function(t)
  t:credentials { { id = "free", data = { api_key = "gsk_aaaaaaaaaaaaaaaaaaaa" } } }
  t.http:on("POST", BASE .. "/chat/completions")
    :reply(413, { json = { error = { message = "Request too large. Need more tokens? Upgrade to Dev Tier." } } })
  t:raises("invalid_request_error", function() t:chat("groq", hello()) end)
  t:equal(t:credential("free").billing, "free")
end)

test.case("blocked_api_access spend limit marks the key as metered", function(t)
  t:credentials { { id = "paid", data = { api_key = "gsk_bbbbbbbbbbbbbbbbbbbb" } } }
  t.http:on("POST", BASE .. "/chat/completions")
    :reply(400, { json = { error = { code = "blocked_api_access", message = "spend limit reached" } } })
  t:raises("invalid_request_error", function() t:chat("groq", hello()) end)
  t:equal(t:credential("paid").billing, "metered")
end)
