local test = require("test")

local MOCK = "http://mock:8080"

test.case("chat starts the mock container and returns the answer", function(t)
  t.http:on("POST", MOCK .. "/v1/chat/completions"):reply(200, { json = {
    choices = { { message = { role = "assistant", content = "mocked" }, finish_reason = "stop" } },
  } })

  local response = t:chat("mock-openai-server", { model = "gpt-4o-mini", messages = { { role = "user", content = "hi" } } })

  t:equal(response.choices[1].message.content, "mocked")
  t:equal(t.http.calls[1].headers.authorization, "Bearer key-1")
  t.http:expect_done()
end)

test.case("models maps known model families", function(t)
  t.http:on("GET", MOCK .. "/v1/models"):reply(200, { json = {
    data = { { id = "gpt-4o-mini" }, { id = "text-embedding-ada-002" }, { id = "whisper-1" } },
  } })

  local models = t:models("mock-openai-server")

  t:equal(#models, 3)
  t:equal(models[2].endpoints, { "embeddings" })
  t.http:expect_done()
end)

test.case("embeddings returns vectors and usage", function(t)
  t.http:on("POST", MOCK .. "/v1/embeddings"):reply(200, { json = {
    data = { { embedding = { 0.5, 0.25 } } },
    usage = { prompt_tokens = 4 },
  } })

  local response = t:embeddings("mock-openai-server", { model = "text-embedding-ada-002", input = { "hi" } })

  t:equal(response.data[1].embedding, { 0.5, 0.25 })
  t.http:expect_done()
end)
