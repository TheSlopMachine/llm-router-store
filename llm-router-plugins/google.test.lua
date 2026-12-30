local test = require("test")

local BASE = "https://generativelanguage.googleapis.com/v1beta"
local KEY = "AIzaSy-test-key-00000000000000000000"
local KEY_TWO = "AIzaSy-test-key-11111111111111111111"

local function hello(model)
  return { model = model or "gemini-2.5-flash", messages = { { role = "user", content = "hi" } } }
end

local function gemini_reply(text)
  return {
    candidates = { { content = { parts = { { text = text } } }, finishReason = "STOP" } },
    usageMetadata = { promptTokenCount = 3, candidatesTokenCount = 5, totalTokenCount = 8 },
  }
end

test.case("chat sends x-goog-api-key and returns text", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t.http:on("POST", BASE .. "/models/gemini-2.5-flash:generateContent"):reply(200, { json = gemini_reply("hello") })

  local response = t:chat("google", hello())

  t:equal(response.choices[1].message.content, "hello")
  t:equal(t.http.calls[1].headers["x-goog-api-key"], KEY)
  t.http:expect_done()
end)

test.case("a 429 cools the key for the model and moves to the next key", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } }, { id = "b", data = { api_key = KEY_TWO } } }
  t.http:on("POST", BASE .. "/models/gemini-2.5-flash:generateContent")
    :reply(429, { headers = { ["retry-after"] = "30" }, json = { error = { message = "quota exceeded" } } })
    :reply(200, { json = gemini_reply("from second") })

  local response = t:chat("google", hello())

  t:equal(response.choices[1].message.content, "from second")
  local first = t.http.calls[1].headers["x-goog-api-key"] == KEY and "a" or "b"
  t:equal(t:credential(first):blocked("gemini-2.5-flash").reason, "rate limited")
  t.http:expect_done()
end)

local function quota_failure(quota_id, value)
  return { json = { error = { code = 429, message = "You exceeded your current quota.", status = "RESOURCE_EXHAUSTED", details = {
    { ["@type"] = "type.googleapis.com/google.rpc.QuotaFailure", violations = {
      { quotaMetric = "generativelanguage.googleapis.com/generate_content_free_tier_requests", quotaId = quota_id, quotaValue = value },
    } },
    { ["@type"] = "type.googleapis.com/google.rpc.RetryInfo", retryDelay = "20s" },
  } } } }
end

test.case("a daily quota spends the meter of the model until midnight", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t.http:on("POST", BASE .. "/models/gemini-2.5-flash:generateContent")
    :reply(429, quota_failure("GenerateRequestsPerDayPerProjectPerModel-FreeTier", "250"))

  t:raises("insufficient_quota", function() t:chat("google", hello()) end)

  local state = t:meter("daily_requests", { credential = "a", model = "gemini-2.5-flash" })
  t:equal(state.limit, 250)
  t:equal(state.exhausted, true)
  t:truthy(state.resets_at - state.observed_at <= 86400, "resets within a day")
  t:equal(t:credential("a"):blocked(), nil)
  t:raises("insufficient_quota", function() t:chat("google", hello()) end)
  t:equal(#t.http.calls, 1, "the second request skips the key")
  t:equal(t:credential("a").billing, "free")
end)

test.case("a minute quota of a paid key leaves the daily meter alone", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t.http:on("POST", BASE .. "/models/gemini-2.5-flash:generateContent")
    :reply(429, quota_failure("GenerateRequestsPerMinutePerProjectPerModel", "1000"))

  t:raises("rate_limit", function() t:chat("google", hello()) end)

  t:equal(t:meter("daily_requests", { credential = "a", model = "gemini-2.5-flash" }), nil)
  t:equal(t:credential("a").billing, "metered")
end)

test.case("a free-tier zero quota closes the model of the key", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t.http:on("POST", BASE .. "/models/gemini-2.5-pro:generateContent")
    :reply(429, { json = { error = { message = "Quota exceeded for free_tier, limit: 0" } } })

  t:raises("permission_denied", function() t:chat("google", hello("gemini-2.5-pro")) end)
  t:equal(t:credential("a"):blocked("gemini-2.5-pro").reason, "model not on the free tier")
end)

test.case("a bad key is rejected on chat", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t.http:on("POST", BASE .. "/models/gemini-2.5-flash:generateContent")
    :reply(400, { json = { error = { message = "API key not valid. Please pass a valid API key." } } })

  t:raises("authentication_error", function() t:chat("google", hello()) end)
end)

test.case("models converts supported entries into router cards", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t.http:on("GET", BASE .. "/models"):reply(200, { json = {
    models = {
      { name = "models/gemini-2.5-flash", displayName = "Gemini 2.5 Flash", inputTokenLimit = 1048576, outputTokenLimit = 65536, supportedGenerationMethods = { "generateContent" } },
      { name = "models/text-embedding-004", displayName = "Embedding 004", supportedGenerationMethods = { "embedContent" } },
      { name = "models/aqa", displayName = "AQA", supportedGenerationMethods = { "generateContent" } },
    },
  } })

  local models = t:models("google")

  t:equal(#models, 2)
  t:equal(models[1].name, "gemini-2.5-flash")
  t:equal(models[1].output_modalities, { "text" })
  t:equal(models[2].name, "text-embedding-004")
  t:equal(models[2].input_modalities, { "text" })
  t:equal(models[2].output_modalities, { "embedding" })
  t.http:expect_done()
end)

test.case("embeddings sends batchEmbedContents and returns vectors", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t.http:on("POST", BASE .. "/models/text-embedding-004:batchEmbedContents")
    :reply(200, { json = { embeddings = { { values = { 0.1, 0.2 } }, { values = { 0.3, 0.4 } } } } })

  local response = t:embeddings("google", { model = "text-embedding-004", input = { "one", "two" } })

  t:equal(#response.data, 2)
  t:equal(response.data[1].embedding, { 0.1, 0.2 })
  t.http:expect_done()
end)

test.case("credential form enforces minimum length and no whitespace", function(t)
  local view = t:open_view("google", "credential.api_key")
  view:set("api_key", "short")
  view:click("save")
  t:contains(view.error, "minimum 20")

  view:set("api_key", "AIzaSy key with spaces 0000000")
  view:click("save")
  t:contains(view.error, "whitespace")
end)

test.case("built-in tools mix with function tools automatically on Gemini 3+", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t:settings { google_tools = { "googleSearch" } }

  local fn = { { type = "function", ["function"] = { name = "lookup", parameters = { type = "object", properties = {} } } } }

  t.http:on("POST", BASE .. "/models/gemini-3-flash:generateContent"):reply(200, { json = gemini_reply("ok3") })
  t:chat("google", { model = "gemini-3-flash", messages = { { role = "user", content = "hi" } }, tools = fn })
  local tools3 = t.http.calls[1].json.tools
  t:equal(#tools3, 2)
  t:truthy(tools3[1].functionDeclarations)
  t:truthy(tools3[2].googleSearch)

  t.http:on("POST", BASE .. "/models/gemini-2.5-flash:generateContent"):reply(200, { json = gemini_reply("ok25") })
  t:chat("google", { model = "gemini-2.5-flash", messages = { { role = "user", content = "hi" } }, tools = fn })
  local tools25 = t.http.calls[2].json.tools
  t:equal(#tools25, 1)
  t:truthy(tools25[1].functionDeclarations)
  t.http:expect_done()
end)
