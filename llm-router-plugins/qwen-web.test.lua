local test = require("test")

local AUTH = "https://auth.qwen.ai/api/v2/auths/signin"
local EGRESS = "http://qwen:8790/fetch"
-- Unsigned JWT with {"exp":4102444800} (2100-01-01).
local TOKEN = "eyJhbGciOiJub25lIn0.eyJleHAiOjQxMDI0NDQ4MDB9.sig"
local ACCOUNT = {
  email = "qwen@example.com",
  password_hash = string.rep("a", 64),
}

test.case("models signs in and fetches the list through the egress container", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  t.http:on("POST", EGRESS):reply(200, { json = {
    data = {
      data = {
        { id = "qwen3-max", name = "Qwen3 Max", info = { is_active = true, meta = { chat_type = { "t2t" }, capabilities = { vision = true, thinking = true } } } },
      },
    },
  } })

  local models = t:models("qwen-web")

  t:truthy(#models >= 1)
  t:equal(models[1].input_modalities, { "text" })
  t:equal(models[1].output_modalities, { "text" })
  t:equal(t.http.calls[2].json.path, "/api/v2/models/")
  t.http:expect_done()
end)

test.case("a daily model limit keeps the account for other models", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  t.http:on("POST", EGRESS)
    :reply(200, { json = { success = true } })
    :reply(200, { json = { success = true, data = { id = "chat-1" } } })
    :reply(200, { events = { { data = {
      response_id = "r1",
      choices = { { delta = { phase = "answer", content = "You've reached today's Qwen3-Max limit", extra = { update_member = true } } } },
    } } } })
    :reply(202, { json = {} })
  local request = { model = "qwen3-max", messages = { { role = "user", content = "hi" } } }

  t:raises("rate_limit", function() t:chat("qwen-web", request) end)

  t:equal(t:credential("a"):blocked(), nil)
  t:equal(t:credential("a").billing, "free")
  t:equal(t:meter("daily_model", { credential = "a", model = "qwen3-max" }).exhausted, true)
  request.model = "qwen3-max-search"
  local failure = t:raises("rate_limit", function() t:chat("qwen-web", request) end)
  t:contains(failure.message, "today's limit")
  t.http:expect_done()
end)

test.case("test_credential reports invalid credentials unhealthy", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(400, { json = {
    data = { code = "Unauthorized", details = "bad password" },
  } })

  local result = t:test_credential("a")

  t:equal(result.status, "unhealthy")
  t:contains(result.message, "bad password")
end)

test.case("test_credential succeeds after sign-in", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })

  t:equal(t:test_credential("a").status, "healthy")
  t.http:expect_done()
end)

local TOOLS = {
  {
    type = "function",
    ["function"] = {
      name = "lookup_weather",
      description = "Gets weather",
      parameters = {
        type = "object",
        properties = { city = { type = "string" } },
        required = { "city" },
      },
    },
  },
}

local function qwen_stream_events(chunks)
  local events = {}
  for index, chunk in ipairs(chunks) do
    local delta = { phase = "answer", content = chunk }
    if index == #chunks then delta.status = "finished" end
    events[#events + 1] = { data = { response_id = "r1", choices = { { delta = delta } } } }
  end
  return events
end

test.case("streaming tool_choice=auto extracts content and tool_calls from split JSON", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  t.http:on("POST", EGRESS)
    :reply(200, { json = { data = { memory = { enable_memory = false, enable_history_memory = false } } } })
    :reply(200, { json = { success = true, data = { id = "chat-1" } } })
    :reply(200, { events = qwen_stream_events({
      '{"content":"Checking ',
      '\\u0050aris\\n',
      'now","tool_calls":[{"name":"lookup_weather","arguments":{"city":"Paris"}}]}',
    }) })
    :reply(202, { json = {} })

  local result = t:chat("qwen-web", {
    model = "qwen3-max",
    stream = true,
    tools = TOOLS,
    tool_choice = "auto",
    messages = { { role = "user", content = "Weather in Paris?" } },
  })

  local choice = result.choices[1]
  t:equal(choice.finish_reason, "tool_calls")
  t:equal(choice.message.content, "Checking Paris\nnow")
  t:equal(#choice.message.tool_calls, 1)
  t:equal(choice.message.tool_calls[1]["function"].name, "lookup_weather")
  t:equal(choice.message.tool_calls[1]["function"].arguments, '{"city":"Paris"}')
  t.http:expect_done()
end)

test.case("streaming tool_choice=auto passes plain prose through", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  t.http:on("POST", EGRESS)
    :reply(200, { json = { data = { memory = { enable_memory = false, enable_history_memory = false } } } })
    :reply(200, { json = { success = true, data = { id = "chat-1" } } })
    :reply(200, { events = qwen_stream_events({ "Hello ", "world" }) })
    :reply(202, { json = {} })

  local result = t:chat("qwen-web", {
    model = "qwen3-max",
    stream = true,
    tools = TOOLS,
    tool_choice = "auto",
    messages = { { role = "user", content = "Say hi" } },
  })

  local choice = result.choices[1]
  t:equal(choice.finish_reason, "stop")
  t:equal(choice.message.content, "Hello world")
  t:equal(choice.message.tool_calls, nil)
  t.http:expect_done()
end)

test.case("tool_choice=required retries once when first response is malformed", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  t.http:on("POST", EGRESS)
    :reply(200, { json = { data = { memory = { enable_memory = false, enable_history_memory = false } } } })
    :reply(200, { json = { success = true, data = { id = "chat-1" } } })
    :reply(200, { events = qwen_stream_events({ "not json at all" }) })
    :reply(202, { json = {} })
    :reply(200, { json = { success = true, data = { id = "chat-2" } } })
    :reply(200, { events = qwen_stream_events({ '```tools\n{"tool_calls":[{"name":"lookup_weather","arguments":{"city":"Berlin"}}]}\n```' }) })
    :reply(202, { json = {} })

  local result = t:chat("qwen-web", {
    model = "qwen3-max",
    tools = TOOLS,
    tool_choice = "required",
    parallel_tool_calls = false,
    messages = { { role = "user", content = "Weather in Berlin?" } },
  })

  local choice = result.choices[1]
  t:equal(choice.finish_reason, "tool_calls")
  t:equal(#choice.message.tool_calls, 1)
  t:equal(choice.message.tool_calls[1]["function"].name, "lookup_weather")
  t:equal(choice.message.tool_calls[1]["function"].arguments, '{"city":"Berlin"}')
  t.http:expect_done()
end)

test.case("revised thinking_summary with multi-byte UTF-8 and invalid bytes stay valid UTF-8", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  local em_dash = string.char(0xe2, 0x80, 0x94)
  local replacement = string.char(0xef, 0xbf, 0xbd)
  t.http:on("POST", EGRESS)
    :reply(200, { json = { data = { memory = { enable_memory = false, enable_history_memory = false } } } })
    :reply(200, { json = { success = true, data = { id = "chat-1" } } })
    :reply(200, {
      headers = { ["content-type"] = "text/event-stream" },
      body = 'data: {"response_id":"r1","choices":[{"delta":{"phase":"thinking_summary","extra":{"summary_title":{"content":["Step 1"]},"summary_thought":{"content":["abc"]}}}}]}\n\n'
        .. 'data: {"response_id":"r1","choices":[{"delta":{"phase":"thinking_summary","extra":{"summary_title":{"content":["Step 1"]},"summary_thought":{"content":["ab' .. em_dash .. 'def"]}}}}]}\n\n'
        .. 'data: {"response_id":"r1","choices":[{"delta":{"phase":"think","content":"ok' .. string.char(0xff) .. '!"}}]}\n\n'
        .. 'data: {"response_id":"r1","choices":[{"delta":{"phase":"answer","content":"done","status":"finished"}}]}\n\n',
    })
    :reply(202, { json = {} })

  local result = t:chat("qwen-web", {
    model = "qwen3.7-plus",
    stream = true,
    messages = { { role = "user", content = "hi" } },
  })

  local choice = result.choices[1]
  t:equal(choice.message.content, "done")
  t:contains(choice.message.reasoning_content, "Step 1")
  t:contains(choice.message.reasoning_content, "def")
  t:contains(choice.message.reasoning_content, "ok" .. replacement .. "!")
  t.http:expect_done()
end)

test.case("native tool rejection without usage returns upstream error", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  t.http:on("POST", EGRESS)
    :reply(200, { json = { data = { memory = { enable_memory = false, enable_history_memory = false } } } })
    :reply(200, { json = { success = true, data = { id = "chat-1" } } })
    :reply(200, { events = qwen_stream_events({ "Tool ", "Bash ", "does not exists." }) })
    :reply(202, { json = {} })

  local failure = t:raises("upstream_error", function()
    t:chat("qwen-web", {
      model = "qwen3.7-plus",
      stream = true,
      tools = TOOLS,
      tool_choice = "auto",
      messages = { { role = "user", content = "hi" } },
    })
  end)

  t:contains(failure.message, "Tool Bash does not exists.")
  t.http:expect_done()
end)

test.case("native tool rejection with zeroed usage returns upstream error", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  local events = qwen_stream_events({ "Tool ", "exec_command ", "does not exists." })
  events[#events].data.usage = { input_tokens = 0, output_tokens = 0 }
  t.http:on("POST", EGRESS)
    :reply(200, { json = { data = { memory = { enable_memory = false, enable_history_memory = false } } } })
    :reply(200, { json = { success = true, data = { id = "chat-1" } } })
    :reply(200, { events = events })
    :reply(202, { json = {} })

  local failure = t:raises("upstream_error", function()
    t:chat("qwen-web", {
      model = "qwen3.7-plus",
      stream = true,
      tools = TOOLS,
      tool_choice = "auto",
      messages = { { role = "user", content = "hi" } },
    })
  end)

  t:contains(failure.message, "Tool exec_command does not exists.")
  t.http:expect_done()
end)

test.case("normal answer starting with Tool flushes intact", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  t.http:on("POST", EGRESS)
    :reply(200, { json = { data = { memory = { enable_memory = false, enable_history_memory = false } } } })
    :reply(200, { json = { success = true, data = { id = "chat-1" } } })
    :reply(200, { events = qwen_stream_events({ "Tool ", "ready." }) })
    :reply(202, { json = {} })

  local result = t:chat("qwen-web", {
    model = "qwen3.7-plus",
    stream = true,
    tools = TOOLS,
    tool_choice = "auto",
    messages = { { role = "user", content = "hi" } },
  })

  t:equal(result.choices[1].message.content, "Tool ready.")
  t.http:expect_done()
end)
