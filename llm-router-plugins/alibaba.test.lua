local test = require("test")

local SINGAPORE = "https://dashscope-intl.aliyuncs.com"
local BEIJING = "https://dashscope.aliyuncs.com"
local KEY = "sk-aaaaaaaaaaaaaaaaaaaaaaaa"

local function hello(model)
  return { model = model or "qwen-plus", messages = { { role = "user", content = "hi" } } }
end

local function answer(text)
  return { json = {
    id = "chatcmpl-1", object = "chat.completion", created = 1, model = "qwen-plus",
    choices = { { index = 0, finish_reason = "stop", message = { role = "assistant", content = text } } },
  } }
end

test.case("the region of the key picks the host", function(t)
  t:credentials { { id = "cn", data = { api_key = KEY, region = "beijing" } } }
  t.http:on("POST", BEIJING .. "/compatible-mode/v1/chat/completions"):reply(200, answer("ok"))
  t:equal(t:chat("alibaba", hello()).choices[1].message.content, "ok")
  t.http:expect_done()
end)

test.case("the system turn and the last assistant turn are cached", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t.http:on("POST", SINGAPORE .. "/compatible-mode/v1/chat/completions"):reply(200, answer("ok"))

  t:chat("alibaba", { model = "qwen-plus", messages = {
    { role = "system", content = "be brief" },
    { role = "user", content = "hi" },
    { role = "assistant", content = "hello" },
    { role = "user", content = "again" },
  } })

  local messages = t.http.calls[1].json.messages
  t:equal(messages[1].content[1].cache_control, { type = "ephemeral" })
  t:equal(messages[2].content, "hi")
  t:equal(messages[3].content[1].cache_control, { type = "ephemeral" })
  t:equal(messages[4].content, "again")
end)

test.case("switch models turn thinking on and off", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t.http:on("POST", SINGAPORE .. "/compatible-mode/v1/chat/completions"):reply(200, answer("ok")):reply(200, answer("ok"))
  local request = hello("qwen3.6-plus")
  request.reasoning_effort = "none"
  t:chat("alibaba", request)
  request = hello("qwen3.8-plus")
  request.reasoning_effort = "low"
  t:chat("alibaba", request)

  t:equal(t.http.calls[1].json.enable_thinking, false)
  t:equal(t.http.calls[2].json.reasoning_effort, "low")
  t:equal(t.http.calls[2].json.enable_thinking, nil)
end)

test.case("forced thinking cannot be turned off", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  local request = hello("glm-5.3")
  request.reasoning_effort = "none"
  local failure = t:raises("invalid_request_error", function() t:chat("alibaba", request) end)
  t:contains(failure.message, "supported: max")
end)

test.case("arrears close the key for every model", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t.http:on("POST", SINGAPORE .. "/compatible-mode/v1/chat/completions")
    :reply(400, { json = { error = { code = "Arrearage", message = "Access denied, please make sure your account is in good standing." } } })

  t:raises("payment_required", function() t:chat("alibaba", hello()) end)

  local block = t:credential("a"):blocked()
  t:equal(block.reason, "account in arrears")
  t:equal(block.model, nil)
  t:equal(t:credential("a").billing, "metered")
end)

test.case("a spent free quota closes the key for the model", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t.http:on("POST", SINGAPORE .. "/compatible-mode/v1/chat/completions")
    :reply(403, { json = { error = { code = "AllocationQuota.FreeTierOnly", message = "The free tier of the model has been exhausted." } } })

  t:raises("insufficient_quota", function() t:chat("alibaba", hello()) end)

  t:equal(t:credential("a"):blocked(), nil)
  t:equal(t:meter("free_quota", { credential = "a", model = "qwen-plus" }).exhausted, true)
  t:raises("insufficient_quota", function() t:chat("alibaba", hello()) end)
  t:equal(#t.http.calls, 1, "the second request skips the key")
end)

test.case("the catalog describes the keyed listing", function(t)
  t:credentials { { id = "a", data = { api_key = KEY } } }
  t.http:on("GET", SINGAPORE .. "/compatible-mode/v1/models"):reply(200, { json = { data = {
    { id = "qwen-plus" }, { id = "text-embedding-v4" }, { id = "wanx-image" }, { id = "unknown-model" },
  } } })
  t.http:on("GET", SINGAPORE .. "/api/v1/models"):reply(200, { json = { output = { models = {
    { model = "qwen-plus", name = "Qwen Plus", capabilities = { "TG", "Reasoning" }, features = { "function-calling" },
      model_info = { context_window = 131072 } },
    { model = "text-embedding-v4", capabilities = { "TR" } },
    { model = "wanx-image", capabilities = { "IG" } },
  } } } })

  local cards = {}
  for _, card in ipairs(t:models("alibaba")) do cards[card.name] = card end

  t:equal(cards["qwen-plus"].context_window, 131072)
  t:equal(cards["qwen-plus"].input_modalities, { "text" })
  t:equal(cards["qwen-plus"].output_modalities, { "text" })
  t:contains(cards["qwen-plus"].supported_parameters, "tools")
  t:contains(cards["text-embedding-v4"].endpoints, "embeddings")
  t:equal(cards["text-embedding-v4"].input_modalities, { "text" })
  t:equal(cards["text-embedding-v4"].output_modalities, { "embedding" })
  t:equal(cards["wanx-image"], nil)
  t:equal(cards["unknown-model"], nil)
end)

test.case("the key form checks the region", function(t)
  local view = t:open_view("alibaba", "credential.api_key")
  view:set("api_key", KEY)
  view:set("region", "beijing")
  view:click("save")
  t:equal(view.saved_credential, { api_key = KEY, region = "beijing" })
end)
